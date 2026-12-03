`timescale 1ns/1ps
`default_nettype none

// Live expression classification of a camera picture, all on the FPGA.
//
// Composite video in (VIDEO IN jack, ADV7180 decoder) -> 320 x 240 grayscale frame
// buffer in M10K -> 640 x 480 VGA (each stored pixel drawn 2 x 2).
// The face box (centre 192 x 192 stored pixels) is reduced to the network's 48 x 48
// input tile as the video arrives (tile_builder: 4 x 4 mean, luma 16-235 stretched to
// 0-255). The tile is shown 2 x 2 per pixel in the top-left corner of the screen, and
// the int8 network classifies each new tile (once per field, 50 or 60 times a second).
//
// Two clock domains: TD_CLK27 (from the decoder, with its data) for video in and tile
// building; CLOCK_50 (board crystal) for the network, VGA and I2C. Crossings: the frame
// buffer and both tile RAMs are dual-clock; the tile-ready tick goes through a
// three-flip-flop synchroniser; each domain has its own reset synchroniser.
//
// The video_probe design runs inside unchanged: it resets and configures the decoder
// and drives the LEDs, and the HEX displays when SW[8] is down:
//   KEY[0]     reset
//   SW[2:0]    HEX3-HEX0 readout (see video_probe.sv)
//   LEDR[0]    decoder configured, LEDR[1] configuration error, LEDR[2] video present,
//   LEDR[9:3]  brightness bar
// Added here:
//   SW[7]      1: hide the face guides (magenta eye crosses and mouth bar in the box:
//                 line the face up with them, see vga_out.sv)
//   SW[8]      1: HEX0 shows the predicted class (blank until the first result),
//                 HEX5-HEX1 blank
//   SW[9]      1: colour bars instead of the camera (checks the VGA path on its own)
//   Face-box frame colour: blue = no result yet, green = 0 smiling, white = 1 neutral,
//   yellow = 2 surprised
module video_vga #(
    // Weight and bias files, relative to the Quartus project directory (hw/quartus):
    // fer3_far, the dense network trained on shifted / contrast-changed faces, including
    // faces down to 0.6x as big (further from the camera). Its M1 / S1 come from
    // test_vectors/fer3_far/quant_params.svh (Quartus search path).
    W1_FILE = "../../test_vectors/fer3_far/w1.hex",
    B1_FILE = "../../test_vectors/fer3_far/b1.hex",
    W2_FILE = "../../test_vectors/fer3_far/w2.hex",
    B2_FILE = "../../test_vectors/fer3_far/b2.hex"
)(
    input  logic       CLOCK_50,
    input  logic [3:0] KEY,
    input  logic [9:0] SW,
    output logic [9:0] LEDR,
    output logic [6:0] HEX0, HEX1, HEX2, HEX3, HEX4, HEX5,
    input  logic       TD_CLK27,
    input  logic [7:0] TD_DATA,
    output logic       TD_RESET_N,
    output logic       FPGA_I2C_SCLK,
    inout  wire        FPGA_I2C_SDAT,
    output logic [7:0] VGA_R,
    output logic [7:0] VGA_G,
    output logic [7:0] VGA_B,
    output logic       VGA_CLK,
    output logic       VGA_HS,
    output logic       VGA_VS,
    output logic       VGA_BLANK_N,
    output logic       VGA_SYNC_N
);
    localparam int W = 320, H = 240;
    localparam int TN = 48;                         // tile size
    localparam int BOX_SIDE = 4 * TN;               // face box, in stored pixels
    localparam int BOX_R0 = (H - BOX_SIDE) / 2;     // 24
    localparam int BOX_C0 = (W - BOX_SIDE) / 2;     // 64

    // 1. Decoder control and diagnostics. Its HEX outputs go through the SW[8] choice
    // in section 5.
    logic [6:0] p_hex0, p_hex1, p_hex2, p_hex3, p_hex4, p_hex5;

    video_probe diag (
        .CLOCK_50(CLOCK_50), .KEY(KEY), .SW(SW), .LEDR(LEDR),
        .HEX0(p_hex0), .HEX1(p_hex1), .HEX2(p_hex2), .HEX3(p_hex3), .HEX4(p_hex4), .HEX5(p_hex5),
        .TD_CLK27(TD_CLK27), .TD_DATA(TD_DATA), .TD_RESET_N(TD_RESET_N),
        .FPGA_I2C_SCLK(FPGA_I2C_SCLK), .FPGA_I2C_SDAT(FPGA_I2C_SDAT));

    // 2. Resets from KEY[0], one per clock domain. Flip-flops power up at 0 (in reset).
    logic [1:0] rst_sync, vrst_sync;

    always_ff @(posedge CLOCK_50)
        rst_sync <= {rst_sync[0], KEY[0]};

    always_ff @(posedge TD_CLK27)
        vrst_sync <= {vrst_sync[0], KEY[0]};

    // 3. Video in -> frame buffer and tile (TD_CLK27)
    logic        trs, trs_f, trs_v, trs_h, y_valid;
    logic [7:0]  y;
    logic [9:0]  x;
    logic        we;
    logic [16:0] waddr, raddr;
    logic [7:0]  wdata, rdata;
    logic [7:0]  wrow;
    logic [8:0]  wcol;
    logic        t_we, tile_tick;
    logic [11:0] t_addr, taddr;
    logic [7:0]  t_data, tdata;

    bt656_rx rx (
        .clk(TD_CLK27), .rst_n(vrst_sync[1]), .data(TD_DATA),
        .trs(trs), .trs_f(trs_f), .trs_v(trs_v), .trs_h(trs_h),
        .y_valid(y_valid), .y(y), .x(x));

    frame_writer #(.W(W), .H(H), .X0(40)) fw (
        .clk(TD_CLK27), .rst_n(vrst_sync[1]),
        .trs(trs), .trs_f(trs_f), .trs_v(trs_v), .trs_h(trs_h),
        .y_valid(y_valid), .y(y), .x(x),
        .we(we), .waddr(waddr), .wdata(wdata), .wrow(wrow), .wcol(wcol));

    frame_ram #(.DEPTH(W * H), .AW(17)) fb (
        .wclk(TD_CLK27), .we(we), .waddr(waddr), .wdata(wdata),
        .rclk(CLOCK_50), .raddr(raddr), .rdata(rdata));

    tile_builder #(.N(TN), .ROW0(BOX_R0), .COL0(BOX_C0)) tiles (
        .clk(TD_CLK27), .rst_n(vrst_sync[1]),
        .we(we), .wrow(wrow), .wcol(wcol), .wdata(wdata),
        .t_we(t_we), .t_addr(t_addr), .t_data(t_data), .tick(tile_tick));

    // Tile RAM read by VGA for the thumbnail
    frame_ram #(.DEPTH(TN * TN), .AW(12)) tile (
        .wclk(TD_CLK27), .we(t_we), .waddr(t_addr), .wdata(t_data),
        .rclk(CLOCK_50), .raddr(taddr), .rdata(tdata));

    // 4. Network (CLOCK_50): classify each finished tile
    logic [11:0]       x_addr;          // network -> tile RAM: which pixel
    logic [7:0]        x_pix;           // tile RAM -> raw pixel, 0..255
    logic signed [7:0] x_data;          // pixel - 128, into the network
    logic [1:0]        pred;
    logic              running, done, start;
    logic              tile_tick_1, tile_tick_2, tile_tick_3;
    logic              cls_valid;       // 0 until the first result
    logic [1:0]        cls;             // last predicted class

    // Second copy of the tile, so the network and the thumbnail each have a read port.
    // Written on TD_CLK27, read on CLOCK_50: the memory is the clock-domain crossing.
    frame_ram #(.DEPTH(TN * TN), .AW(12)) tile_net (
        .wclk(TD_CLK27), .we(t_we), .waddr(t_addr), .wdata(t_data),
        .rclk(CLOCK_50), .raddr(x_addr), .rdata(x_pix));

    assign x_data = {~x_pix[7], x_pix[6:0]};    // flipping bit 7 = pixel - 128, signed

    network #(.W1_FILE(W1_FILE), .B1_FILE(B1_FILE), .W2_FILE(W2_FILE), .B2_FILE(B2_FILE)) net (
        .clk(CLOCK_50), .rst_n(rst_sync[1]), .start(start), .x_data(x_data),
        .x_addr(x_addr), .pred(pred), .done(done));

    // tile_tick toggles (TD_CLK27) when a tile is finished and then holds for a field.
    // tile_tick_1 may go metastable and is never used; tile_tick_2 is the settled copy;
    // tile_tick_3 its previous value. A change = a new tile. The network then reads it in
    // 2.96 ms, well before the next field starts rewriting it (4.4 ms NTSC, 7.7 ms PAL).
    always_ff @(posedge CLOCK_50) begin
        tile_tick_1 <= tile_tick;
        tile_tick_2 <= tile_tick_1;
        tile_tick_3 <= tile_tick_2;
        if (!rst_sync[1]) begin
            running   <= 0;
            start     <= 0;
            cls_valid <= 0;
        end else begin
            start <= 0;                                         // one-cycle pulse
            if ((tile_tick_2 != tile_tick_3) && !running) begin // new tile, network idle
                start   <= 1;
                running <= 1;
            end else if (done) begin                            // pred valid while done
                running   <= 0;
                cls       <= pred;
                cls_valid <= 1;
            end
        end
    end

    // 5. HEX displays: SW[8] up = class on HEX0 (blank until the first result), down =
    // video_probe readout. 7'h7F = all segments off (active low).
    logic [6:0] c_hex0;

    hex7seg hc (.value({2'b00, cls}), .seg(c_hex0));

    assign HEX0 = SW[8] ? (cls_valid ? c_hex0 : 7'h7F) : p_hex0;
    assign HEX1 = SW[8] ? 7'h7F : p_hex1;
    assign HEX2 = SW[8] ? 7'h7F : p_hex2;
    assign HEX3 = SW[8] ? 7'h7F : p_hex3;
    assign HEX4 = SW[8] ? 7'h7F : p_hex4;
    assign HEX5 = SW[8] ? 7'h7F : p_hex5;

    // 6. Frame buffer, tile and class -> VGA (CLOCK_50)
    vga_out #(.W(W), .H(H), .BOX_R0(BOX_R0), .BOX_C0(BOX_C0), .BOX_SIDE(BOX_SIDE),
              .TN(TN), .THUMB_X(16), .THUMB_Y(16)) vga (
        .clk(CLOCK_50), .rst_n(rst_sync[1]), .test_pattern(SW[9]), .guides(!SW[7]),
        .raddr(raddr), .rdata(rdata), .taddr(taddr), .tdata(tdata),
        .cls(cls), .cls_valid(cls_valid),
        .VGA_R(VGA_R), .VGA_G(VGA_G), .VGA_B(VGA_B), .VGA_CLK(VGA_CLK),
        .VGA_HS(VGA_HS), .VGA_VS(VGA_VS), .VGA_BLANK_N(VGA_BLANK_N),
        .VGA_SYNC_N(VGA_SYNC_N));
endmodule

`default_nettype wire
