`timescale 1ns/1ps
`default_nettype none

// Builds the network's 48 x 48 input tile from the frame_writer pixel stream, as the
// pixels arrive (no frame-buffer reads). Runs on the pixel clock (TD_CLK27).
//
// The tile covers a 4N x 4N square of stored pixels (the face box) with its top-left
// corner at (ROW0, COL0). Tile pixel (i, j) is the mean of the 4 x 4 stored pixels
// rows ROW0+4i .. +3, columns COL0+4j .. +3, i.e. 8 luma samples x 4 lines of a field.
//
// The mean is then stretched from the decoder's luma range (16 = black, 235 = white)
// to 0-255, the range of the FER-2013 training images:
//   t = clamp((sum16 - 256) * 299 / 4096, 0, 255),   sum16 = sum of the 16 pixels
// (299 / 4096 = 1/16 * 255/219 to 0.1%). 16 -> 0, 235 -> 255.
//
// Each tile pixel is written once per field, at tile address i*N + j, when its last
// stored pixel arrives. `tick` toggles after the last tile pixel (i = j = N-1) of a field.
//
// Stored pixels arrive at most once per 4 clocks, in raster order (frame_writer).
module tile_builder #(
    parameter int N    = 48,                // tile size
    parameter int ROW0 = 24,                // face box, in stored pixels: (240 - 192) / 2
    parameter int COL0 = 64                 //                             (320 - 192) / 2
) (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        we,                 // stored pixel stream from frame_writer
    input  logic [7:0]  wrow,
    input  logic [8:0]  wcol,
    input  logic [7:0]  wdata,
    output logic        t_we,               // to the tile RAM
    output logic [11:0] t_addr,
    output logic [7:0]  t_data,
    output logic        tick                // toggles when a whole tile has been written
);
    localparam int SIDE = 4 * N;            // box side in stored pixels

    logic        in_box;
    logic [8:0]  dc;                        // position inside the box
    logic [7:0]  dr;
    logic [5:0]  j, i;                      // tile column, row
    logic [1:0]  sub, r4;                   // position inside the 4 x 4 block
    logic [9:0]  hsum;                      // sum of the stored pixels so far in this block row
    logic [9:0]  hsum_next;
    logic [11:0] acc [N];                   // per tile column: sum of the finished block rows
    logic [11:0] csum;

    assign in_box = we && (wrow >= 8'(ROW0)) && (wrow < 8'(ROW0 + SIDE)) &&
                          (wcol >= 9'(COL0)) && (wcol < 9'(COL0 + SIDE));
    assign dc  = wcol - 9'(COL0);
    assign dr  = wrow - 8'(ROW0);
    assign j   = 6'(dc >> 2);
    assign sub = dc[1:0];
    assign i   = 6'(dr >> 2);
    assign r4  = dr[1:0];

    assign hsum_next = (sub == 2'd0) ? {2'b0, wdata} : hsum + {2'b0, wdata};
    assign csum      = (r4 == 2'd0) ? {2'b0, hsum_next} : acc[j] + {2'b0, hsum_next};

    function automatic logic [7:0] stretch(input logic [11:0] sum16);
        logic [20:0] p;
        if (sum16 <= 12'd256)
            return 8'd0;
        p = 21'(sum16 - 12'd256) * 21'd299;    // < 3824 * 299 < 2^21
        p = p >> 12;
        return (p > 21'd255) ? 8'd255 : 8'(p);
    endfunction

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            hsum   <= 0;
            t_we   <= 0;
            t_addr <= 0;
            t_data <= 0;
            tick   <= 0;
        end else begin
            t_we <= 0;
            if (in_box) begin
                hsum <= hsum_next;
                if (sub == 2'd3) begin
                    acc[j] <= csum;
                    if (r4 == 2'd3) begin
                        t_we   <= 1;
                        t_addr <= 12'(i * N + j);
                        t_data <= stretch(csum);
                        if (i == 6'(N - 1) && j == 6'(N - 1))
                            tick <= ~tick;
                    end
                end
            end
        end
    end
endmodule

`default_nettype wire
