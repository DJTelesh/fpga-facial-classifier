// Run from the REPO ROOT (the $readmemh paths are relative to it):
//   iverilog -g2012 -o tb_weight_rom.vvp hw/rtl/weight_rom.sv hw/tb/tb_weight_rom.sv
//   vvp -n tb_weight_rom.vvp
// int16 configuration (vectors from gen_vectors.py --bits 16):
//   iverilog -g2012 -Ptb_weight_rom.DW=16 -o tb_weight_rom.vvp ...
`timescale 1ns/1ps
`default_nettype none

module tb_weight_rom;

    parameter int DW = 8;     // DATA_WIDTH
    localparam int N_IN     = 2304;
    localparam int N_HIDDEN = 64;
    localparam int DEPTH    = N_HIDDEN*N_IN;   // all of W1
    localparam int AD       = $clog2(DEPTH);   // address width
    localparam int N_READS  = 4;               // addresses 0-3

    // int8 vectors live at the top, int16 in int16/
    localparam W1_FILE = (DW == 8) ? "test_vectors/w1.hex" : "test_vectors/int16/w1.hex";

    // 1. one signal per ROM port, same widths and signedness
    logic                 clk;
    logic        [AD-1:0] addr;
    logic signed [DW-1:0] data;

    //for python golden numbers
    logic signed [DW-1:0] w_mem [0:DEPTH-1];

    int fails = 0;
    int prev;               // address the ROM captured at the last posedge

    // 2. the design under test, ports connected by name
    weight_rom #(.DATA_WIDTH(DW), .DEPTH(DEPTH), .INIT_FILE(W1_FILE)) dut (
        .clk  (clk),
        .addr (addr),
        .data (data)
    );

    // Every task drives addr on the negedge, so the ROM captures it on the
    // NEXT posedge. data only shows that word after that edge, which is why
    // each check right after read() expects the PREVIOUS address's word.
    task automatic read(input logic [AD-1:0] a);
        @(negedge clk);
        addr = a;
    endtask

    task automatic idle();
        @(negedge clk);
    endtask

    task automatic check(input string name, input int exp_addr);
        if (data === w_mem[exp_addr])
            $display("PASS %s: addr = %0d, data = %h (word %0d)",
                     name, addr, data, exp_addr);
        else begin
            $display("FAIL %s: addr = %0d, data = %h, expected %h (word %0d)",
                     name, addr, data, w_mem[exp_addr], exp_addr);
            fails++;
        end
    endtask

    // 3. 50 MHz clock
    initial clk = 0;
    always #10 clk = ~clk;

    initial begin
        // park on the last word so the first read of address 0 visibly changes data
        addr = DEPTH-1;
        prev = DEPTH-1;

        $display("DATA_WIDTH %0d, weights from %s", DW, W1_FILE);
        $readmemh(W1_FILE, w_mem);
        if ($isunknown(w_mem[0]) || $isunknown(w_mem[DEPTH-1]))
            $fatal(1, "test vectors not loaded -- run vvp from the repo root");

        // the parked word has gone through the register
        idle();
        check("parked", prev);

        // test 1, LATENCY: addresses 0-3 back to back, one per clock.
        // Each word must show up exactly one cycle after its address.
        for (int k = 0; k < N_READS; k++) begin
            read(k);
            check($sformatf("cycle %0d", k), prev);
            prev = k;
        end
        idle();
        check($sformatf("cycle %0d", N_READS), prev);

        if (fails == 0)
            $display("ALL TESTS PASSED");
        else
            $display("*** %0d FAIL(s) ***", fails);
        $finish;
    end

endmodule

`default_nettype wire
