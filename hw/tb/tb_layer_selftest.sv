// Run from the REPO ROOT (the $readmemh paths are relative to it):
//   iverilog -g2012 -o tb_layer_selftest.vvp hw/rtl/mac_unit.sv hw/rtl/weight_rom.sv hw/rtl/dense_layer.sv hw/rtl/hex7seg.sv hw/rtl/layer_selftest.sv hw/tb/tb_layer_selftest.sv
//   vvp -n tb_layer_selftest.vvp
// To see it FAIL, check img0 against img1's answers:
//   iverilog -g2012 -Ptb_layer_selftest.E_FILE=\"test_vectors/img1_acc1.hex\" -o tb_layer_selftest.vvp ...
`timescale 1ns/1ps
`default_nettype none

module tb_layer_selftest;

    parameter E_FILE = "test_vectors/img0_acc1.hex";   // expected results
    localparam int TIMEOUT = 200000;   // cycles; one run takes 147,648

    // 1. one signal per board pin, same widths
    logic       CLOCK_50;
    logic [3:0] KEY;
    logic [9:0] LEDR;
    logic [6:0] HEX0, HEX1, HEX2, HEX3, HEX4, HEX5;

    int fails  = 0;
    int cycles = 0;   // cycles waited for PASS or FAIL

    // 2. the design under test, with repo-root paths since vvp runs there
    layer_selftest #(
        .W_FILE ("test_vectors/w1.hex"),
        .X_FILE ("test_vectors/img0_x.hex"),
        .B_FILE ("test_vectors/b1.hex"),
        .E_FILE (E_FILE)
    ) dut (
        .CLOCK_50 (CLOCK_50),
        .KEY      (KEY),
        .LEDR     (LEDR),
        .HEX0     (HEX0),
        .HEX1     (HEX1),
        .HEX2     (HEX2),
        .HEX3     (HEX3),
        .HEX4     (HEX4),
        .HEX5     (HEX5)
    );

    // A button press: hold KEY[k] down (0) for a few cycles, then let go.
    // Holding it for several cycles checks that one press gives one run.
    task automatic press(input int k);
        @(negedge CLOCK_50) begin
            KEY[k] = 0;
        end
        repeat (5) @(negedge CLOCK_50);
        @(negedge CLOCK_50) begin
            KEY[k] = 1;
        end
    endtask

    task automatic check(input string name, input logic [6:0] actual,
                         input logic [6:0] expected);
        if (actual === expected)
            $display("PASS %s = %b", name, actual);
        else begin
            $display("FAIL %s = %b, expected %b", name, actual, expected);
            fails++;
        end
    endtask

    // 3. 50 MHz clock
    initial CLOCK_50 = 0;
    always #10 CLOCK_50 = ~CLOCK_50;

    initial begin
        KEY = 4'b1111;   // no buttons pressed

        press(0);        // reset
        press(1);        // start

        // wait for the PASS or FAIL light
        while (!(LEDR[1] || LEDR[2]) && cycles < TIMEOUT) begin
            @(negedge CLOCK_50);
            cycles++;
        end
        if (cycles == TIMEOUT)
            $display("FAIL: no PASS or FAIL light after %0d cycles", TIMEOUT);

        check("LEDR[0] running",    LEDR[0],   0);
        check("LEDR[1] pass",       LEDR[1],   1);
        check("LEDR[2] fail",       LEDR[2],   0);
        check("LEDR[9:3] mismatch", LEDR[9:3], 0);

        // 147,648 cycles = 0x0240C0, from tb_dense_layer
        check("HEX5 (0)", HEX5, 7'b1000000);
        check("HEX4 (2)", HEX4, 7'b0100100);
        check("HEX3 (4)", HEX3, 7'b0011001);
        check("HEX2 (0)", HEX2, 7'b1000000);
        check("HEX1 (C)", HEX1, 7'b1000110);
        check("HEX0 (0)", HEX0, 7'b1000000);

        if (fails == 0)
            $display("ALL TESTS PASSED");
        else
            $display("*** %0d FAIL(s) ***", fails);
        $finish;
    end

endmodule

`default_nettype wire
