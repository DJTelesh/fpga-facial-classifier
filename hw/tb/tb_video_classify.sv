// The whole video_vga top level with a FER face as the camera picture: checks the glue
// between the video path and the network (tile-ready synchroniser, start/running/done,
// second tile RAM, pixel - 128 flip), then hands each classified tile to Python.
//
// The BT.656 stream draws validation image IMG (test_vectors/fer3_aug/imgs_x.hex) into the face
// box: each tile pixel's 8 samples x 4 lines get luma 16 + p*219/255 (rounded), so the
// tile the hardware builds is close to the image (the stretch back to 0-255 can be off
// by one). Outside the box the picture is mid-grey. Three fields are sent (PAL: the
// first is stored with no row offset, so its tile is shifted; the next two are aligned).
//
// Checked here:
//   - one network start per finished tile, and one done per start
//   - every run takes 147,850 cycles from start to done (as tb_network / the board)
//   - no tile write while the network is running (the read-during-write argument)
//   - cls / cls_valid follow the last result
// Written to OUTDIR for check_classify.py: tile_run<k>.hex (the tile RAM the network
// read, dumped at done) and runs.txt (k, pred, and the three layer-2 sums acc2 taken
// from inside the network). The script runs the Python golden model on each dumped
// tile and checks the class and all three sums match exactly.
//
// Run from the REPO ROOT (weights are read from test_vectors/fer3_aug/, as on the board):
//   iverilog -g2012 -I test_vectors/fer3_aug -o tb_video_classify.vvp hw/tb/tb_video_classify.sv hw/rtl/video_vga.sv hw/rtl/video_probe.sv hw/rtl/bt656_rx.sv hw/rtl/video_stats.sv hw/rtl/av_config.sv hw/rtl/hex7seg.sv hw/ip/intel_up/*.v hw/rtl/frame_writer.sv hw/rtl/frame_ram.sv hw/rtl/tile_builder.sv hw/rtl/vga_out.sv hw/rtl/network.sv hw/rtl/dense_layer.sv hw/rtl/mac_unit.sv hw/rtl/requant.sv hw/rtl/ram.sv hw/rtl/weight_rom.sv
//   vvp -n tb_video_classify.vvp +outdir=<dir>
//   venv/Scripts/python.exe hw/tb/check_classify.py <dir>
// Other image: -Ptb_video_classify.IMG=1 (0-3). NTSC: -Ptb_video_classify.PAL=0.
// About 2 minutes per run. On this Windows setup vvp (oss-cad-suite) can segfault on exit
// (code 139) when started as a background job; every result is written and flushed
// before $finish, so the log and the files are complete when that happens.
`timescale 1ns/1ps
`default_nettype none

