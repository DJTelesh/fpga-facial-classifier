`timescale 1ns/1ps
`default_nettype none

// 640 x 480 at 60 Hz VGA output for the DE1-SoC's ADV7123 DAC, showing a W x H
// grayscale frame buffer with each stored pixel drawn as a 2 x 2 block, plus:
//   - the face box: a 2-pixel frame just outside the square of stored pixels
//     rows BOX_R0 .. BOX_R0+BOX_SIDE-1, columns BOX_C0 .. BOX_C0+BOX_SIDE-1, coloured
//     by the network's last class: blue = no result yet, green = 0 smiling,
//     white = 1 neutral, yellow = 2 surprised, red = 3 angry (4-class networks only)
//   - the network's TN x TN input tile, drawn 2 x 2 per pixel with its top-left corner
//     at screen (THUMB_X, THUMB_Y)
//   - face guides in magenta inside the box (when `guides` is 1): a cross on each eye
//     and a bar with end ticks across the mouth, where the average FER-2013 training
//     face has them. The network has no translation invariance (it was trained on
//     aligned faces), so it does best when the face lines up with the guides. They are
//     drawn on the VGA output only; the tile the network reads is built from the video
//     and never sees them.
//   - the expression icon (when `icon` is 1): a 96 x 96 black square in the top-right
//     corner, mirroring the thumbnail, with a round face in the class colour and black
//     features: two eyes and a smile (0 smiling), a straight mouth (1 neutral), an
//     open O mouth (2 surprised), or slanted eyebrows and a frown (3 angry). Before the
//     first result the face is blue, with no features.
//
// Runs on CLOCK_50 with a pixel step every other cycle (25 MHz pixel clock; the VGA
// standard's 25.175 MHz is within what monitors accept). VGA_CLK is the step register
// itself: the outputs change on its falling edge and the DAC samples them on its
// rising edge, 20 ns later.
//
// Pipeline, per pixel (two CLOCK_50 cycles):
//   step edge   h, v advance; raddr and taddr follow combinationally
//   next edge   the RAMs register mem[raddr] into rdata and tile[taddr] into tdata;
//               the icon's colour for h, v is registered too
//   step edge   rdata / tdata / icon colour and the syncs for that h, v go to the
//               output registers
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
    parameter int THUMB_Y  = 16,
    // Face guides, in tile pixels (0 .. TN-1): rows and columns of the average training
    // face's eyes (darkest points of the eye row) and mouth (row and corners)
    parameter int EYE_ROW    = 17,
    parameter int EYE_COL_L  = 15,
    parameter int EYE_COL_R  = 32,
    parameter int MOUTH_ROW  = 38,
    parameter int MOUTH_COL0 = 17,
    parameter int MOUTH_COL1 = 30
) (
    input  logic        clk,                // 50 MHz
    input  logic        rst_n,
    input  logic        test_pattern,       // 1: 8 colour bars instead of the camera view
    input  logic        guides,             // 1: draw the face guides in the box
    input  logic        icon,               // 1: draw the expression icon (top right)
    output logic [16:0] raddr,              // to the frame buffer
    input  logic [7:0]  rdata,
    output logic [11:0] taddr,              // to the tile RAM
    input  logic [7:0]  tdata,
    input  logic [1:0]  cls,                // last predicted class (CLOCK_50 domain)
    input  logic        cls_valid,          // 0 until the first prediction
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

    // Guides in screen pixels. A tile pixel is S x S screen pixels; strokes are 2 pixels
    // thick, centred on the middle of their tile pixel.
    localparam int S   = 2 * BOX_SIDE / TN;             // 8
    localparam int EY  = BY0 + EYE_ROW * S + S / 2;     // eye crosses: centre y   188
    localparam int EXL = BX0 + EYE_COL_L * S + S / 2;   //              centres x  252
    localparam int EXR = BX0 + EYE_COL_R * S + S / 2;   //                         388
    localparam int ARM = 8;                             //              arm length
    localparam int MY  = BY0 + MOUTH_ROW * S + S / 2;   // mouth bar:   centre y   356
    localparam int MX0 = BX0 + MOUTH_COL0 * S;          //              x from     264
    localparam int MX1 = BX0 + (MOUTH_COL1 + 1) * S;    //              to (excl.) 376
    localparam int CAP = 6;                             //              end ticks, half height

    logic       step;                       // pixel step on this edge (= VGA_CLK)
    logic [9:0] h, v;                       // position of the pixel being fetched
    logic       vis, in_thumb, in_box, on_frame, on_eye, on_mouth;
    logic [9:0] th, tv;                     // position inside the thumbnail
    logic [2:0] bar;
    logic [23:0] frame_rgb;                 // face-box frame colour, {R, G, B}

    always_comb begin
        if (!cls_valid)
            frame_rgb = 24'h0000FF;         // blue: no result yet
        else
            case (cls)
                2'd0:    frame_rgb = 24'h00FF00;    // smiling: green
                2'd1:    frame_rgb = 24'hFFFFFF;    // neutral: white
                2'd2:    frame_rgb = 24'hFFFF00;    // surprised: yellow
                default: frame_rgb = 24'hFF0000;    // 3, angry (4-class networks): red
            endcase
    end

    assign vis      = (h < 10'(H_VIS)) && (v < 10'(V_VIS));
    assign in_thumb = (h >= 10'(THUMB_X)) && (h < 10'(TX1)) &&
                      (v >= 10'(THUMB_Y)) && (v < 10'(TY1));
    assign in_box   = (h >= 10'(BX0)) && (h < 10'(BX1)) && (v >= 10'(BY0)) && (v < 10'(BY1));
    assign on_frame = (h >= 10'(BX0 - 2)) && (h < 10'(BX1 + 2)) &&
                      (v >= 10'(BY0 - 2)) && (v < 10'(BY1 + 2)) && !in_box;
    assign th       = h - 10'(THUMB_X);
    assign tv       = v - 10'(THUMB_Y);

    // lo <= p < hi, for constant lo and hi
    function automatic logic in_range(input logic [9:0] p, input int lo, input int hi);
        return (p >= 10'(lo)) && (p < 10'(hi));
    endfunction

    // Eye crosses (horizontal and vertical arm of each) and mouth bar with end ticks
    assign on_eye   = (in_range(v, EY - 1, EY + 1) &&
                       (in_range(h, EXL - ARM, EXL + ARM) || in_range(h, EXR - ARM, EXR + ARM))) ||
                      (in_range(v, EY - ARM, EY + ARM) &&
                       (in_range(h, EXL - 1, EXL + 1) || in_range(h, EXR - 1, EXR + 1)));
    assign on_mouth = (in_range(v, MY - 1, MY + 1) && in_range(h, MX0, MX1)) ||
                      (in_range(v, MY - CAP, MY + CAP) &&
                       (in_range(h, MX0, MX0 + 2) || in_range(h, MX1 - 2, MX1)));

    // Expression icon. Shapes are tested in doubled coordinates X = 2x - 95, Y = 2y - 95
    // (x, y = 0..95 inside the square): odd numbers, symmetric about the centre, so each
    // shape is exactly mirror-symmetric. Sizes below are in screen pixels (half of X / Y).
    //   face   disc, radius 44, centred
    //   eyes   discs, radius 6, at (-16, -12) and (16, -12) from the centre
    //   0      smile: ring around (0, 2), radii 22-28, the part 10 or more below its centre
    //   1      straight mouth: 32 wide, 6 high, rows 14-19 below the centre
    //   2      O mouth: elliptic ring around (0, 20), outside 11 x 14, hole 5 x 8 (half-axes)
    //   3      eyebrows: bars 6 high (vertically) from (-26, -30) down to (-6, -21) and
    //          mirrored, a V over the eyes; frown: ring around (0, 42), radii 20-26, the
    //          part 10 or more above its centre
    localparam int ICON_N = 96;
    localparam int ICON_X = H_VIS - THUMB_X - ICON_N;   // 528
    localparam int ICON_Y = THUMB_Y;                    // 16

    logic              in_icon, face, eyes, smile, flat, open_o, brows, frown, mouth;
    logic signed [8:0] ix, iy;                          // X, Y: -95 .. 95 inside the icon
    logic [17:0]       x2, y2, xl2, xr2, ye2, ys2, yo2, yf2; // squares of X, Y and offsets
    int                bl, br;                          // eyebrow lines (20 x vertical distance)
    logic [23:0]       icon_rgb_d, icon_rgb;            // icon colour (_d: before the register)
    logic              icon_on_d, icon_on;

    function automatic logic [17:0] sq(input logic signed [8:0] a);
        logic signed [17:0] w;
        w = a;
        return 18'(w * w);
    endfunction

    assign in_icon = (h >= 10'(ICON_X)) && (h < 10'(ICON_X + ICON_N)) &&
                     (v >= 10'(ICON_Y)) && (v < 10'(ICON_Y + ICON_N));
    assign ix  = 9'(2 * (int'(h) - ICON_X) - 95);
    assign iy  = 9'(2 * (int'(v) - ICON_Y) - 95);
    assign x2  = sq(ix);
    assign y2  = sq(iy);
    assign xl2 = sq(ix + 9'sd32);                       // left eye,  X = -32
    assign xr2 = sq(ix - 9'sd32);                       // right eye, X = 32
    assign ye2 = sq(iy + 9'sd24);                       // eyes,      Y = -24
    assign ys2 = sq(iy - 9'sd4);                        // smile,     Y = 4
    assign yo2 = sq(iy - 9'sd40);                       // O mouth,   Y = 40
    assign yf2 = sq(iy - 9'sd84);                       // frown,     Y = 84

    assign face   = x2 + y2 < 18'd7744;                 // (2 * 44)^2
    assign eyes   = (xl2 + ye2 < 18'd144) || (xr2 + ye2 < 18'd144);    // (2 * 6)^2
    assign smile  = (x2 + ys2 < 18'd3136) && (x2 + ys2 >= 18'd1936) && (iy >= 9'sd24);
    assign flat   = (ix > -9'sd32) && (ix < 9'sd32) && (iy >= 9'sd28) && (iy < 9'sd40);
    // outside: X^2 / 22^2 + Y'^2 / 28^2 < 1; hole: X^2 / 10^2 + Y'^2 / 16^2 < 1
    assign open_o = (int'(x2) * 784 + int'(yo2) * 484 < 379_456) &&
                    !(int'(x2) * 256 + int'(yo2) * 100 < 25_600);
    // Left eyebrow: the line y = -21 + 0.45 (x + 6) for x = -26 .. -6 (pixels), i.e.
    // 20 Y - 9 X + 732 = 0 in X, Y; within 3 pixels above or below it means |that| < 120.
    // The right one is its mirror image (X -> -X).
    assign bl     = 20 * int'(iy) - 9 * int'(ix) + 732;
    assign br     = 20 * int'(iy) + 9 * int'(ix) + 732;
    assign brows  = (bl > -120 && bl < 120 && ix >= -9'sd52 && ix <= -9'sd12) ||
                    (br > -120 && br < 120 && ix >= 9'sd12 && ix <= 9'sd52);
    assign frown  = (x2 + yf2 < 18'd2704) && (x2 + yf2 >= 18'd1600) && (iy <= 9'sd64);

    always_comb begin
        case (cls)
            2'd0:    mouth = smile;
            2'd1:    mouth = flat;
            2'd2:    mouth = open_o;
            default: mouth = brows || frown;            // 3, angry
        endcase
        if (!face)
            icon_rgb_d = 24'h000000;                    // the square around the face
        else if (cls_valid && (eyes || mouth))
            icon_rgb_d = 24'h000000;                    // features
        else
            icon_rgb_d = frame_rgb;                     // the face: class colour, blue before
        icon_on_d = icon && in_icon;
    end

    // h, v hold for two cycles; this register's value at a step edge is for the h, v
    // that are being output then (as rdata and tdata are)
    always_ff @(posedge clk) begin
        icon_on  <= icon_on_d;
        icon_rgb <= icon_rgb_d;
    end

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
                end else if (icon_on) begin
                    {VGA_R, VGA_G, VGA_B} <= icon_rgb;
                end else if (on_frame) begin
                    {VGA_R, VGA_G, VGA_B} <= frame_rgb;
                end else if (guides && (on_eye || on_mouth)) begin
                    {VGA_R, VGA_G, VGA_B} <= 24'hFF00FF;    // magenta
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
