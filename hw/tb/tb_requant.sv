// Run from the REPO ROOT (the $readmemh and `include paths are relative to it):
//   iverilog -g2012 -o tb_requant.vvp hw/rtl/requant.sv hw/tb/tb_requant.sv
//   vvp -n tb_requant.vvp
// int8 only for now: requant clamps at a hardcoded 127.
`timescale 1ns/1ps
`default_nettype none

module tb_requant;

    `include "test_vectors/quant_params.svh"   // M1, S1, written by gen_vectors.py

    localparam int DW       = 8;     // DATA_WIDTH
    localparam int AW       = 32;    // ACC_WIDTH, from arithmetic_contract.md section 4
    localparam int N_HIDDEN = 64;
    localparam int N_IMAGES = 4;     // must match N_IMAGES in gen_vectors.py

    // 1. one signal per requant port, same widths
    logic          clk;
    logic          rst_n;
    logic          in_valid;
    logic [5:0]    in_idx;
    logic [AW-1:0] acc;
    logic          out_valid;
    logic [5:0]    out_idx;
    logic [DW-1:0] h;

    //for python golden numbers
    logic signed [AW-1:0] acc_mem [0:N_HIDDEN-1];
    logic        [DW-1:0] h_mem   [0:N_HIDDEN-1];

    int fails = 0;          // directed-test failures
    int golden_fails = 0;   // golden h_q mismatches

    // 2. the design under test, ports connected by name
    requant #(.ACC_WIDTH(AW), .M1(M1), .S1(S1), .IDX_WIDTH(6), .DATA_WIDTH(DW)) dut (
        .clk       (clk),
        .rst_n     (rst_n),
        .in_valid  (in_valid),
        .in_idx    (in_idx),
        .acc       (acc),
        .out_valid (out_valid),
        .out_idx   (out_idx),
        .h         (h)
    );

    // Every task drives inputs on the negedge, so requant captures them on the
    // NEXT posedge. h only reflects a send() after one more clock edge, which is
    // why every check comes after idle().
    task automatic send(input logic signed [AW-1:0] a, input logic [5:0] idx);
        @(negedge clk) begin
            in_valid = 1;
            acc      = a;
            in_idx   = idx;
        end
    endtask

    task automatic idle();
        @(negedge clk) begin
            in_valid = 0;
        end
    endtask

    task automatic do_reset();
        in_valid = 0;
        repeat (3) @(negedge clk) begin
            rst_n = 0;
        end
        @(negedge clk) begin
            rst_n = 1;
        end
    endtask

    task automatic check(input string name, input logic signed [AW-1:0] a,
                         input logic [DW-1:0] expected);
        if (out_valid === 1 && h === expected)
            $display("PASS %s: acc = %0d -> h = %0d", name, a, h);
        else begin
            $display("FAIL %s: acc = %0d -> h = %0d (out_valid %b), expected %0d",
                     name, a, h, out_valid, expected);
            fails++;
        end
    endtask

    // 3. 50 MHz clock
    initial clk = 0;
    always #10 clk = ~clk;

    initial begin
        rst_n    = 0;
        in_valid = 0;
        in_idx   = 0;
        acc      = 0;
        $display("M1 %0d, S1 %0d from test_vectors/quant_params.svh", M1, S1);

        // Expected values from the contract formula, section 6:
        //   h = clamp((acc * M1 + 2^(S1-1)) >> S1, 0, 127)

        // test 1: negative acc is the ReLU, h = 0
        do_reset();
        send(-1, 0);
        idle();
        check("test 1 (negative)", -1, 0);

        // test 2: largest acc that still rounds DOWN to 0
        send(4408, 0);
        idle();
        check("test 2 (rounds to 0)", 4408, 0);

        // test 3: one more and it rounds UP to 1
        send(4409, 0);
        idle();
        check("test 3 (rounds to 1)", 4409, 1);

        // test 4: would be 128 before the clamp, saturates to 127
        send(1124139, 0);
        idle();
        check("test 4 (saturate)", 1124139, 127);

        // test 5: largest int32, the product needs 47 bits
        send(2147483647, 0);
        idle();
        check("test 5 (max acc)", 2147483647, 127);

        // test 6, GOLDEN: every hidden activation of every dumped image vs infer_int()
        for (int k = 0; k < N_IMAGES; k++) begin
            $readmemh($sformatf("test_vectors/img%0d_acc1.hex", k), acc_mem);
            $readmemh($sformatf("test_vectors/img%0d_h.hex", k),    h_mem);
            if ($isunknown(acc_mem[0]) || $isunknown(h_mem[0]))
                $fatal(1, "test vectors not loaded -- run vvp from the repo root");
            for (int j = 0; j < N_HIDDEN; j++) begin
                send(acc_mem[j], j);
                idle();
                if (out_valid !== 1 || out_idx !== j || h !== h_mem[j]) begin
                    golden_fails++;
                    if (golden_fails <= 10)   // don't bury the log
                        $display("FAIL GOLDEN img %0d neuron %0d: h = %0d (idx %0d), expected %0d",
                                 k, j, h, out_idx, h_mem[j]);
                end
            end
        end
        $display("GOLDEN: %0d/%0d hidden activations match",
                 N_IMAGES*N_HIDDEN - golden_fails, N_IMAGES*N_HIDDEN);

        if (fails == 0 && golden_fails == 0)
            $display("ALL TESTS PASSED");
        else
            $display("*** %0d directed FAIL(s), %0d golden mismatch(es) ***",
                     fails, golden_fails);
        $finish;
    end

endmodule

`default_nettype wire