module tb_video_classify;

    parameter int PAL = 1;
    parameter int IMG = 0;                               // which validation image, 0-3
    localparam int BYTES_PER_LINE = PAL ? 1728 : 1716;
    localparam int ACTIVE = PAL ? 288 : 240;
    localparam int LINES0 = PAL ? 312 : 262;
    localparam int LINES1 = PAL ? 313 : 263;
    localparam int TOP0   = PAL ? 22  : 19;
    localparam int TOP1   = PAL ? 23  : 20;
    localparam int X0 = 40, H = 240;
    localparam int V_OFF  = (ACTIVE - H) / 2;            // stored row 0 = this active line
    localparam int BOX_R0 = 24, BOX_C0 = 64, TN = 48;    // face box, stored pixels
    localparam int N_FIELDS = 3;
    localparam int RUN_CYCLES = 147_850;                 // 0x2418A, tb_network and board

    logic       CLOCK_50 = 0, TD_CLK27 = 0;
    always #10   CLOCK_50 = ~CLOCK_50;
    always #18.5 TD_CLK27 = ~TD_CLK27;

    logic [3:0] KEY;
    logic [9:0] SW;
    logic [7:0] TD_DATA;
    logic [9:0] LEDR;
    logic [6:0] HEX0, HEX1, HEX2, HEX3, HEX4, HEX5;
    logic       TD_RESET_N, FPGA_I2C_SCLK;
    wire        FPGA_I2C_SDAT;
    logic [7:0] VGA_R, VGA_G, VGA_B;
    logic       VGA_CLK, VGA_HS, VGA_VS, VGA_BLANK_N, VGA_SYNC_N;

    pullup (FPGA_I2C_SDAT);                              // nothing answers on I2C here

    video_vga #(
        .W1_FILE("test_vectors/fer3_aug/w1.hex"), .B1_FILE("test_vectors/fer3_aug/b1.hex"),
        .W2_FILE("test_vectors/fer3_aug/w2.hex"), .B2_FILE("test_vectors/fer3_aug/b2.hex")
    ) dut (
        .CLOCK_50(CLOCK_50), .KEY(KEY), .SW(SW), .LEDR(LEDR),
        .HEX0(HEX0), .HEX1(HEX1), .HEX2(HEX2), .HEX3(HEX3), .HEX4(HEX4), .HEX5(HEX5),
        .TD_CLK27(TD_CLK27), .TD_DATA(TD_DATA), .TD_RESET_N(TD_RESET_N),
        .FPGA_I2C_SCLK(FPGA_I2C_SCLK), .FPGA_I2C_SDAT(FPGA_I2C_SDAT),
        .VGA_R(VGA_R), .VGA_G(VGA_G), .VGA_B(VGA_B), .VGA_CLK(VGA_CLK),
        .VGA_HS(VGA_HS), .VGA_VS(VGA_VS), .VGA_BLANK_N(VGA_BLANK_N),
        .VGA_SYNC_N(VGA_SYNC_N));

    // ---- The picture: image IMG in the face box ----
    logic [7:0] imgs [0:4 * TN * TN - 1];                // x_q = pixel - 128, 4 images
    initial $readmemh("test_vectors/fer3_aug/imgs_x.hex", imgs);

    function automatic logic [7:0] luma(input int line, input int px);
        int r, c, p;
        if (px < X0)
            return 8'd128;
        r = line - V_OFF;                                // stored row
        c = (px - X0) / 2;                               // stored column
        if (r < BOX_R0 || r >= BOX_R0 + 4 * TN || c < BOX_C0 || c >= BOX_C0 + 4 * TN)
            return 8'd128;
        p = int'(imgs[IMG * TN * TN + ((r - BOX_R0) / 4) * TN + (c - BOX_C0) / 4] ^ 8'h80);
        return 8'(16 + (p * 219 + 127) / 255);           // 16-235, never 00 or FF
    endfunction

    // ---- BT.656 stream (same generator as tb_video_stats) ----
    function automatic logic [7:0] xy(input logic f, input logic v, input logic h);
        return {1'b1, f, v, h, v ^ h, f ^ h, f ^ v, f ^ v ^ h};
    endfunction

    task automatic send(input logic [7:0] b);
        @(negedge TD_CLK27);
        TD_DATA = b;
    endtask

    task automatic send_line(input logic f, input logic v, input int aline);
        send(8'hFF); send(8'h00); send(8'h00); send(xy(f, v, 1'b1));
        for (int i = 0; i < BYTES_PER_LINE - 1448; i += 2) begin
            send(8'h80); send(8'h10);
        end
        send(8'hFF); send(8'h00); send(8'h00); send(xy(f, v, 1'b0));
        for (int px = 0; px < 720; px++) begin
            send(v ? 8'h80 : (px % 2 == 0) ? 8'h60 : 8'hA0);
            send(v ? 8'h10 : luma(aline, px));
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

    // ---- Monitors ----
    string outdir = ".";
    int    fd;
    int    ticks = 0, starts = 0, dones = 0, bad_latency = 0, writes_in_run = 0;
    int    start_edge = 0, edge_n = 0;
    logic  tick_prev = 0;
    logic [1:0] last_pred;
    logic signed [31:0] acc2 [3];                        // layer-2 sums of the current run

    always @(posedge TD_CLK27) begin
        if (dut.vrst_sync[1]) begin
            if (dut.tile_tick !== tick_prev)
                ticks++;
            tick_prev = dut.tile_tick;
            if (dut.t_we && dut.running)
                writes_in_run++;
        end
    end

    // Values are read before this edge's updates: start/done here are what the network
    // samples at this edge.
    always @(posedge CLOCK_50) begin
        edge_n++;
        if (dut.rst_sync[1]) begin
            if (dut.net.l2_valid)
                acc2[dut.net.l2_idx] = dut.net.l2_result;
            if (dut.start) begin
                starts++;
                start_edge = edge_n;
            end
            if (dut.done) begin
                // Counted like network_selftest: cycles strictly between start and done.
                if (edge_n - start_edge - 1 != RUN_CYCLES) begin
                    bad_latency++;
                    $display("FAIL run %0d took %0d cycles, expected %0d",
                             dones, edge_n - start_edge - 1, RUN_CYCLES);
                end
                $writememh($sformatf("%s/tile_run%0d.hex", outdir, dones), dut.tile_net.mem);
                $fdisplay(fd, "%0d %0d %0d %0d %0d", dones, dut.pred, acc2[0], acc2[1], acc2[2]);
                $display("     run %0d: pred %0d, acc2 %0d %0d %0d",
                         dones, dut.pred, acc2[0], acc2[1], acc2[2]);
                last_pred = dut.pred;
                dones++;
            end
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

    initial begin
        void'($value$plusargs("outdir=%s", outdir));
        fd = $fopen($sformatf("%s/runs.txt", outdir), "w");
        $display("%s timing, image %0d, outputs in %s", PAL ? "PAL" : "NTSC", IMG, outdir);

        TD_DATA = 8'h80;
        SW  = 10'b01_0000_0000;                          // SW8: class on HEX0
        KEY = 4'b1110;                                   // KEY0 pressed: reset
        repeat (10) @(negedge CLOCK_50);
        KEY = 4'b1111;
        repeat (10) @(negedge TD_CLK27);

        for (int k = 0; k < N_FIELDS; k++)
            send_field(1'(k % 2));
        // Blank lines of the next field until the last run is done (2.96 ms = 47 lines).
        for (int l = 0; l < 100 && dones < N_FIELDS; l++)
            send_line(1'(N_FIELDS % 2), 1'b1, 0);
        repeat (10) @(negedge CLOCK_50);
        $fclose(fd);

        check("tiles finished (ticks)", ticks, N_FIELDS);
        check("network starts", starts, N_FIELDS);
        check("network dones", dones, N_FIELDS);
        check("runs with wrong cycle count", bad_latency, 0);
        check("tile writes while the network runs", writes_in_run, 0);
        check("cls_valid after the runs", dut.cls_valid, 1);
        check("cls = last pred", dut.cls, last_pred);
        check("HEX0 shows cls (SW8 up)", HEX0, dut.c_hex0);

        if (fails == 0)
            $display("ALL TESTS PASSED (now run check_classify.py on %s)", outdir);
        else
            $display("*** %0d FAIL(s) ***", fails);
        $fflush();      // results reach the log even if the simulator fails on exit
        $finish;
    end

endmodule

`default_nettype wire
