`timescale 1ns/1ps
`default_nettype none

// The whole network, int8: layer 1 -> requant -> h RAM -> layer 2 -> argmax.
// The image lives OUTSIDE (a ROM on the board now, memory the ARM writes later):
// layer 1 reads it through x_addr, and x_data must be the word at x_addr ONE
// cycle later, like weight_rom and ram.
// quant_params.svh is found through the include path: -I test_vectors in Icarus,
// a search path to ../../test_vectors in Quartus. The default file paths are
// relative to the repo root; a Quartus top level overrides them with ../../ paths.
// N_CLASSES: 3 (fer3: smiling, neutral, surprised) or 4 (fer4: + angry); the weight
// files must match it. pred stays 2 bits either way.
module network #(
    W1_FILE = "test_vectors/w1.hex",
    B1_FILE = "test_vectors/b1.hex",
    W2_FILE = "test_vectors/w2.hex",
    B2_FILE = "test_vectors/b2.hex",
    parameter int N_CLASSES = 3
    )
    (
    input logic clk,
    input logic rst_n,
    input logic start,
    input logic signed [7:0] x_data, // image word at x_addr, one cycle later

    output logic [11:0] x_addr,      // which of the 2304 image words layer 1 wants
    output logic [1:0]  pred,        // 0 .. N_CLASSES-1; valid while done is high and after
    output logic        done         // high for one cycle when pred is ready
);

    `include "quant_params.svh"      // M1, S1, written by gen_vectors.py

    // ---- wires between the blocks ----
    logic               l1_valid, l1_done;
    logic [5:0]         l1_idx;
    logic signed [31:0] l1_result;   // acc1, one per hidden neuron

    logic               h_valid;     // requant -> h RAM
    logic [5:0]         h_idx;
    logic [7:0]         h;           // h_q, 0..127

    logic [5:0]         h_addr;      // layer2 -> h RAM
    logic signed [7:0]  h_data;      // h RAM -> layer2

    logic               l2_valid, l2_done;
    logic [1:0]         l2_idx;
    logic signed [31:0] l2_result;   // acc2, one per class
    logic signed [31:0] best;        // largest acc2 so far

    // ---- layer 1: 2304 -> 64 ----
    dense_layer #(.N_IN(2304), .N_OUT(64), .W_FILE(W1_FILE), .B_FILE(B1_FILE)) layer1 (
        .clk(clk), .rst_n(rst_n),
        .start(start),                       // network's start goes straight in
        .x_addr(x_addr), .x_data(x_data),
        .valid(l1_valid), .neuroIDX(l1_idx), .result(l1_result),
        .done(l1_done));

    // ---- ReLU + requantize: acc1 -> h_q, one cycle later ----
    requant #(.ACC_WIDTH(32), .M1(M1), .S1(S1), .IDX_WIDTH(6), .DATA_WIDTH(8)) rq (
        .clk(clk), .rst_n(rst_n),
        .in_valid(l1_valid), .in_idx(l1_idx), .acc(l1_result),
        .out_valid(h_valid), .out_idx(h_idx), .h(h));

    // ---- h RAM: requant writes it, layer 2 reads it ----
    ram #(.DATA_WIDTH(8), .DEPTH(64)) h_ram (
        .clk(clk),
        .wen(h_valid), .waddr(h_idx), .wdata(h),
        .raddr(h_addr), .rdata(h_data));

    // ---- layer 2: 64 -> N_CLASSES ----
    // Starts on l1_done. The last h is written into the RAM at the end of that
    // same cycle, and layer 2's first read is at least two cycles later.
    dense_layer #(.N_IN(64), .N_OUT(N_CLASSES), .W_FILE(W2_FILE), .B_FILE(B2_FILE)) layer2 (
        .clk(clk), .rst_n(rst_n),
        .start(l1_done),
        .x_addr(h_addr), .x_data(h_data),
        .valid(l2_valid), .neuroIDX(l2_idx), .result(l2_result),
        .done(l2_done));

    // ---- argmax (contract section 7) ----
    // Signed compare, strictly greater, classes in order 0, 1, 2: ties keep the
    // lowest index. pred is final on the same edge done rises, since done comes one
    // cycle after layer 2's last valid.
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            best <= 0;
            pred <= 0;
        end else if (l2_valid) begin
            if (l2_idx == 0 || l2_result > best) begin
                best <= l2_result;
                pred <= l2_idx;
            end
        end
    end

    assign done = l2_done;

endmodule

`default_nettype wire
