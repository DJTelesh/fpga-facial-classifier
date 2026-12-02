`timescale 1ns/1ps
`default_nettype none

module requant#(
    ACC_WIDTH = 32,
    M1 = 30446,
    S1 = 28,
    IDX_WIDTH = 6,
    DATA_WIDTH = 8
)
(
    input logic                         clk, rst_n, in_valid,
    input logic        [IDX_WIDTH-1:0]  in_idx,
    input logic        [ACC_WIDTH-1:0]  acc,

    output logic                        out_valid,
    output logic       [IDX_WIDTH-1:0]  out_idx,
    output logic       [DATA_WIDTH-1:0]   h
);

    logic [S1-1:0]           powerVal;
    logic [ACC_WIDTH+15:0] prod;
    logic [DATA_WIDTH-1:0]            h_temp;

    assign powerVal = 1 << S1-1;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            h         <= 0;
            out_valid <= 0;
            out_idx   <= 0;
        end else if (in_valid) begin
            out_valid <= 1;
            out_idx <= in_idx;
            if (acc[ACC_WIDTH-1]) begin
                h <= 0;
            end else if (prod > 127) begin
                h <= 127;
            end else begin
                h <= h_temp;
            end
        end else begin
            out_valid <= 0;
        end
    end

    always_comb begin
        prod   = acc * M1 + powerVal;
        prod   = prod >> S1;
        h_temp = prod[DATA_WIDTH-1:0];
    end

endmodule

//h_q = clamp( (acc1 × M1 + 2^(S1−1)) >> S1 , 0, 127 )