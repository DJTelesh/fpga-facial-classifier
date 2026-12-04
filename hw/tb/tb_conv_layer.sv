`timescale 1ns/1ps
`default_nettype none

// conv_layer + requant for one CNN-C conv layer, against the golden model
// (test_vectors/<model>/, written by sw/python/gen_vectors_cnn.py).
//
// The layer's input map is a memory here, loaded from the golden values: the image
// (x_q = pixel - 128) for c1, the golden c1 output for c2, the golden c2 output for c3.
// So each layer is tested on its own, with exactly the input it would get.
// Checked:
//   - every pooled sum (conv_layer's result) against img<k>_c<L>_pool.hex
//   - every activation (after requant, this layer's M and S) against img<k>_c<L>.hex
//   - outputs come in order 0, 1, 2, ... (out_idx), each exactly once
//   - one done, and the layer is busy (first bias load to DONE) for
//     1 + N_OUT * (4 * (9*C_IN + 3) + 1) cycles
// On a pooled-sum mismatch, img0_c<L>_conv.hex has every sum before pooling.
//
// Run from the REPO ROOT:
//   iverilog -g2012 -I test_vectors/fer3_cnnc -Ptb_conv_layer.LAYER=2 -o tb_conv_layer.vvp hw/rtl/mac_unit.sv hw/rtl/weight_rom.sv hw/rtl/requant.sv hw/rtl/conv_layer.sv hw/tb/tb_conv_layer.sv
//   vvp -n tb_conv_layer.vvp
// LAYER = 1, 2 or 3; another image: -Ptb_conv_layer.IMG=1 (0-3). Other weights, e.g.
// fer3_cnnc_far10: -I test_vectors/fer3_cnnc_far10 -Ptb_conv_layer.VEC=\"test_vectors/fer3_cnnc_far10/\"
module tb_conv_layer;

    parameter int LAYER = 2;                    // 1, 2 or 3
    parameter int IMG   = 0;                    // validation image 0-3
    parameter VEC = "test_vectors/fer3_cnnc/";  // weights and golden values (with -I: same folder)

    `include "cnn_params.svh"                   // C1_M, C1_S, ... (gen_vectors_cnn.py)

    localparam int C_IN  = (LAYER == 1) ? 1  : (LAYER == 2) ? 8  : 16;
    localparam int C_OUT = (LAYER == 1) ? 8  : (LAYER == 2) ? 16 : 32;
    localparam int H     = (LAYER == 1) ? 48 : (LAYER == 2) ? 24 : 12;
    localparam int M     = (LAYER == 1) ? C1_M : (LAYER == 2) ? C2_M : C3_M;
    localparam int S     = (LAYER == 1) ? C1_S : (LAYER == 2) ? C2_S : C3_S;
    localparam int HO    = H / 2;
    localparam int N_IN  = C_IN * H * H;
    localparam int N_OUT = C_OUT * HO * HO;
    localparam int OIW   = $clog2(N_OUT);
    localparam int CYCLES = 1 + N_OUT * (4 * (9 * C_IN + 3) + 1);   // busy cycles
    // the file names have the same length for every layer
    localparam W_FILE = {VEC, (LAYER == 1) ? "c1_w.hex" : (LAYER == 2) ? "c2_w.hex" : "c3_w.hex"};
    localparam B_FILE = {VEC, (LAYER == 1) ? "c1_b.hex" : (LAYER == 2) ? "c2_b.hex" : "c3_b.hex"};

    logic                       clk = 0;
    always #10 clk = ~clk;                      // 50 MHz
    logic                       rst_n, start;
    logic [$clog2(N_IN)-1:0]    x_addr;
    logic signed [7:0]          x_data;
    logic                       valid, done;
    logic [OIW-1:0]             out_idx;
    logic signed [31:0]         result;
    logic                       a_valid;
    logic [OIW-1:0]             a_idx;
    logic [7:0]                 a;

    conv_layer #(.C_IN(C_IN), .C_OUT(C_OUT), .H(H), .W_FILE(W_FILE), .B_FILE(B_FILE)) dut (
        .clk(clk), .rst_n(rst_n), .start(start),
        .x_data(x_data), .x_addr(x_addr),
        .valid(valid), .out_idx(out_idx), .result(result), .done(done));

    requant #(.ACC_WIDTH(32), .M1(M), .S1(S), .IDX_WIDTH(OIW), .DATA_WIDTH(8)) rq (
        .clk(clk), .rst_n(rst_n),
        .in_valid(valid), .in_idx(out_idx), .acc(result),
        .out_valid(a_valid), .out_idx(a_idx), .h(a));

    // ---- the input map: x_data is the word at x_addr one cycle later ----
    logic [7:0]  in_mem   [0:N_IN-1];
    logic [31:0] pool_exp [0:N_OUT-1];
    logic [7:0]  act_exp  [0:N_OUT-1];

    always_ff @(posedge clk)
        x_data <= in_mem[x_addr];

    initial begin
        string d, prev;
        d    = VEC;
        prev = (LAYER == 1) ? "x" : (LAYER == 2) ? "c1" : "c2";
        in_mem[N_IN-1]    = 'x;
        pool_exp[N_OUT-1] = 'x;
        act_exp[N_OUT-1]  = 'x;
        $readmemh($sformatf("%simg%0d_%s.hex", d, IMG, prev), in_mem);
        $readmemh($sformatf("%simg%0d_c%0d_pool.hex", d, IMG, LAYER), pool_exp);
        $readmemh($sformatf("%simg%0d_c%0d.hex", d, IMG, LAYER), act_exp);
        if ($isunknown(in_mem[N_IN-1]) || $isunknown(pool_exp[N_OUT-1]) || $isunknown(act_exp[N_OUT-1]))
            $fatal(1, "test vectors not loaded -- run vvp from the repo root");
    end

    // ---- checks, on every clock ----
    int n_out = 0, n_act = 0, n_done = 0, cycles = 0;
    int pool_fails = 0, act_fails = 0, order_fails = 0, fails = 0;

    always @(posedge clk) begin
        if (dut.current_state != dut.IDLE) cycles++;   // busy: first bias load to DONE
        if (valid) begin
            if (out_idx != n_out[OIW-1:0]) begin
                order_fails++;
                if (order_fails <= 5) $display("ORDER: output %0d has out_idx %0d", n_out, out_idx);
            end
            if (result !== $signed(pool_exp[out_idx])) begin
                pool_fails++;
                if (pool_fails <= 5)
                    $display("POOL MISMATCH at %0d (c %0d, Y %0d, X %0d): got %0d, expected %0d",
                             out_idx, out_idx / (HO * HO), (out_idx / HO) % HO, out_idx % HO,
                             result, $signed(pool_exp[out_idx]));
            end
            n_out++;
        end
        if (a_valid) begin
            if (a !== act_exp[a_idx]) begin
                act_fails++;
                if (act_fails <= 5)
                    $display("ACTIVATION MISMATCH at %0d: got %0d, expected %0d", a_idx, a, act_exp[a_idx]);
            end
            n_act++;
        end
        if (done)
            n_done++;
    end

    task automatic check(input string what, input int got, input int want);
        $display("%s %s: %0d (expected %0d)", (got == want) ? "PASS" : "FAIL", what, got, want);
        if (got != want) fails++;
    endtask

    initial begin
        $display("tb_conv_layer: layer c%0d (%0d -> %0d channels, %0d x %0d input), image %0d",
                 LAYER, C_IN, C_OUT, H, H, IMG);
        rst_n = 0;
        start = 0;
        repeat (3) @(negedge clk);
        rst_n = 1;
        @(negedge clk);
        start = 1;                          // one-cycle start pulse, like network.sv
        @(negedge clk);
        start = 0;
        fork
            wait (n_done == 1);
            begin
                repeat (2 * CYCLES) @(posedge clk);
                $display("TIMEOUT: no done after %0d cycles", 2 * CYCLES);
            end
        join_any
        disable fork;
        repeat (5) @(posedge clk);          // let the last activation through requant

        check("pooled sums wrong", pool_fails, 0);
        check("activations wrong", act_fails, 0);
        check("outputs out of order", order_fails, 0);
        check("pooled sums seen", n_out, N_OUT);
        check("activations seen", n_act, N_OUT);
        check("done pulses", n_done, 1);
        check("busy cycles", cycles, CYCLES);
        if (fails == 0) $display("ALL TESTS PASSED");
        else            $display("*** %0d CHECK(S) FAILED ***", fails);
        $fflush;                            // vvp here can crash on exit and lose unflushed output
        $finish;
    end

endmodule

`default_nettype wire
