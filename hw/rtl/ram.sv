`timescale 1ns/1ps
`default_nettype none

module ram #(
    parameter int DATA_WIDTH = 8,
    parameter int DEPTH      = 64
)
(
    input logic                           clk,
    input logic [$clog2(DEPTH)-1:0]       waddr,
    input logic                           wen,
    input logic [DATA_WIDTH-1:0]          wdata,
    input logic [$clog2(DEPTH)-1:0]       raddr,

    output logic [DATA_WIDTH-1:0]         rdata
);
    // ramstyle: without it Quartus may silently build the RAM from flip-flops (it did
    // for the CNN's 1152-word a3 RAM in video_vga: 8,071 registers instead of 2 M10K).
    (* ramstyle = "M10K" *) logic [DATA_WIDTH-1:0] mem [0:DEPTH-1];

    //write
    always_ff @(posedge clk) begin
        if (wen) begin
            mem[waddr] <= wdata;
        end
    end
    
    //read
    always_ff @(posedge clk) begin
        rdata <= mem[raddr];
    end
endmodule

`default_nettype wire