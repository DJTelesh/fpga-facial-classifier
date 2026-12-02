`timescale 1ns/1ps
`default_nettype none

// 640 x 480 at 60 Hz VGA output for the DE1-SoC's ADV7123 DAC, showing a W x H
// grayscale frame buffer with each stored pixel drawn as a 2 x 2 block, plus:
//   - the face box: a 2-pixel green frame just outside the square of stored pixels
//     rows BOX_R0 .. BOX_R0+BOX_SIDE-1, columns BOX_C0 .. BOX_C0+BOX_SIDE-1
//   - the network's TN x TN input tile, drawn 2 x 2 per pixel with its top-left corner
//     at screen (THUMB_X, THUMB_Y)
//
// Runs on CLOCK_50 with a pixel step every other cycle (25 MHz pixel clock; the VGA
// standard's 25.175 MHz is within what monitors accept). VGA_CLK is the step register
// itself: the outputs change on its falling edge and the DAC samples them on its
// rising edge, 20 ns later.
//
// Pipeline, per pixel (two CLOCK_50 cycles):
//   step edge   h, v advance; raddr and taddr follow combinationally
//   next edge   the RAMs register mem[raddr] into rdata and tile[taddr] into tdata
//   step edge   rdata / tdata and the syncs for that h, v go to the output registers
//
// Timing (pixels / lines): visible 640 / 480, front porch 16 / 10, sync 96 / 2,
// back porch 48 / 33, total 800 / 525. Both syncs active low.
module vga_out #(
    parameter int W        = 320,
    parameter int H        = 240,
    parameter int BOX_R0   = 24,
    parameter int BOX_C0   = 64,
    parameter int BOX_SIDE = 192,
    parameter int TN       = 48,
    parameter int THUMB_X  = 16,
    parameter int THUMB_Y  = 16
) (
    input  logic        clk,                // 50 MHz
    input  logic        rst_n,
    input  logic        test_pattern,       // 1: 8 colour bars instead of the camera view
    output logic [16:0] raddr,              // to the frame buffer
    input  logic [7:0]  rdata,
    output logic [11:0] taddr,              // to the tile RAM
    input  logic [7:0]  tdata,
    output logic [7:0]  VGA_R,
    output logic [7:0]  VGA_G,
    output logic [7:0]  VGA_B,
    output logic        VGA_CLK,
    output logic        VGA_HS,
    output logic        VGA_VS,
    output logic        VGA_BLANK_N,
    output logic        VGA_SYNC_N
);
    localparam int H_VIS = 640, H_FP = 16, H_SYNC = 96, H_TOT = 800;
    localparam int V_VIS = 480, V_FP = 10, V_SYNC = 2,  V_TOT = 525;

    // Face box and thumbnail in screen pixels
    localparam int BX0 = 2 * BOX_C0, BX1 = 2 * (BOX_C0 + BOX_SIDE);
    localparam int BY0 = 2 * BOX_R0, BY1 = 2 * (BOX_R0 + BOX_SIDE);
    localparam int TX1 = THUMB_X + 2 * TN, TY1 = THUMB_Y + 2 * TN;

    logic       step;                       // pixel step on this edge (= VGA_CLK)
    logic [9:0] h, v;                       // position of the pixel being fetched
    logic       vis, in_thumb, in_box, on_frame;
    logic [9:0] th, tv;                     // position inside the thumbnail
    logic [2:0] bar;

    assign vis      = (h < 10'(H_VIS)) && (v < 10'(V_VIS));
    assign in_thumb = (h >= 10'(THUMB_X)) && (h < 10'(TX1)) &&
                      (v >= 10'(THUMB_Y)) && (v < 10'(TY1));
    assign in_box   = (h >= 10'(BX0)) && (h < 10'(BX1)) && (v >= 10'(BY0)) && (v < 10'(BY1));
    assign on_frame = (h >= 10'(BX0 - 2)) && (h < 10'(BX1 + 2)) &&
                      (v >= 10'(BY0 - 2)) && (v < 10'(BY1 + 2)) && !in_box;
    assign th       = h - 10'(THUMB_X);
    assign tv       = v - 10'(THUMB_Y);

    assign raddr = vis ? 17'(v[9:1] * W + h[9:1]) : 17'd0;
    assign taddr = in_thumb ? 12'(tv[9:1] * TN + th[9:1]) : 12'd0;
    assign bar   = 3'(h / 10'd80);          // 0-7 across the screen

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            step        <= 0;
            h           <= 0;
            v           <= 0;
            VGA_R       <= 0;
            VGA_G       <= 0;
            VGA_B       <= 0;
            VGA_HS      <= 1;
            VGA_VS      <= 1;
            VGA_BLANK_N <= 0;
        end else begin
            step <= ~step;
            if (step) begin
                if (h == 10'(H_TOT - 1)) begin
                    h <= 0;
                    v <= (v == 10'(V_TOT - 1)) ? 10'd0 : v + 1'b1;
                end else begin
                    h <= h + 1'b1;
                end

                VGA_BLANK_N <= vis;
                VGA_HS <= !((h >= 10'(H_VIS + H_FP)) && (h < 10'(H_VIS + H_FP + H_SYNC)));
                VGA_VS <= !((v >= 10'(V_VIS + V_FP)) && (v < 10'(V_VIS + V_FP + V_SYNC)));
                if (!vis) begin
                    VGA_R <= 0;
                    VGA_G <= 0;
                    VGA_B <= 0;
                end else if (test_pattern) begin
                    // white, yellow, cyan, green, magenta, red, blue, black
                    VGA_R <= {8{~bar[1]}};
                    VGA_G <= {8{~bar[2]}};
                    VGA_B <= {8{~bar[0]}};
                end else if (in_thumb) begin
                    VGA_R <= tdata;
                    VGA_G <= tdata;
                    VGA_B <= tdata;
                end else if (on_frame) begin
                    VGA_R <= 8'd0;
                    VGA_G <= 8'd255;
                    VGA_B <= 8'd0;
                end else begin
                    VGA_R <= rdata;
                    VGA_G <= rdata;
                    VGA_B <= rdata;
                end
            end
        end
    end

    assign VGA_CLK    = step;
    assign VGA_SYNC_N = 1'b0;               // no sync on green
endmodule

`default_nettype wire
