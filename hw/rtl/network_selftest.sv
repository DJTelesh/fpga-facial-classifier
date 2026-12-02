`timescale 1ns/1ps
`default_nettype none

// Board-level self-test for the whole network on the DE1-SoC (int8).
// Set SW[1:0] to pick one of the four validation images, then press KEY[1] to
// classify it. The predicted class is checked against the golden class from
// infer_int(), and the clock cycles from start to done are counted. This is
// tb_network, rebuilt out of real hardware.
//
//   SW[1:0]    which image, 0-3, read when KEY[1] is pressed
//   KEY[0]     reset
//   KEY[1]     start one run
//   LEDR[0]    running
//   LEDR[1]    PASS: the predicted class matched the golden class
//   LEDR[2]    FAIL: the run finished but the class was wrong
//   HEX0       predicted class, 0-2
//   HEX5-HEX1  cycles from start to done, in hex (simulation: 2418A = 147,850)
//
// Port names are the ones in Terasic's DE1-SoC pin assignments, so those can be
// imported as-is. The default file paths are relative to hw/quartus/, where
// Quartus runs; the testbench overrides them with repo-root paths.
module network_selftest #(
    W1_FILE = "../../test_vectors/w1.hex",
    B1_FILE = "../../test_vectors/b1.hex",
    W2_FILE = "../../test_vectors/w2.hex",
    B2_FILE = "../../test_vectors/b2.hex",
    X_FILE  = "../../test_vectors/imgs_x.hex",     // all 4 images, image k at word k*2304
    P_FILE  = "../../test_vectors/imgs_pred.hex"   // expected class of each image
) (
    input  logic       CLOCK_50,
    input  logic [3:0] KEY,       // pushbuttons, 0 while pressed
    input  logic [9:0] SW,        // slide switches, only SW[1:0] are used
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

    // 2. Which image
    // SW[1:0] is copied into sel when a run starts, so moving the switches during
    // a run changes nothing. The switches are set before the button is pressed,
    // so they are steady when go samples them.
    logic       go;          // start, ignored while a run is in progress
    logic [1:0] sel;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            sel <= 0;
        end else if (go) begin
            sel <= SW[1:0];
        end
    end

    // 3. The network under test
    logic [11:0]       x_addr;      // which of the 2304 words of the image
    logic signed [7:0] x_data;
    logic [1:0]        pred;
    logic              done;

    network #(.W1_FILE(W1_FILE), .B1_FILE(B1_FILE), .W2_FILE(W2_FILE), .B2_FILE(B2_FILE)) net (
        .clk(clk), .rst_n(rst_n), .start(go), .x_data(x_data),
        .x_addr(x_addr), .pred(pred), .done(done));

    // The four images, one after another: image sel starts at word sel*2304.
    // sel changes on the same edge the network starts, and the first image word
    // the network uses is read one edge later, so it comes from the new image.
    logic [13:0] rom_addr;      // 9216 words need 14 bits

    assign rom_addr = sel * 2304 + x_addr;

    weight_rom #(.DATA_WIDTH(8), .DEPTH(4*2304), .INIT_FILE(X_FILE)) x_rom (
        .clk(clk), .addr(rom_addr), .data(x_data));

    // 4. Golden class, one 8-bit word per image.
    // Addressed by sel, which stays the same for the whole run, so the ROM's
    // one-cycle delay doesn't matter: expected is ready long before done.
    logic [7:0] expected;

    weight_rom #(.DATA_WIDTH(8), .DEPTH(4), .INIT_FILE(P_FILE)) p_rom (
        .clk(clk), .addr(sel), .data(expected));

    // 5. Checker: what tb_network does at the end of a run
    logic        running;      // between start and done
    logic        finished;     // a run has completed
    logic [19:0] cycles;       // 20 bits = 5 hex digits, HEX5-HEX1
    logic        correct;      // pred matched expected when done came
    logic        pass;

    assign go = start_pulse & ~running;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            running  <= 0;
            finished <= 0;
            cycles   <= 0;
            correct  <= 0;
        end else if (go) begin             // new run: clear the old results
            running  <= 1;
            finished <= 0;
            cycles   <= 0;
            correct  <= 0;
        end else if (running) begin
            if (done) begin                // pred is final while done is high
                running  <= 0;
                finished <= 1;
                correct  <= (pred == expected);
            end else begin
                cycles <= cycles + 1;      // counted the same way as tb_network
            end
        end
    end

    assign pass = finished && correct;

    // 6. Show the results
    assign LEDR[0]   = running;
    assign LEDR[1]   = pass;
    assign LEDR[2]   = finished && !pass;
    assign LEDR[9:3] = 0;

    hex7seg h0 (.value({2'b00, pred}),  .seg(HEX0));
    hex7seg h1 (.value(cycles[3:0]),   .seg(HEX1));
    hex7seg h2 (.value(cycles[7:4]),   .seg(HEX2));
    hex7seg h3 (.value(cycles[11:8]),  .seg(HEX3));
    hex7seg h4 (.value(cycles[15:12]), .seg(HEX4));
    hex7seg h5 (.value(cycles[19:16]), .seg(HEX5));

endmodule

`default_nettype wire
