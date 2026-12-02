// bt656_rx + video_stats against a generated BT.656 stream with known contents.
// Run from the REPO ROOT:
//   iverilog -g2012 -o tb_video_stats.vvp hw/rtl/bt656_rx.sv hw/rtl/video_stats.sv hw/tb/tb_video_stats.sv
//   vvp -n tb_video_stats.vvp
// NTSC timing instead of PAL:
//   iverilog -g2012 -Ptb_video_stats.PAL=0 -o tb_video_stats.vvp ...
`timescale 1ns/1ps
`default_nettype none

module tb_video_stats;

    parameter int PAL = 1;
    localparam int BYTES_PER_LINE = PAL ? 1728 : 1716;   // 864 / 858 samples x 2
    localparam int ACTIVE   = PAL ? 288 : 240;           // active lines per field
    localparam int LINES0   = PAL ? 312 : 262;           // lines in the F = 0 field
    localparam int LINES1   = PAL ? 313 : 263;           // lines in the F = 1 field
    localparam int TOP0     = PAL ? 22  : 19;            // blanking lines before active video
    localparam int TOP1     = PAL ? 23  : 20;
    localparam int N_FRAMES = 3;
    localparam int WIN_X0 = 104, WIN_L0 = 56;            // must match video_stats

    logic clk = 0;
    always #18.5 clk = ~clk;                             // ~27 MHz

    logic        rst_n;
    logic [7:0]  data;
    logic        trs, trs_f, trs_v, trs_h, y_valid;
    logic [7:0]  y;
    logic [9:0]  x;
    logic        tick;
    logic [10:0] frame_active, frame_total;
    logic [9:0]  line_samples;
    logic [7:0]  luma_avg;

    bt656_rx rx (
        .clk(clk), .rst_n(rst_n), .data(data),
        .trs(trs), .trs_f(trs_f), .trs_v(trs_v), .trs_h(trs_h),
        .y_valid(y_valid), .y(y), .x(x));

    video_stats st (
        .clk(clk), .rst_n(rst_n),
        .trs(trs), .trs_f(trs_f), .trs_v(trs_v), .trs_h(trs_h),
        .y_valid(y_valid), .y(y), .x(x),
        .tick(tick), .frame_active(frame_active), .frame_total(frame_total),
        .line_samples(line_samples), .luma_avg(luma_avg));

    // XY byte of a timing code: 1 F V H P3 P2 P1 P0 (BT.656 protection bits)
    function automatic logic [7:0] xy(input logic f, input logic v, input logic h);
        return {1'b1, f, v, h, v ^ h, f ^ h, f ^ v, f ^ v ^ h};
    endfunction

    // Luma of active line `line`, sample `px`: 16..235, so never 00 or FF.
    function automatic logic [7:0] pattern(input int line, input int px);
        return 8'(16 + ((px * 3 + line * 7) % 220));
    endfunction

    // One byte per clock, driven on the negedge so the DUT samples it on the posedge.
    task automatic send(input logic [7:0] b);
        @(negedge clk);
        data = b;
    endtask

    // EAV, horizontal blanking, SAV, 1440 bytes of Cb Y Cr Y.
    // In vertical blanking (v = 1) the active part carries blanking values 80 10.
    task automatic send_line(input logic f, input logic v, input int aline);
        send(8'hFF); send(8'h00); send(8'h00); send(xy(f, v, 1'b1));
        for (int i = 0; i < BYTES_PER_LINE - 1448; i += 2) begin
            send(8'h80); send(8'h10);
        end
        send(8'hFF); send(8'h00); send(8'h00); send(xy(f, v, 1'b0));
        for (int px = 0; px < 720; px++) begin
            send(v ? 8'h80 : (px % 2 == 0) ? 8'h60 : 8'hA0);    // Cb, or Cr
            send(v ? 8'h10 : pattern(aline, px));                // Y
        end
    endtask

    task automatic send_field(input logic f);
        int lines, top;
        logic v;
        lines = f ? LINES1 : LINES0;
        top   = f ? TOP1   : TOP0;
        for (int l = 0; l < lines; l++) begin
            v = (l < top) || (l >= top + ACTIVE);
            send_line(f, v, l - top);
        end
    endtask

    // Checker: every luma sample, in order, against the pattern.
    // chk_line restarts at each field boundary the receiver reports.
    int   chk_x = 0, chk_line = 0, chk_f = 0;
    int   y_count = 0, y_fails = 0, ticks = 0;
    logic tick_prev = 0;

    always @(posedge clk) begin
        if (rst_n) begin
            if (trs && (trs_f != chk_f)) begin
                chk_f    = trs_f;
                chk_line = 0;
                chk_x    = 0;
            end
            if (y_valid) begin
                if (x !== 10'(chk_x) || y !== pattern(chk_line, chk_x)) begin
                    y_fails++;
                    if (y_fails <= 10)
                        $display("FAIL sample line %0d x %0d: got x %0d y %0d, expected y %0d",
                                 chk_line, chk_x, x, y, pattern(chk_line, chk_x));
                end
                y_count++;
                chk_x++;
                if (chk_x == 720) begin
                    chk_x = 0;
                    chk_line++;
                end
            end
            if (tick !== tick_prev)
                ticks++;
            tick_prev = tick;
        end
    end

    int fails = 0;

    task automatic check(input string name, input int got, input int expected);
        if (got == expected)
            $display("PASS %s: %0d", name, got);
        else begin
            $display("FAIL %s: %0d, expected %0d", name, got, expected);
            fails++;
        end
    endtask

    longint win_sum;
    int     exp_luma;

    initial begin
        win_sum = 0;
        for (int l = WIN_L0; l < WIN_L0 + 128; l++)
            for (int px = WIN_X0; px < WIN_X0 + 512; px++)
                win_sum += pattern(l, px);
        exp_luma = int'(win_sum >> 16);

        $display("%s timing: %0d bytes/line, %0d+%0d lines/frame, %0d active lines/field",
                 PAL ? "PAL" : "NTSC", BYTES_PER_LINE, LINES0, LINES1, ACTIVE);
        data  = 8'h80;
        rst_n = 0;
        repeat (4) @(negedge clk);
        rst_n = 1;

        for (int fr = 0; fr < N_FRAMES; fr++) begin
            send_field(1'b0);
            send_field(1'b1);
        end
        // A few lines of the next field, so the last field's counts get published.
        repeat (3) send_line(1'b0, 1'b1, 0);
        repeat (10) @(negedge clk);

        check("luma samples seen",       y_count, N_FRAMES * 2 * ACTIVE * 720);
        check("luma sample mismatches",  y_fails, 0);
        check("fields published (tick)", ticks, 2 * N_FRAMES - 1);
        check("frame_active",             frame_active, 2 * ACTIVE);
        check("frame_total",              frame_total, LINES0 + LINES1);
        check("line_samples",             line_samples, 720);
        check("luma_avg",                 luma_avg, exp_luma);

        if (fails == 0)
            $display("ALL TESTS PASSED");
        else
            $display("*** %0d FAIL(s) ***", fails);
        $finish;
    end

endmodule

`default_nettype wire
