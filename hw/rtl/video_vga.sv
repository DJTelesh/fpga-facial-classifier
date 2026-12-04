`timescale 1ns/1ps
`default_nettype none

// Live expression classification of a camera picture, all on the FPGA.
//
// Composite video in (VIDEO IN jack, ADV7180 decoder) -> 320 x 240 grayscale frame
// buffer in M10K -> 640 x 480 VGA (each stored pixel drawn 2 x 2).
// The face box (centre 192 x 192 stored pixels) is reduced to the network's 48 x 48
// input tile as the video arrives (tile_builder: 4 x 4 mean, luma 16-235 stretched to
// 0-255). The tile is shown 2 x 2 per pixel in the top-left corner of the screen.
// Two int8 networks classify the tiles side by side, and SW[6] picks which one is shown.
// Both have N_CLASSES classes: 4 (fer4: smiling, neutral, surprised, angry), or 3 with
// fer3 weights (see the parameters):
//   - network.sv, the dense network (MLP): every new tile, once per field (50 or 60 a
//     second); one run takes 2.96 ms
//   - cnn.sv, CNN-C: one run takes 33.5 ms, longer than a field, so it takes the first new
//     tile after it finishes: every 2nd field with PAL (25 a second), every 3rd with NTSC
//     (20 a second; 2 NTSC fields are 33.4 ms, just too short)
//
// Two clock domains: TD_CLK27 (from the decoder, with its data) for video in and tile
// building; CLOCK_50 (board crystal) for the networks, VGA and I2C. Crossings: the frame
// buffer and the three tile RAMs are dual-clock; the tile-ready tick goes through a
// three-flip-flop synchroniser; each domain has its own reset synchroniser.
//
// The video_probe design runs inside unchanged: it resets and configures the decoder
// and drives the LEDs, and the HEX displays when SW[8] is down:
//   KEY[0]     reset
//   SW[2:0]    HEX3-HEX0 readout (see video_probe.sv)
//   LEDR[0]    decoder configured, LEDR[1] configuration error, LEDR[2] video present,
//   LEDR[9:3]  brightness bar
// Added here:
//   SW[5]      1: hide the expression icon (top-right corner: a face drawn in the class
//                 colour, smiling / neutral / surprised / angry, see vga_out.sv)
//   SW[6]      0: show the dense network's class, 1: show the CNN's class (face box
//                 colour, expression icon and HEX0). Both networks run all the time.
//   SW[7]      1: hide the face guides (magenta eye crosses and mouth bar in the box:
//                 line the face up with them, see vga_out.sv)
//   SW[8]      1: HEX0 shows the class of the network SW[6] picks (blank until its first
//                 result), HEX5 shows C when that is the CNN, HEX4-HEX1 blank
//   SW[9]      1: colour bars instead of the camera (checks the VGA path on its own)
//   Face-box frame colour: blue = no result yet, green = 0 smiling, white = 1 neutral,
//   yellow = 2 surprised, red = 3 angry
module video_vga #(
    // Weight and bias files, relative to the Quartus project directory (hw/quartus).
    // Dense network: fer4_far, trained on shifted / contrast-changed faces, including
    // faces down to 0.6x as big (further from the camera). Its M1 / S1 come from
    // test_vectors/fer4_far/quant_params.svh (Quartus search path).
    W1_FILE = "../../test_vectors/fer4_far/w1.hex",
    B1_FILE = "../../test_vectors/fer4_far/b1.hex",
    W2_FILE = "../../test_vectors/fer4_far/w2.hex",
    B2_FILE = "../../test_vectors/fer4_far/b2.hex",
    // CNN: fer4_cnnc_far10, trained on faces down to 0.6x as big and shifted up to
    // 10 pixels. Its M / S come from test_vectors/fer4_cnnc_far10/cnn_params.svh
    // (Quartus search path).
    C1_W_FILE  = "../../test_vectors/fer4_cnnc_far10/c1_w.hex",
    C1_B_FILE  = "../../test_vectors/fer4_cnnc_far10/c1_b.hex",
    C2_W_FILE  = "../../test_vectors/fer4_cnnc_far10/c2_w.hex",
    C2_B_FILE  = "../../test_vectors/fer4_cnnc_far10/c2_b.hex",
    C3_W_FILE  = "../../test_vectors/fer4_cnnc_far10/c3_w.hex",
    C3_B_FILE  = "../../test_vectors/fer4_cnnc_far10/c3_b.hex",
    FC1_W_FILE = "../../test_vectors/fer4_cnnc_far10/fc1_w.hex",
    FC1_B_FILE = "../../test_vectors/fer4_cnnc_far10/fc1_b.hex",
    FC2_W_FILE = "../../test_vectors/fer4_cnnc_far10/fc2_w.hex",
    FC2_B_FILE = "../../test_vectors/fer4_cnnc_far10/fc2_b.hex",
    // Classes of both networks: 4 = fer4 (+ angry). For the 3-class models set 3, use the
    // fer3_far / fer3_cnnc_far10 files, and point the two Quartus search paths there.
    // (Last in the list: parameters after a typed one would take its type, int.)
    parameter int N_CLASSES = 4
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

    // 4. Dense network (CLOCK_50): classify each finished tile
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

    network #(.W1_FILE(W1_FILE), .B1_FILE(B1_FILE), .W2_FILE(W2_FILE), .B2_FILE(B2_FILE),
              .N_CLASSES(N_CLASSES)) net (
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

    // 4b. CNN (CLOCK_50), on the same tiles, with its own copy of the tile. It starts on
    // a new tile when it is idle (the same tick as the dense network). Only the first
    // 2,304 cycles of a run (46 us) read the tile: cnn copies it into its own RAM, so the
    // next field may rewrite the tile while the rest of the run (33.5 ms) goes on.
    logic [11:0]       cnn_x_addr;      // CNN -> its tile RAM: which pixel
    logic [7:0]        cnn_x_pix;       // tile RAM -> raw pixel, 0..255
    logic signed [7:0] cnn_x_data;      // pixel - 128, into the CNN
    logic [1:0]        cnn_pred;
    logic              cnn_running, cnn_done, cnn_start;
    logic              cnn_cls_valid;   // 0 until the CNN's first result
    logic [1:0]        cnn_cls;         // the CNN's last predicted class

    frame_ram #(.DEPTH(TN * TN), .AW(12)) tile_cnn (
        .wclk(TD_CLK27), .we(t_we), .waddr(t_addr), .wdata(t_data),
        .rclk(CLOCK_50), .raddr(cnn_x_addr), .rdata(cnn_x_pix));

    assign cnn_x_data = {~cnn_x_pix[7], cnn_x_pix[6:0]};

    cnn #(.C1_W_FILE(C1_W_FILE),   .C1_B_FILE(C1_B_FILE),
          .C2_W_FILE(C2_W_FILE),   .C2_B_FILE(C2_B_FILE),
          .C3_W_FILE(C3_W_FILE),   .C3_B_FILE(C3_B_FILE),
          .FC1_W_FILE(FC1_W_FILE), .FC1_B_FILE(FC1_B_FILE),
          .FC2_W_FILE(FC2_W_FILE), .FC2_B_FILE(FC2_B_FILE),
          .N_CLASSES(N_CLASSES)) cnn_net (
        .clk(CLOCK_50), .rst_n(rst_sync[1]), .start(cnn_start), .x_data(cnn_x_data),
        .x_addr(cnn_x_addr), .pred(cnn_pred), .done(cnn_done));

    always_ff @(posedge CLOCK_50) begin
        if (!rst_sync[1]) begin
            cnn_running   <= 0;
            cnn_start     <= 0;
            cnn_cls_valid <= 0;
        end else begin
            cnn_start <= 0;                                         // one-cycle pulse
            if ((tile_tick_2 != tile_tick_3) && !cnn_running) begin // new tile, CNN idle
                cnn_start   <= 1;
                cnn_running <= 1;
            end else if (cnn_done) begin                            // cnn_pred valid while done
                cnn_running   <= 0;
                cnn_cls       <= cnn_pred;
                cnn_cls_valid <= 1;
            end
        end
    end

    // The class that is shown: SW[6] 0 = dense network, 1 = CNN
    logic [1:0] show_cls;
    logic       show_valid;

    assign show_cls   = SW[6] ? cnn_cls       : cls;
    assign show_valid = SW[6] ? cnn_cls_valid : cls_valid;

    // 5. HEX displays: SW[8] up = the shown class on HEX0 (blank until its network's first
    // result) and C on HEX5 when it is the CNN's; SW[8] down = video_probe readout.
    // 7'h7F = all segments off (active low).
    logic [6:0] c_hex0, c_hex5;

    hex7seg hc  (.value({2'b00, show_cls}), .seg(c_hex0));
    hex7seg hc5 (.value(4'hC), .seg(c_hex5));

    assign HEX0 = SW[8] ? (show_valid ? c_hex0 : 7'h7F) : p_hex0;
    assign HEX1 = SW[8] ? 7'h7F : p_hex1;
    assign HEX2 = SW[8] ? 7'h7F : p_hex2;
    assign HEX3 = SW[8] ? 7'h7F : p_hex3;
    assign HEX4 = SW[8] ? 7'h7F : p_hex4;
    assign HEX5 = SW[8] ? (SW[6] ? c_hex5 : 7'h7F) : p_hex5;

    // 6. Frame buffer, tile and class -> VGA (CLOCK_50)
    vga_out #(.W(W), .H(H), .BOX_R0(BOX_R0), .BOX_C0(BOX_C0), .BOX_SIDE(BOX_SIDE),
              .TN(TN), .THUMB_X(16), .THUMB_Y(16)) vga (
        .clk(CLOCK_50), .rst_n(rst_sync[1]), .test_pattern(SW[9]), .guides(!SW[7]), .icon(!SW[5]),
        .raddr(raddr), .rdata(rdata), .taddr(taddr), .tdata(tdata),
        .cls(show_cls), .cls_valid(show_valid),
        .VGA_R(VGA_R), .VGA_G(VGA_G), .VGA_B(VGA_B), .VGA_CLK(VGA_CLK),
        .VGA_HS(VGA_HS), .VGA_VS(VGA_VS), .VGA_BLANK_N(VGA_BLANK_N),
        .VGA_SYNC_N(VGA_SYNC_N));
endmodule

`default_nettype wire
