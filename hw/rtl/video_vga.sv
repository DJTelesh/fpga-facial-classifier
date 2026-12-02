`timescale 1ns/1ps
`default_nettype none

// Live camera view on VGA: composite video in (VIDEO IN jack, ADV7180) -> 320 x 240
// grayscale frame buffer in M10K -> 640 x 480 VGA (each stored pixel drawn 2 x 2).
//
// The video_probe design runs inside unchanged: it resets and configures the decoder
// and drives the LEDs and HEX displays, so all its checks still work here:
//   KEY[0]     reset
//   SW[2:0]    HEX3-HEX0 readout (see video_probe.sv)
//   LEDR[0]    decoder configured, LEDR[1] configuration error, LEDR[2] video present,
//   LEDR[9:3]  brightness bar
// Added here:
//   SW[9]      1: colour bars instead of the camera (checks the VGA path on its own)
module video_vga (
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

    // 1. Decoder control and diagnostics
    video_probe diag (
        .CLOCK_50(CLOCK_50), .KEY(KEY), .SW(SW), .LEDR(LEDR),
        .HEX0(HEX0), .HEX1(HEX1), .HEX2(HEX2), .HEX3(HEX3), .HEX4(HEX4), .HEX5(HEX5),
        .TD_CLK27(TD_CLK27), .TD_DATA(TD_DATA), .TD_RESET_N(TD_RESET_N),
        .FPGA_I2C_SCLK(FPGA_I2C_SCLK), .FPGA_I2C_SDAT(FPGA_I2C_SDAT));

    // 2. Resets from KEY[0], one per clock domain. Flip-flops power up at 0 (in reset).
    logic [1:0] rst_sync, vrst_sync;

    always_ff @(posedge CLOCK_50)
        rst_sync <= {rst_sync[0], KEY[0]};

    always_ff @(posedge TD_CLK27)
        vrst_sync <= {vrst_sync[0], KEY[0]};

    // 3. Video in -> frame buffer (TD_CLK27)
    logic        trs, trs_f, trs_v, trs_h, y_valid;
    logic [7:0]  y;
    logic [9:0]  x;
    logic        we;
    logic [16:0] waddr, raddr;
    logic [7:0]  wdata, rdata;

    bt656_rx rx (
        .clk(TD_CLK27), .rst_n(vrst_sync[1]), .data(TD_DATA),
        .trs(trs), .trs_f(trs_f), .trs_v(trs_v), .trs_h(trs_h),
        .y_valid(y_valid), .y(y), .x(x));

    frame_writer #(.W(W), .H(H), .X0(40)) fw (
        .clk(TD_CLK27), .rst_n(vrst_sync[1]),
        .trs(trs), .trs_f(trs_f), .trs_v(trs_v), .trs_h(trs_h),
        .y_valid(y_valid), .y(y), .x(x),
        .we(we), .waddr(waddr), .wdata(wdata));

    frame_ram #(.DEPTH(W * H), .AW(17)) fb (
        .wclk(TD_CLK27), .we(we), .waddr(waddr), .wdata(wdata),
        .rclk(CLOCK_50), .raddr(raddr), .rdata(rdata));

    // 4. Frame buffer -> VGA (CLOCK_50)
    vga_out #(.W(W), .H(H)) vga (
        .clk(CLOCK_50), .rst_n(rst_sync[1]), .test_pattern(SW[9]),
        .raddr(raddr), .rdata(rdata),
        .VGA_R(VGA_R), .VGA_G(VGA_G), .VGA_B(VGA_B), .VGA_CLK(VGA_CLK),
        .VGA_HS(VGA_HS), .VGA_VS(VGA_VS), .VGA_BLANK_N(VGA_BLANK_N),
        .VGA_SYNC_N(VGA_SYNC_N));
endmodule

`default_nettype wire
