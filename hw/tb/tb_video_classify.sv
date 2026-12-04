// The whole video_vga top level with a FER face as the camera picture: checks the glue
// between the video path and the two networks (tile-ready synchroniser, start/running/
// done, the tile RAM copies, pixel - 128 flip, the SW[6] choice), then hands each
// classified tile to Python.
//
// The BT.656 stream draws validation image IMG (test_vectors/fer4_far/imgs_x.hex) into the face
// box: each tile pixel's 8 samples x 4 lines get luma 16 + p*219/255 (rounded), so the
// tile the hardware builds is close to the image (the stretch back to 0-255 can be off
// by one). Outside the box the picture is mid-grey. Four fields are sent (PAL: the
// first is stored with no row offset, so its tile is shifted; the next ones are aligned),
// then blank lines until the last runs are done.
//
// Checked here, dense network:
//   - one network start per finished tile, and one done per start
//   - every run takes 147,850 cycles from start to done (as tb_network / the board)
//   - no tile write while the network is running (the read-during-write argument)
//   - cls / cls_valid follow the last result
// CNN (a run is longer than a field, so 4 fields give 2 runs, PAL or NTSC):
//   - it starts on exactly the new tiles that arrive while it is idle; one done per start
//   - every run takes 1,674,256 cycles, start edge to done edge (as tb_cnn)
//   - no tile write while it copies the tile, and its copy (in RAM) equals the tile
//   - cnn_cls / cnn_cls_valid follow its last result
// SW[6] (SW[8] up): 0 = the dense network's class on HEX0 and the face box, HEX5 blank;
// 1 = the CNN's class there, C on HEX5.
// Written to OUTDIR for check_classify.py: tile_run<k>.hex (the tile RAM the network
// read, dumped at done) and runs.txt (k, pred, and the layer-2 sums acc2 taken
// from inside the network); for the CNN, cnn_run<k>.hex (its in RAM: the copied tile,
// pixel - 128) and cnn_runs.txt (k, pred, and fc2's class sums). The script runs
// the Python golden models on each dumped tile and checks the class and every sum
// match exactly.
//
// Run from the REPO ROOT (weights are read from test_vectors/fer4_far/ and
// test_vectors/fer4_cnnc_far10/, as on the board; NC = 4 classes):
//   iverilog -g2012 -I test_vectors/fer4_far -I test_vectors/fer4_cnnc_far10 -o tb_video_classify.vvp hw/tb/tb_video_classify.sv hw/rtl/video_vga.sv hw/rtl/video_probe.sv hw/rtl/bt656_rx.sv hw/rtl/video_stats.sv hw/rtl/av_config.sv hw/rtl/hex7seg.sv hw/ip/intel_up/*.v hw/rtl/frame_writer.sv hw/rtl/frame_ram.sv hw/rtl/tile_builder.sv hw/rtl/vga_out.sv hw/rtl/network.sv hw/rtl/dense_layer.sv hw/rtl/conv_layer.sv hw/rtl/cnn.sv hw/rtl/mac_unit.sv hw/rtl/requant.sv hw/rtl/ram.sv hw/rtl/weight_rom.sv
//   vvp -n tb_video_classify.vvp +outdir=<dir>
//   venv/Scripts/python.exe hw/tb/check_classify.py <dir>
// Other image: -Ptb_video_classify.IMG=1 (0-3). NTSC: -Ptb_video_classify.PAL=0.
// A few minutes per run. On this Windows setup vvp (oss-cad-suite) can segfault on exit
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
    localparam int N_FIELDS = 4;
    localparam int NC = 4;                               // classes (video_vga N_CLASSES)
    localparam int RUN_CYCLES = 147_649 + NC * 67;       // tb_network: 147,917 for 4 classes
    localparam int CNN_RUNS = 2;                         // CNN runs in N_FIELDS fields
    localparam int CNN_RUN_CYCLES = 1_674_055 + NC * 67; // tb_cnn: 1,674,323 for 4 classes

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

    localparam CV = "test_vectors/fer4_cnnc_far10/";
    video_vga #(
        .W1_FILE("test_vectors/fer4_far/w1.hex"), .B1_FILE("test_vectors/fer4_far/b1.hex"),
        .W2_FILE("test_vectors/fer4_far/w2.hex"), .B2_FILE("test_vectors/fer4_far/b2.hex"),
        .C1_W_FILE ({CV, "c1_w.hex"}),  .C1_B_FILE ({CV, "c1_b.hex"}),
        .C2_W_FILE ({CV, "c2_w.hex"}),  .C2_B_FILE ({CV, "c2_b.hex"}),
        .C3_W_FILE ({CV, "c3_w.hex"}),  .C3_B_FILE ({CV, "c3_b.hex"}),
        .FC1_W_FILE({CV, "fc1_w.hex"}), .FC1_B_FILE({CV, "fc1_b.hex"}),
        .FC2_W_FILE({CV, "fc2_w.hex"}), .FC2_B_FILE({CV, "fc2_b.hex"}),
        .N_CLASSES(NC)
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
    initial $readmemh("test_vectors/fer4_far/imgs_x.hex", imgs);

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
    int    fd, fdc;
    int    ticks = 0, starts = 0, dones = 0, bad_latency = 0, writes_in_run = 0;
    int    start_edge = 0, edge_n = 0;
    int    cnn_starts = 0, cnn_dones = 0, cnn_bad_latency = 0, cnn_start_edge = 0, cnn_edge = 0;
    int    idle_tiles = 0, writes_in_copy = 0, bad_copies = 0;
    logic  tick_prev = 0;
    logic [1:0] last_pred, last_cnn_pred;
    logic signed [31:0] acc2 [NC];                       // layer-2 sums of the current run
    logic signed [31:0] acc5 [NC];                       // the CNN's fc2 sums, current run
    string sums2, sums5;                                 // them as text

    always @(posedge TD_CLK27) begin
        if (dut.vrst_sync[1]) begin
            if (dut.tile_tick !== tick_prev)
                ticks++;
            tick_prev = dut.tile_tick;
            if (dut.t_we && dut.running)
                writes_in_run++;
            if (dut.t_we && dut.cnn_net.copying)
                writes_in_copy++;
        end
    end

    // The CNN's side, on CLOCK_50 (values before this edge's updates, as below)
    always @(posedge CLOCK_50) begin
        cnn_edge++;
        if (dut.rst_sync[1]) begin
            if (dut.tile_tick_2 != dut.tile_tick_3 && !dut.cnn_running)
                idle_tiles++;                            // a new tile the CNN should take
            if (dut.cnn_net.fc2_valid)
                acc5[dut.cnn_net.fc2_idx] = dut.cnn_net.fc2_result;
            if (dut.cnn_start) begin
                cnn_starts++;
                cnn_start_edge = cnn_edge;
            end
            if (dut.cnn_net.c1_start) begin              // copy finished: in RAM = the tile?
                int bad;                                 // static: set to 0 on every use
                bad = 0;
                for (int a = 0; a < TN * TN; a++)
                    if (dut.cnn_net.in_ram.mem[a] !== (dut.tile_cnn.mem[a] ^ 8'h80))
                        bad++;
                if (bad > 0) begin
                    bad_copies++;
                    $display("FAIL CNN run %0d: %0d words of its copy differ from the tile",
                             cnn_dones, bad);
                end
            end
            if (dut.cnn_done) begin
                if (cnn_edge - cnn_start_edge != CNN_RUN_CYCLES) begin
                    cnn_bad_latency++;
                    $display("FAIL CNN run %0d took %0d cycles, expected %0d",
                             cnn_dones, cnn_edge - cnn_start_edge, CNN_RUN_CYCLES);
                end
                $writememh($sformatf("%s/cnn_run%0d.hex", outdir, cnn_dones), dut.cnn_net.in_ram.mem);
                sums5 = "";
                for (int c = 0; c < NC; c++)
                    sums5 = {sums5, $sformatf(" %0d", acc5[c])};
                $fdisplay(fdc, "%0d %0d%s", cnn_dones, dut.cnn_pred, sums5);
                $display(" CNN run %0d: pred %0d, acc5%s",
                         cnn_dones, dut.cnn_pred, sums5);
                last_cnn_pred = dut.cnn_pred;
                cnn_dones++;
            end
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
                sums2 = "";
                for (int c = 0; c < NC; c++)
                    sums2 = {sums2, $sformatf(" %0d", acc2[c])};
                $fdisplay(fd, "%0d %0d%s", dones, dut.pred, sums2);
                $display("     run %0d: pred %0d, acc2%s",
                         dones, dut.pred, sums2);
                last_pred = dut.pred;
                dones++;
            end
        end
    end

    int fails = 0;

    // DE1-SoC 7-segment patterns for 0-3 (active low, bit 0 = segment a)
    function automatic logic [6:0] seg(input logic [1:0] v);
        case (v)
            2'd0:    return 7'b1000000;
            2'd1:    return 7'b1111001;
            2'd2:    return 7'b0100100;
            default: return 7'b0110000;     // 3, angry
        endcase
    endfunction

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
        fd  = $fopen($sformatf("%s/runs.txt", outdir), "w");
        fdc = $fopen($sformatf("%s/cnn_runs.txt", outdir), "w");
        $display("%s timing, image %0d, outputs in %s", PAL ? "PAL" : "NTSC", IMG, outdir);

        TD_DATA = 8'h80;
        SW  = 10'b01_0000_0000;                          // SW8: class on HEX0
        KEY = 4'b1110;                                   // KEY0 pressed: reset
        repeat (10) @(negedge CLOCK_50);
        KEY = 4'b1111;
        repeat (10) @(negedge TD_CLK27);

        for (int k = 0; k < N_FIELDS; k++)
            send_field(1'(k % 2));
        // Blank lines of the next field until the last runs are done: the dense network's
        // within 47 lines (2.96 ms), the CNN's within about 500 (NTSC: it started on the
        // last tile, 33.5 ms = 527 lines before its done, ~28 of them in the last field).
        for (int l = 0; l < 1000 && (dones < N_FIELDS || cnn_dones < CNN_RUNS); l++)
            send_line(1'(N_FIELDS % 2), 1'b1, 0);
        repeat (10) @(negedge CLOCK_50);
        $fclose(fd);
        $fclose(fdc);

        check("tiles finished (ticks)", ticks, N_FIELDS);
        check("network starts", starts, N_FIELDS);
        check("network dones", dones, N_FIELDS);
        check("runs with wrong cycle count", bad_latency, 0);
        check("tile writes while the network runs", writes_in_run, 0);
        check("cls_valid after the runs", dut.cls_valid, 1);
        check("cls = last pred", dut.cls, last_pred);

        check("CNN dones", cnn_dones, CNN_RUNS);
        check("CNN starts", cnn_starts, cnn_dones);
        check("CNN starts = new tiles while the CNN was idle", cnn_starts, idle_tiles);
        check("CNN runs with wrong cycle count", cnn_bad_latency, 0);
        check("tile writes while the CNN copies the tile", writes_in_copy, 0);
        check("CNN copies different from the tile", bad_copies, 0);
        check("cnn_cls_valid after the runs", dut.cnn_cls_valid, 1);
        check("cnn_cls = last CNN pred", dut.cnn_cls, last_cnn_pred);

        // SW[6] with SW[8] up. Segments from the DE1-SoC table, not from hex7seg.
        SW[6] = 0;
        #1;
        check("SW6 down: HEX0 shows the dense network's class", HEX0, seg(dut.cls));
        check("SW6 down: HEX5 blank", HEX5, 7'h7F);
        check("SW6 down: face box gets cls", dut.vga.cls, dut.cls);
        check("SW6 down: face box gets cls_valid", dut.vga.cls_valid, dut.cls_valid);
        SW[6] = 1;
        #1;
        check("SW6 up: HEX0 shows the CNN's class", HEX0, seg(dut.cnn_cls));
        check("SW6 up: HEX5 shows C", HEX5, 7'b1000110);
        check("SW6 up: face box gets cnn_cls", dut.vga.cls, dut.cnn_cls);
        check("SW6 up: face box gets cnn_cls_valid", dut.vga.cls_valid, dut.cnn_cls_valid);
        check("HEX4-HEX1 blank (SW8 up)", {HEX4, HEX3, HEX2, HEX1}, {4{7'h7F}});

        if (fails == 0)
            $display("ALL TESTS PASSED (now run check_classify.py on %s)", outdir);
        else
            $display("*** %0d FAIL(s) ***", fails);
        $fflush();      // results reach the log even if the simulator fails on exit
        $finish;
    end

endmodule

`default_nettype wire
