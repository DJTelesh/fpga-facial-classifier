`timescale 1ns/1ps
`default_nettype none

// CNN-C, int8 (arithmetic_contract.md section 10), with the same ports as network.sv,
// so a top level can use either:
//   copy the image into in RAM
//   -> c1 conv 1 -> 8,   48x48 -> requant -> a1 RAM (8 x 24 x 24)
//   -> c2 conv 8 -> 16,  24x24 -> requant -> a2 RAM (16 x 12 x 12)
//   -> c3 conv 16 -> 32, 12x12 -> requant -> a3 RAM (32 x 6 x 6 = 1152)
//   -> fc1 dense 1152 -> 64    -> requant -> h RAM (64)
//   -> fc2 dense 64 -> N_CLASSES (3 or 4) -> argmax
// Each block starts on the previous block's done, as layer 2 does in network.sv. The
// last value a block writes lands in its RAM one cycle after its last valid, i.e. on
// the cycle its done is high, and the next block's first read is two cycles after that.
//
// The image lives OUTSIDE (the tile RAM in video_vga): x_data must be the word at
// x_addr ONE cycle later, like weight_rom and ram. The whole run takes about 33.5 ms
// at 50 MHz, longer than a video field, but only the first 2,304 cycles read the image:
// they copy it into the CNN's own RAM, so a new field can overwrite the tile meanwhile.
//
// A start while a run is in progress is ignored (network.sv's layer 1 does the same).
// cnn_params.svh (C1_M ... FC1_S, from gen_vectors_cnn.py) is found through the include
// path: -I test_vectors/<model> in Icarus, a search path in Quartus. The default file
// paths are relative to the repo root; a Quartus top level overrides them with ../../ paths.
module cnn #(
    C1_W_FILE  = "test_vectors/fer3_cnnc_far10/c1_w.hex",
    C1_B_FILE  = "test_vectors/fer3_cnnc_far10/c1_b.hex",
    C2_W_FILE  = "test_vectors/fer3_cnnc_far10/c2_w.hex",
    C2_B_FILE  = "test_vectors/fer3_cnnc_far10/c2_b.hex",
    C3_W_FILE  = "test_vectors/fer3_cnnc_far10/c3_w.hex",
    C3_B_FILE  = "test_vectors/fer3_cnnc_far10/c3_b.hex",
    FC1_W_FILE = "test_vectors/fer3_cnnc_far10/fc1_w.hex",
    FC1_B_FILE = "test_vectors/fer3_cnnc_far10/fc1_b.hex",
    FC2_W_FILE = "test_vectors/fer3_cnnc_far10/fc2_w.hex",
    FC2_B_FILE = "test_vectors/fer3_cnnc_far10/fc2_b.hex",
    // 3 (fer3: smiling, neutral, surprised) or 4 (fer4: + angry); the weight files must
    // match it. pred stays 2 bits either way.
    parameter int N_CLASSES = 3
    )
    (
    input logic clk,
    input logic rst_n,
    input logic start,
    input logic signed [7:0] x_data, // image word at x_addr, one cycle later

    output logic [11:0] x_addr,      // which of the 2304 image words the copy wants
    output logic [1:0]  pred,        // 0 .. N_CLASSES-1; valid while done is high and after
    output logic        done         // high for one cycle when pred is ready
);

    `include "cnn_params.svh"        // C1_M, C1_S, ..., FC1_M, FC1_S

    // ---- 0. copy the image into in RAM ----
    // c_addr is read on one cycle; its word arrives on x_data the next, and is written
    // then at c_waddr (= c_addr one cycle late).
    logic        busy;               // a run is in progress (start ... done)
    logic        copying;            // reading the image
    logic [11:0] c_addr, c_waddr;
    logic        c_we;               // x_data holds the word at c_waddr
    logic        c1_start;           // the whole image is in in RAM

    assign x_addr = c_addr;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            busy     <= 0;
            copying  <= 0;
            c_addr   <= 0;
            c_waddr  <= 0;
            c_we     <= 0;
            c1_start <= 0;
        end else begin
            c_we     <= copying;
            c_waddr  <= c_addr;
            c1_start <= c_we && (c_waddr == 12'd2303);      // last word written this cycle
            if (start && !busy) begin
                busy    <= 1;
                copying <= 1;
                c_addr  <= 0;
            end else if (copying) begin
                if (c_addr == 12'd2303)
                    copying <= 0;
                else
                    c_addr <= c_addr + 1'b1;
            end
            if (done)
                busy <= 0;
        end
    end

    // ---- wires between the blocks ----
    // conv layer k: reads its input RAM (x), sends pooled sums (valid, idx, result)
    // to its requant, which writes the next RAM (we, waddr, wdata).
    logic [11:0]        c1_xaddr;
    logic signed [7:0]  c1_x;
    logic               c1_valid, c1_done;
    logic [12:0]        c1_idx;
    logic signed [31:0] c1_result;
    logic               a1_we;
    logic [12:0]        a1_waddr;
    logic [7:0]         a1_wdata;

    logic [12:0]        c2_xaddr;
    logic signed [7:0]  c2_x;
    logic               c2_valid, c2_done;
    logic [11:0]        c2_idx;
    logic signed [31:0] c2_result;
    logic               a2_we;
    logic [11:0]        a2_waddr;
    logic [7:0]         a2_wdata;

    logic [11:0]        c3_xaddr;
    logic signed [7:0]  c3_x;
    logic               c3_valid, c3_done;
    logic [10:0]        c3_idx;
    logic signed [31:0] c3_result;
    logic               a3_we;
    logic [10:0]        a3_waddr;
    logic [7:0]         a3_wdata;

    logic [10:0]        fc1_xaddr;
    logic signed [7:0]  fc1_x;
    logic               fc1_valid, fc1_done;
    logic [5:0]         fc1_idx;
    logic signed [31:0] fc1_result;  // one sum per hidden neuron
    logic               h_we;
    logic [5:0]         h_waddr;
    logic [7:0]         h_wdata;     // h, 0..127

    logic [5:0]         fc2_xaddr;
    logic signed [7:0]  fc2_x;
    logic               fc2_valid, fc2_done;
    logic [1:0]         fc2_idx;
    logic signed [31:0] fc2_result;  // one sum per class
    logic signed [31:0] best;        // largest class sum so far

    // ---- in RAM: the image (pixel - 128) ----
    ram #(.DATA_WIDTH(8), .DEPTH(2304)) in_ram (
        .clk(clk),
        .wen(c_we), .waddr(c_waddr), .wdata(x_data),
        .raddr(c1_xaddr), .rdata(c1_x));

    // ---- c1: 1 x 48 x 48 -> 8 x 24 x 24 ----
    conv_layer #(.C_IN(1), .C_OUT(8), .H(48), .W_FILE(C1_W_FILE), .B_FILE(C1_B_FILE)) c1 (
        .clk(clk), .rst_n(rst_n),
        .start(c1_start),
        .x_addr(c1_xaddr), .x_data(c1_x),
        .valid(c1_valid), .out_idx(c1_idx), .result(c1_result),
        .done(c1_done));

    requant #(.ACC_WIDTH(32), .M1(C1_M), .S1(C1_S), .IDX_WIDTH(13), .DATA_WIDTH(8)) rq1 (
        .clk(clk), .rst_n(rst_n),
        .in_valid(c1_valid), .in_idx(c1_idx), .acc(c1_result),
        .out_valid(a1_we), .out_idx(a1_waddr), .h(a1_wdata));

    ram #(.DATA_WIDTH(8), .DEPTH(4608)) a1_ram (
        .clk(clk),
        .wen(a1_we), .waddr(a1_waddr), .wdata(a1_wdata),
        .raddr(c2_xaddr), .rdata(c2_x));

    // ---- c2: 8 x 24 x 24 -> 16 x 12 x 12 ----
    conv_layer #(.C_IN(8), .C_OUT(16), .H(24), .W_FILE(C2_W_FILE), .B_FILE(C2_B_FILE)) c2 (
        .clk(clk), .rst_n(rst_n),
        .start(c1_done),
        .x_addr(c2_xaddr), .x_data(c2_x),
        .valid(c2_valid), .out_idx(c2_idx), .result(c2_result),
        .done(c2_done));

    requant #(.ACC_WIDTH(32), .M1(C2_M), .S1(C2_S), .IDX_WIDTH(12), .DATA_WIDTH(8)) rq2 (
        .clk(clk), .rst_n(rst_n),
        .in_valid(c2_valid), .in_idx(c2_idx), .acc(c2_result),
        .out_valid(a2_we), .out_idx(a2_waddr), .h(a2_wdata));

    ram #(.DATA_WIDTH(8), .DEPTH(2304)) a2_ram (
        .clk(clk),
        .wen(a2_we), .waddr(a2_waddr), .wdata(a2_wdata),
        .raddr(c3_xaddr), .rdata(c3_x));

    // ---- c3: 16 x 12 x 12 -> 32 x 6 x 6 ----
    conv_layer #(.C_IN(16), .C_OUT(32), .H(12), .W_FILE(C3_W_FILE), .B_FILE(C3_B_FILE)) c3 (
        .clk(clk), .rst_n(rst_n),
        .start(c2_done),
        .x_addr(c3_xaddr), .x_data(c3_x),
        .valid(c3_valid), .out_idx(c3_idx), .result(c3_result),
        .done(c3_done));

    requant #(.ACC_WIDTH(32), .M1(C3_M), .S1(C3_S), .IDX_WIDTH(11), .DATA_WIDTH(8)) rq3 (
        .clk(clk), .rst_n(rst_n),
        .in_valid(c3_valid), .in_idx(c3_idx), .acc(c3_result),
        .out_valid(a3_we), .out_idx(a3_waddr), .h(a3_wdata));

    // c3's output order (c*36 + y*6 + x) is the order fc1 reads its 1152 inputs in
    ram #(.DATA_WIDTH(8), .DEPTH(1152)) a3_ram (
        .clk(clk),
        .wen(a3_we), .waddr(a3_waddr), .wdata(a3_wdata),
        .raddr(fc1_xaddr), .rdata(fc1_x));

    // ---- fc1: 1152 -> 64 ----
    dense_layer #(.N_IN(1152), .N_OUT(64), .W_FILE(FC1_W_FILE), .B_FILE(FC1_B_FILE)) fc1 (
        .clk(clk), .rst_n(rst_n),
        .start(c3_done),
        .x_addr(fc1_xaddr), .x_data(fc1_x),
        .valid(fc1_valid), .neuroIDX(fc1_idx), .result(fc1_result),
        .done(fc1_done));

    requant #(.ACC_WIDTH(32), .M1(FC1_M), .S1(FC1_S), .IDX_WIDTH(6), .DATA_WIDTH(8)) rq4 (
        .clk(clk), .rst_n(rst_n),
        .in_valid(fc1_valid), .in_idx(fc1_idx), .acc(fc1_result),
        .out_valid(h_we), .out_idx(h_waddr), .h(h_wdata));

    ram #(.DATA_WIDTH(8), .DEPTH(64)) h_ram (
        .clk(clk),
        .wen(h_we), .waddr(h_waddr), .wdata(h_wdata),
        .raddr(fc2_xaddr), .rdata(fc2_x));

    // ---- fc2: 64 -> N_CLASSES ----
    dense_layer #(.N_IN(64), .N_OUT(N_CLASSES), .W_FILE(FC2_W_FILE), .B_FILE(FC2_B_FILE)) fc2 (
        .clk(clk), .rst_n(rst_n),
        .start(fc1_done),
        .x_addr(fc2_xaddr), .x_data(fc2_x),
        .valid(fc2_valid), .neuroIDX(fc2_idx), .result(fc2_result),
        .done(fc2_done));

    // ---- argmax (contract section 7), as in network.sv ----
    // Signed compare, strictly greater, classes in order 0, 1, 2: ties keep the
    // lowest index. pred is final on the same edge done rises.
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            best <= 0;
            pred <= 0;
        end else if (fc2_valid) begin
            if (fc2_idx == 0 || fc2_result > best) begin
                best <= fc2_result;
                pred <= fc2_idx;
            end
        end
    end

    assign done = fc2_done;

endmodule

`default_nettype wire
