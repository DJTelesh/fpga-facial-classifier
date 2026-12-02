// bt656_rx + frame_writer + frame_ram + vga_out: a generated BT.656 stream in, VGA out.
// Checks every stored pixel, then one whole VGA frame clock by clock (syncs, blanking
// and every pixel) against values computed here from the stream's pattern, then one
// frame of the colour-bar test pattern.
// Run from the REPO ROOT:
//   iverilog -g2012 -o tb_video_vga.vvp hw/rtl/bt656_rx.sv hw/rtl/frame_writer.sv hw/rtl/frame_ram.sv hw/rtl/vga_out.sv hw/tb/tb_video_vga.sv
//   vvp -n tb_video_vga.vvp
// NTSC timing instead of PAL: add -Ptb_video_vga.PAL=0 to the iverilog line.
`timescale 1ns/1ps
`default_nettype none

module tb_video_vga;

    parameter int PAL = 1;
    localparam int BYTES_PER_LINE = PAL ? 1728 : 1716;
    localparam int ACTIVE = PAL ? 288 : 240;             // active lines per field
    localparam int LINES0 = PAL ? 312 : 262;
    localparam int LINES1 = PAL ? 313 : 263;
    localparam int TOP0   = PAL ? 22  : 19;
    localparam int TOP1   = PAL ? 23  : 20;
    localparam int W = 320, H = 240, X0 = 40;
    localparam int V_OFF  = (ACTIVE - H) / 2;            // first stored active line

    logic clk27 = 0, clk50 = 0;
    always #18.5 clk27 = ~clk27;
    always #10   clk50 = ~clk50;

    logic        rst_n, test_pattern;
    logic [7:0]  data;
    logic        trs, trs_f, trs_v, trs_h, y_valid;
    logic [7:0]  y;
    logic [9:0]  x;
    logic        we;
    logic [16:0] waddr, raddr;
    logic [7:0]  wdata, rdata;
    logic [7:0]  VGA_R, VGA_G, VGA_B;
    logic        VGA_CLK, VGA_HS, VGA_VS, VGA_BLANK_N, VGA_SYNC_N;

    bt656_rx rx (
        .clk(clk27), .rst_n(rst_n), .data(data),
        .trs(trs), .trs_f(trs_f), .trs_v(trs_v), .trs_h(trs_h),
        .y_valid(y_valid), .y(y), .x(x));

    frame_writer #(.W(W), .H(H), .X0(X0)) fw (
        .clk(clk27), .rst_n(rst_n),
        .trs(trs), .trs_f(trs_f), .trs_v(trs_v), .trs_h(trs_h),
        .y_valid(y_valid), .y(y), .x(x),
        .we(we), .waddr(waddr), .wdata(wdata));

    frame_ram #(.DEPTH(W * H), .AW(17)) ram (
        .wclk(clk27), .we(we), .waddr(waddr), .wdata(wdata),
        .rclk(clk50), .raddr(raddr), .rdata(rdata));

    vga_out #(.W(W), .H(H)) vga (
        .clk(clk50), .rst_n(rst_n), .test_pattern(test_pattern),
        .raddr(raddr), .rdata(rdata),
        .VGA_R(VGA_R), .VGA_G(VGA_G), .VGA_B(VGA_B), .VGA_CLK(VGA_CLK),
        .VGA_HS(VGA_HS), .VGA_VS(VGA_VS), .VGA_BLANK_N(VGA_BLANK_N),
        .VGA_SYNC_N(VGA_SYNC_N));

    // ---- BT.656 stream (same generator as tb_video_stats) ----
    function automatic logic [7:0] xy(input logic f, input logic v, input logic h);
        return {1'b1, f, v, h, v ^ h, f ^ h, f ^ v, f ^ v ^ h};
    endfunction

    function automatic logic [7:0] pattern(input int line, input int px);
        return 8'(16 + ((px * 3 + line * 7) % 220));
    endfunction

    task automatic send(input logic [7:0] b);
        @(negedge clk27);
        data = b;
    endtask

    task automatic send_line(input logic f, input logic v, input int aline);
        send(8'hFF); send(8'h00); send(8'h00); send(xy(f, v, 1'b1));
        for (int i = 0; i < BYTES_PER_LINE - 1448; i += 2) begin
            send(8'h80); send(8'h10);
        end
        send(8'hFF); send(8'h00); send(8'h00); send(xy(f, v, 1'b0));
        for (int px = 0; px < 720; px++) begin
            send(v ? 8'h80 : (px % 2 == 0) ? 8'h60 : 8'hA0);
            send(v ? 8'h10 : pattern(aline, px));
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

    // ---- Expected values ----
    // Stored pixel (r, c): mean of luma samples X0+2c and X0+2c+1 of active line r+V_OFF.
    function automatic logic [7:0] stored(input int r, input int c);
        return 8'((int'(pattern(r + V_OFF, X0 + 2 * c)) +
                   int'(pattern(r + V_OFF, X0 + 2 * c + 1))) / 2);
    endfunction

    int fails = 0;

    task automatic check(input string name, input int got, input int expected);
        if (got == expected)
            $display("PASS %s: %0d", name, got);
        else begin
            $display("FAIL %s: %0d, expected %0d", name, got, expected);
            fails++;
        end
    endtask

    int writes = 0;
    always @(posedge clk27)
        if (rst_n && we)
            writes++;

    // Wait until the DAC sees VGA_VS fall: that sample is pixel h = 0 of line v = 490.
    // prev starts from the current VS, so a call made while VS is already low waits
    // for the next frame's fall.
    task automatic wait_vs_fall();
        logic prev;
        prev = VGA_VS;
        forever begin
            @(posedge VGA_CLK);
            if (prev && !VGA_VS)
                return;
            prev = VGA_VS;
        end
    endtask

    // Check every DAC sample of one frame, from a VS fall to the next one inclusive,
    // against the VGA timing written out independently of vga_out.
    task automatic check_frame(input bit bars, output int errs);
        int h, v, k;
        bit vis, hs, vs;
        logic [7:0] er, eg, eb;
        logic [2:0] bar;
        errs = 0;
        for (k = 0; k <= 525 * 800; k++) begin
            if (k > 0)
                @(posedge VGA_CLK);
            h = k % 800;
            v = (490 + k / 800) % 525;
            vis = (h < 640) && (v < 480);
            hs  = !((h >= 656) && (h < 752));
            vs  = !((v >= 490) && (v < 492));
            bar = 3'(h / 80);
            if (!vis)
                {er, eg, eb} = 24'h0;
            else if (bars)
                {er, eg, eb} = {{8{~bar[1]}}, {8{~bar[2]}}, {8{~bar[0]}}};
            else begin
                er = stored(v / 2, h / 2);
                eg = er;
                eb = er;
            end
            if (VGA_HS !== hs || VGA_VS !== vs || VGA_BLANK_N !== vis || VGA_SYNC_N !== 1'b0 ||
                VGA_R !== er || VGA_G !== eg || VGA_B !== eb) begin
                errs++;
                if (errs <= 10)
                    $display("FAIL VGA h %0d v %0d: HS %b VS %b BLANK_N %b RGB %h %h %h, expected %b %b %b %h %h %h",
                             h, v, VGA_HS, VGA_VS, VGA_BLANK_N, VGA_R, VGA_G, VGA_B,
                             hs, vs, vis, er, eg, eb);
            end
        end
    endtask

    int mem_errs, vga_errs;

    initial begin
        $display("%s timing: %0d active lines/field, rows %0d-%0d stored, samples %0d-%0d",
                 PAL ? "PAL" : "NTSC", ACTIVE, V_OFF, V_OFF + H - 1, X0, X0 + 2 * W - 1);
        data = 8'h80;
        test_pattern = 0;
        rst_n = 0;
        repeat (4) @(negedge clk27);
        rst_n = 1;

        // Field 0 is stored with no offset (nothing measured yet); field 1 then uses
        // field 0's line count and overwrites every row, so the result is field 1.
        send_field(1'b0);
        send_field(1'b1);
        repeat (3) send_line(1'b0, 1'b1, 0);
        repeat (10) @(negedge clk27);

        check("frame buffer writes, 2 fields", writes, 2 * W * H);

        mem_errs = 0;
        for (int r = 0; r < H; r++)
            for (int c = 0; c < W; c++)
                if (ram.mem[r * W + c] !== stored(r, c)) begin
                    mem_errs++;
                    if (mem_errs <= 10)
                        $display("FAIL stored pixel row %0d col %0d: %h, expected %h",
                                 r, c, ram.mem[r * W + c], stored(r, c));
                end
        check("stored pixel mismatches", mem_errs, 0);

        wait_vs_fall();
        check_frame(0, vga_errs);
        check("VGA frame mismatches, camera picture", vga_errs, 0);

        @(negedge clk50);
        test_pattern = 1;
        wait_vs_fall();
        check_frame(1, vga_errs);
        check("VGA frame mismatches, colour bars", vga_errs, 0);

        if (fails == 0)
            $display("ALL TESTS PASSED");
        else
            $display("*** %0d FAIL(s) ***", fails);
        $finish;
    end

endmodule

`default_nettype wire
