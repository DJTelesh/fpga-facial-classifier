`timescale 1ns/1ps
`default_nettype none

// Board-level self-test for dense_layer on the DE1-SoC (int8, img0).
// Press KEY[1] to run layer 1 once. Every output neuron is checked against
// the golden value from infer_int(), and the clock cycles from start to done
// are counted. This is tb_dense_layer, rebuilt out of real hardware.
//
//   KEY[0]     reset
//   KEY[1]     start one run
//   LEDR[0]    running
//   LEDR[1]    PASS: 64 results, all matched
//   LEDR[2]    FAIL: the run finished but something was wrong
//   LEDR[9:3]  how many neurons did NOT match (0 on a pass)
//   HEX5-HEX0  cycles from start to done, in hex (simulation: 0240C0 = 147,648)
//
// Port names are the ones in Terasic's DE1-SoC pin assignments, so those can be
// imported as-is. The default file paths are relative to hw/quartus/, where
// Quartus runs; the testbench overrides them with repo-root paths.
module layer_selftest #(
    W_FILE = "../../test_vectors/w1.hex",
    X_FILE = "../../test_vectors/img0_x.hex",
    B_FILE = "../../test_vectors/b1.hex",
    E_FILE = "../../test_vectors/img0_acc1.hex"   // expected results
) (
    input  logic       CLOCK_50,
    input  logic [3:0] KEY,       // pushbuttons, 0 while pressed
    output logic [9:0] LEDR,
    output logic [6:0] HEX0, HEX1, HEX2, HEX3, HEX4, HEX5
);
    logic clk;
    assign clk = CLOCK_50;

    // 1. Buttons -> clean signals
    // A button can change at any moment, so it goes through two flip-flops before
    // the rest of the design sees it. start_pulse is high for exactly ONE cycle per
    // press, no matter how long the button is held.
    // At power-up the flip-flops start at 0, so rst_n starts low: a free reset.
    logic [1:0] rst_sync, start_sync;
    logic       start_prev;
    logic       rst_n, start_pulse;

    always_ff @(posedge clk) begin
        rst_sync   <= {rst_sync[0], KEY[0]};      // KEY[0] is 0 while pressed, like rst_n
        start_sync <= {start_sync[0], ~KEY[1]};   // 1 while KEY[1] is pressed
        start_prev <= start_sync[1];
    end
    assign rst_n       = rst_sync[1];
    assign start_pulse = start_sync[1] & ~start_prev;   // pressed now, not last cycle

    // 2. The layer under test
    logic              go;          // start, ignored while a run is in progress
    logic              valid, done;
    logic [5:0]        neuroIDX;
    logic signed [31:0] result;
    logic [11:0]       x_addr;      // 2304 inputs need 12 address bits
    logic signed [7:0] x_data;

    dense_layer #(.W_FILE(W_FILE), .B_FILE(B_FILE)) layer (
        .clk(clk), .rst_n(rst_n), .start(go), .x_data(x_data),
        .x_addr(x_addr), .valid(valid), .neuroIDX(neuroIDX), .result(result), .done(done));

    // The input image. dense_layer reads it one word per cycle through x_addr,
    // and the ROM answers one cycle later, which is what dense_layer expects.
    weight_rom #(.DATA_WIDTH(8), .DEPTH(2304), .INIT_FILE(X_FILE)) x_rom (
        .clk(clk), .addr(x_addr), .data(x_data));

    // 3. Golden results, one 32-bit word per neuron.
    // Addressed by neuroIDX, which stays the same for the whole neuron, so the
    // ROM's one-cycle delay doesn't matter: expected is ready long before valid.
    logic signed [31:0] expected;

    weight_rom #(.DATA_WIDTH(32), .DEPTH(64), .INIT_FILE(E_FILE)) e_rom (
        .clk(clk), .addr(neuroIDX), .data(expected));

    // 4. Checker: what tb_dense_layer does, for one run
    logic        running;      // between start and done
    logic        finished;     // a run has completed
    logic [23:0] cycles;       // 24 bits = 6 hex digits, one per HEX display
    logic [6:0]  checked;      // valid pulses seen, should end at 64
    logic [6:0]  mismatches;   // valid pulses where result != expected
    logic        pass;

    assign go = start_pulse & ~running;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            running    <= 0;
            finished   <= 0;
            cycles     <= 0;
            checked    <= 0;
            mismatches <= 0;
        end else if (go) begin             // new run: clear the old results
            running    <= 1;
            finished   <= 0;
            cycles     <= 0;
            checked    <= 0;
            mismatches <= 0;
        end else if (running) begin
            if (valid) begin
                checked <= checked + 1;
                if (result != expected) begin
                    mismatches <= mismatches + 1;
                end
            end
            if (done) begin
                running  <= 0;
                finished <= 1;
            end else begin
                cycles <= cycles + 1;      // counted the same way as tb_dense_layer
            end
        end
    end

    assign pass = finished && (checked == 64) && (mismatches == 0);

    // 5. Show the results
    assign LEDR[0]   = running;
    assign LEDR[1]   = pass;
    assign LEDR[2]   = finished && !pass;
    assign LEDR[9:3] = mismatches;

    hex7seg h0 (.value(cycles[3:0]),   .seg(HEX0));
    hex7seg h1 (.value(cycles[7:4]),   .seg(HEX1));
    hex7seg h2 (.value(cycles[11:8]),  .seg(HEX2));
    hex7seg h3 (.value(cycles[15:12]), .seg(HEX3));
    hex7seg h4 (.value(cycles[19:16]), .seg(HEX4));
    hex7seg h5 (.value(cycles[23:20]), .seg(HEX5));

endmodule

`default_nettype wire
