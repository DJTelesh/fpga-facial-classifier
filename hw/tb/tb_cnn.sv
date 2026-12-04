`timescale 1ns/1ps
`default_nettype none

// The whole CNN-C (cnn.sv) on the 4 validation images of test_vectors/<model>/, back
// to back, against the golden model (sw/python/gen_vectors_cnn.py). The image memory
// behaves like the tile RAM in video_vga: x_data is the word at x_addr one cycle later.
// Checked for every image:
//   - pred against img<k>_pred.hex, and fc2's class sums against img<k>_acc5.hex
//   - after done, every RAM inside the CNN against the golden values, so a wrong
//     result is traced to one layer: in RAM = img<k>_x, a1 = img<k>_c1, a2 = img<k>_c2,
//     a3 = img<k>_c3, h = img<k>_h
//   - one done per start, and start -> done takes exactly RUN_CYCLES clock cycles
// During image 2 a second start is sent in the middle of the run: it must be ignored
// (one done, same results).
//
// Run from the REPO ROOT:
//   iverilog -g2012 -I test_vectors/fer3_cnnc_far10 -o tb_cnn.vvp hw/rtl/mac_unit.sv hw/rtl/weight_rom.sv hw/rtl/requant.sv hw/rtl/ram.sv hw/rtl/dense_layer.sv hw/rtl/conv_layer.sv hw/rtl/cnn.sv hw/tb/tb_cnn.sv
//   vvp -n tb_cnn.vvp
// Other weights: -I test_vectors/<model> -Ptb_cnn.VEC=\"test_vectors/<model>/\"
// (a 4-class model, e.g. fer4_cnnc_far10, also needs -Ptb_cnn.N_CLASSES=4)
// (the cnn file parameters are set from VEC here). About a minute.
module tb_cnn;

    parameter VEC = "test_vectors/fer3_cnnc_far10/";
    parameter int N_CLASSES = 3;                 // 3 (fer3 models) or 4 (fer4: + angry)
    localparam int N_IMG = 4;
    // copy 2304 + 2 to start c1, then each block from LOAD_BIAS to DONE:
    // c1 225,793 + c2 693,505 + c3 678,529 + fc1 64 * (1152 + 3) + 1 + fc2 N * (64 + 3) + 1
    // (1,674,256 for 3 classes, 1,674,323 for 4)
    localparam int RUN_CYCLES = 2306 + 225_793 + 693_505 + 678_529 + 73_921 + N_CLASSES * 67 + 1;

    logic              clk = 0;
    always #10 clk = ~clk;                       // 50 MHz
    logic              rst_n, start, done;
    logic [11:0]       x_addr;
    logic signed [7:0] x_data;
    logic [1:0]        pred;

    cnn #(.C1_W_FILE ({VEC, "c1_w.hex"}),  .C1_B_FILE ({VEC, "c1_b.hex"}),
          .C2_W_FILE ({VEC, "c2_w.hex"}),  .C2_B_FILE ({VEC, "c2_b.hex"}),
          .C3_W_FILE ({VEC, "c3_w.hex"}),  .C3_B_FILE ({VEC, "c3_b.hex"}),
          .FC1_W_FILE({VEC, "fc1_w.hex"}), .FC1_B_FILE({VEC, "fc1_b.hex"}),
          .FC2_W_FILE({VEC, "fc2_w.hex"}), .FC2_B_FILE({VEC, "fc2_b.hex"}),
          .N_CLASSES(N_CLASSES)) dut (
        .clk(clk), .rst_n(rst_n), .start(start),
        .x_data(x_data), .x_addr(x_addr), .pred(pred), .done(done));

    // ---- the image memory: image k (0-3) of imgs_x.hex, one cycle read latency ----
    logic [7:0] imgs [0:N_IMG * 2304 - 1];
    int         img = 0;
    always_ff @(posedge clk)
        x_data <= imgs[img * 2304 + x_addr];

    // ---- golden values of the current image ----
    logic [7:0]  x_exp [0:2303];
    logic [7:0]  c1_exp [0:4607];
    logic [7:0]  c2_exp [0:2303];
    logic [7:0]  c3_exp [0:1151];
    logic [7:0]  h_exp [0:63];
    logic [31:0] acc5_exp [0:N_CLASSES-1];
    logic [7:0]  pred_exp [0:0];

    task automatic load_golden(input int k);
        $readmemh($sformatf("%simg%0d_x.hex", VEC, k), x_exp);
        $readmemh($sformatf("%simg%0d_c1.hex", VEC, k), c1_exp);
        $readmemh($sformatf("%simg%0d_c2.hex", VEC, k), c2_exp);
        $readmemh($sformatf("%simg%0d_c3.hex", VEC, k), c3_exp);
        $readmemh($sformatf("%simg%0d_h.hex", VEC, k), h_exp);
        $readmemh($sformatf("%simg%0d_acc5.hex", VEC, k), acc5_exp);
        $readmemh($sformatf("%simg%0d_pred.hex", VEC, k), pred_exp);
    endtask

    // ---- fc2's class sums, as they come out ----
    logic signed [31:0] acc5 [0:N_CLASSES-1];
    always @(posedge clk)
        if (dut.fc2_valid)
            acc5[dut.fc2_idx] <= dut.fc2_result;

    // ---- clock counter; the cycles on which an accepted start and a done were seen ----
    int cyc = 0, n_done = 0, t_start = 0, t_done = 0;
    always @(posedge clk) begin
        cyc++;
        if (start && !dut.busy) t_start = cyc;
        if (done) begin
            n_done++;
            t_done = cyc;
        end
    end

    int fails = 0;
    task automatic check(input string what, input int got, input int want);
        if (got != want) begin
            fails++;
            $display("  FAIL %s: %0d (expected %0d)", what, got, want);
        end
    endtask

    // compare one RAM inside the CNN with its golden values; report the first wrong word
    task automatic check_ram(input string what, input int n, input int k);
        int bad = 0, first = -1;
        for (int a = 0; a < n; a++) begin
            logic [7:0] got, want;
            case (k)
                0: begin got = dut.in_ram.mem[a]; want = x_exp[a];  end
                1: begin got = dut.a1_ram.mem[a]; want = c1_exp[a]; end
                2: begin got = dut.a2_ram.mem[a]; want = c2_exp[a]; end
                3: begin got = dut.a3_ram.mem[a]; want = c3_exp[a]; end
                default: begin got = dut.h_ram.mem[a]; want = h_exp[a]; end
            endcase
            if (got !== want) begin
                bad++;
                if (first < 0) begin
                    first = a;
                    $display("  FAIL %s: word %0d is %0d, expected %0d", what, a, got, want);
                end
            end
        end
        if (bad > 0) begin
            fails++;
            $display("  FAIL %s: %0d of %0d words wrong", what, bad, n);
        end
    endtask

    initial begin
        int dones0;
        imgs[N_IMG * 2304 - 1] = 'x;
        $readmemh({VEC, "imgs_x.hex"}, imgs);
        if ($isunknown(imgs[N_IMG * 2304 - 1]))
            $fatal(1, "test vectors not loaded -- run vvp from the repo root");

        rst_n = 0;
        start = 0;
        repeat (3) @(negedge clk);
        rst_n = 1;
        repeat (2) @(negedge clk);

        for (int k = 0; k < N_IMG; k++) begin
            int f0;
            string sums;
            f0 = fails;
            img = k;
            load_golden(k);
            dones0 = n_done;
            @(negedge clk);
            start = 1;                           // one-cycle pulse, as video_vga sends it
            @(negedge clk);
            start = 0;
            if (k == 2) begin                    // a start in the middle of a run
                repeat (500_000) @(negedge clk);
                start = 1;
                @(negedge clk);
                start = 0;
            end
            fork
                wait (n_done > dones0);
                begin
                    repeat (2 * RUN_CYCLES) @(posedge clk);
                    $display("TIMEOUT: image %0d, no done", k);
                end
            join_any
            disable fork;
            check("cycles start -> done", t_done - t_start, RUN_CYCLES);
            check("pred", pred, pred_exp[0]);
            for (int c = 0; c < N_CLASSES; c++)
                check($sformatf("class sum %0d", c), acc5[c], $signed(acc5_exp[c]));
            check_ram("in RAM (image)", 2304, 0);
            check_ram("a1 RAM (c1 out)", 4608, 1);
            check_ram("a2 RAM (c2 out)", 2304, 2);
            check_ram("a3 RAM (c3 out)", 1152, 3);
            check_ram("h RAM (fc1 out)", 64, 4);
            repeat (100) @(negedge clk);         // nothing more may happen
            check("done pulses", n_done - dones0, 1);
            sums = "";
            for (int c = 0; c < N_CLASSES; c++)
                sums = {sums, $sformatf(" %0d", acc5[c])};
            $display("%s image %0d: class %0d, sums%s, %0d cycles%s",
                     (fails == f0) ? "PASS" : "FAIL", k, pred, sums,
                     RUN_CYCLES, (k == 2) ? " (a second start mid-run was ignored)" : "");
        end
        if (fails == 0) $display("ALL TESTS PASSED");
        else            $display("*** %0d CHECK(S) FAILED ***", fails);
        $fflush;                                 // vvp here can crash on exit and lose unflushed output
        $finish;
    end

endmodule

`default_nettype wire
