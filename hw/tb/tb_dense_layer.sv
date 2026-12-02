`timescale 1ns/1ps
`default_nettype none

module tb_dense_layer;

    localparam int DW       = 8;     // DATA_WIDTH
    localparam int AW       = 32;    // ACC_WIDTH, from arithmetic_contract.md section 4
    localparam int N_IN     = 2304;
    localparam int N_OUT    = 64;
    localparam int TIMEOUT  = N_OUT*(N_IN+10);   // cycles before giving up on done

    // 1. one signal per dense_layer port, same widths and signedness
    logic                       clk;
    logic                       rst_n;
    logic                       start;
    logic signed [DW-1:0]       x_data;
    logic [$clog2(N_IN)-1:0]    x_addr;
    logic                       valid;
    logic [$clog2(N_OUT)-1:0]   neuroIDX;
    logic signed [AW-1:0]       result;
    logic                       done;

    //for python golden numbers
    logic signed [AW-1:0] exp_mem [0:N_OUT-1];

    int golden_fails = 0;   // neurons whose result is wrong
    int order_fails  = 0;   // valid pulses with the wrong neuroIDX
    int n_seen       = 0;   // valid pulses seen so far
    int cycles       = 0;   // clock cycles from LOAD_BIAS of neuron 0 to done

    // 2. the design under test, ports connected by name
    dense_layer #(.DATA_WIDTH(DW), .ACC_WIDTH(AW), .N_IN(N_IN), .N_OUT(N_OUT)) dut (
        .clk      (clk),
        .rst_n    (rst_n),
        .start    (start),
        .x_data   (x_data),
        .x_addr   (x_addr),
        .valid    (valid),
        .neuroIDX (neuroIDX),
        .result   (result),
        .done     (done)
    );

    // the input image, now outside dense_layer: x_data is the word at x_addr
    // one cycle later, as dense_layer expects
    weight_rom #(.DATA_WIDTH(DW), .DEPTH(N_IN), .INIT_FILE("test_vectors/img0_x.hex")) x_rom (
        .clk  (clk),
        .addr (x_addr),
        .data (x_data)
    );

    // Every task drives inputs on the negedge, so the FSM captures them on the
    // NEXT posedge. valid and done come from the state register, so they are
    // stable when sampled on a negedge.
    task automatic do_reset();
        start = 0;
        repeat (3) @(negedge clk) begin
            rst_n = 0;
        end
        @(negedge clk) begin
            rst_n = 1;
        end
    endtask

    // start high for exactly one cycle; the FSM is in LOAD_BIAS when this returns
    task automatic pulse_start();
        @(negedge clk) begin
            start = 1;
        end
        @(negedge clk) begin
            start = 0;
        end
    endtask

    task automatic check(input int k);
        if (neuroIDX !== k) begin
            $display("FAIL ORDER valid #%0d: neuroIDX = %0d, expected %0d", k, neuroIDX, k);
            order_fails++;
        end
        if (result !== exp_mem[neuroIDX]) begin
            golden_fails++;
            if (golden_fails <= 10)   // don't bury the log
                $display("FAIL GOLDEN neuron %0d: result = %0d, expected %0d",
                         neuroIDX, result, exp_mem[neuroIDX]);
        end
    endtask

    // 3. 50 MHz clock
    initial clk = 0;
    always #10 clk = ~clk;

    initial begin
        rst_n = 0;
        start = 0;

        $readmemh("test_vectors/img0_acc1.hex", exp_mem);
        if ($isunknown(exp_mem[0]))
            $fatal(1, "test vectors not loaded -- run vvp from the repo root");

        // test 1, GOLDEN: all 64 layer-1 accumulators of img0 vs infer_int()
        do_reset();
        pulse_start();
        while (!done && cycles < TIMEOUT) begin
            @(negedge clk);
            cycles++;
            if (valid) begin
                check(n_seen);
                n_seen++;
            end
        end

        if (!done)
            $display("FAIL: no done after %0d cycles", TIMEOUT);
        $display("GOLDEN: %0d/%0d neurons match, %0d valid pulses, %0d cycles start to done",
                 n_seen - golden_fails, N_OUT, n_seen, cycles);

        if (done && n_seen == N_OUT && golden_fails == 0 && order_fails == 0)
            $display("ALL TESTS PASSED");
        else
            $display("*** %0d golden mismatch(es), %0d order FAIL(s), %0d/%0d valid pulses ***",
                     golden_fails, order_fails, n_seen, N_OUT);
        $finish;
    end

endmodule

`default_nettype wire
