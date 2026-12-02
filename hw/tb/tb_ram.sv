// Run from the REPO ROOT (the $readmemh paths are relative to it):
//   iverilog -g2012 -o tb_ram.vvp hw/rtl/ram.sv hw/tb/tb_ram.sv
//   vvp -n tb_ram.vvp
`timescale 1ns/1ps
`default_nettype none

module tb_ram;

    localparam int DW    = 8;              // DATA_WIDTH
    localparam int DEPTH = 64;             // one word per hidden neuron
    localparam int AD    = $clog2(DEPTH);  // address width

    // 1. one signal per RAM port, same widths
    logic          clk;
    logic [AD-1:0] waddr;
    logic          wen;
    logic [DW-1:0] wdata;
    logic [AD-1:0] raddr;
    logic [DW-1:0] rdata;

    //for python golden numbers: img0's hidden activations, what this RAM will hold
    logic [DW-1:0] h_mem [0:DEPTH-1];

    int fails = 0;          // directed-test failures
    int golden_fails = 0;   // readback mismatches

    // 2. the design under test, ports connected by name
    ram #(.DATA_WIDTH(DW), .DEPTH(DEPTH)) dut (
        .clk   (clk),
        .waddr (waddr),
        .wen   (wen),
        .wdata (wdata),
        .raddr (raddr),
        .rdata (rdata)
    );

    // Every task drives inputs on the negedge, so the RAM captures them on the
    // NEXT posedge. rdata only reflects a read_word() after one more clock edge,
    // which is why every check comes after idle().
    task automatic write_word(input logic [AD-1:0] a, input logic [DW-1:0] d);
        @(negedge clk) begin
            wen   = 1;
            waddr = a;
            wdata = d;
        end
    endtask

    task automatic read_word(input logic [AD-1:0] a);
        @(negedge clk) begin
            wen   = 0;
            raddr = a;
        end
    endtask

    task automatic idle();
        @(negedge clk) begin
            wen = 0;
        end
    endtask

    task automatic check(input string name, input logic [DW-1:0] expected);
        if (rdata === expected)
            $display("PASS %s: rdata = %0d", name, rdata);
        else begin
            $display("FAIL %s: rdata = %0d, expected %0d", name, rdata, expected);
            fails++;
        end
    endtask

    // 3. 50 MHz clock
    initial clk = 0;
    always #10 clk = ~clk;

    initial begin
        wen   = 0;
        waddr = 0;
        wdata = 0;
        raddr = 0;

        // test 1, GOLDEN: write img0's 64 activations, then read every one back
        $readmemh("test_vectors/img0_h.hex", h_mem);
        if ($isunknown(h_mem[0]))
            $fatal(1, "test vectors not loaded -- run vvp from the repo root");
        for (int k = 0; k < DEPTH; k++) begin
            write_word(k, h_mem[k]);
        end
        for (int k = 0; k < DEPTH; k++) begin
            read_word(k);
            idle();
            if (rdata !== h_mem[k]) begin
                golden_fails++;
                if (golden_fails <= 10)   // don't bury the log
                    $display("FAIL GOLDEN addr %0d: rdata = %0d, expected %0d",
                             k, rdata, h_mem[k]);
            end
        end
        $display("GOLDEN: %0d/%0d words read back", DEPTH - golden_fails, DEPTH);

        // test 2: read latency. Right after raddr changes, rdata still holds the
        // previous word; the new word shows up one cycle later.
        write_word(1, 8'h11);
        write_word(2, 8'h22);
        read_word(1);
        idle();
        read_word(2);
        check("test 2 (right after raddr changes)", 8'h11);
        idle();
        check("test 2 (one cycle later)", 8'h22);

        // test 3: wen=0 does not write
        @(negedge clk) begin
            wen   = 0;
            waddr = 2;
            wdata = 8'h33;
        end
        read_word(2);
        idle();
        check("test 3 (wen=0 holds)", 8'h22);

        // test 4: read and write the same address in the same cycle.
        // The read returns the OLD word; the new one is there a cycle later.
        @(negedge clk) begin
            wen   = 1;
            waddr = 2;
            wdata = 8'h44;
            raddr = 2;
        end
        idle();
        check("test 4 (same cycle: old word)", 8'h22);
        idle();
        check("test 4 (next cycle: new word)", 8'h44);

        if (fails == 0 && golden_fails == 0)
            $display("ALL TESTS PASSED");
        else
            $display("*** %0d directed FAIL(s), %0d golden mismatch(es) ***",
                     fails, golden_fails);
        $finish;
    end

endmodule

`default_nettype wire
