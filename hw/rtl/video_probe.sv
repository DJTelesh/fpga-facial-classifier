`timescale 1ns/1ps
`default_nettype none

// Board-level check that composite video reaches the FPGA (DE1-SoC VIDEO IN jack,
// ADV7180 decoder). No classifier yet: this only proves the camera path.
//
// After reset the ADV7180 is held in reset for 10 ms, released, and configured over
// I2C 10 ms later (av_config). Its BT.656 output is decoded on TD_CLK27 (bt656_rx) and
// measured once per field (video_stats); the results are copied to the 50 MHz domain.
//
//   KEY[0]     reset (also re-runs the decoder reset and configuration)
//   SW[2:0]    what HEX3-HEX0 show, in decimal (HEX5 shows the SW[2:0] number):
//                0  active lines per frame     PAL 576, NTSC ~480
//                1  total lines per frame      PAL 625, NTSC 525
//                2  luma samples per line      720
//                3  fields per second          PAL 50, NTSC 60 (59.94)
//                4  centre brightness, 0-255   drops when the lens is covered
//   LEDR[0]    decoder configured (all I2C writes acknowledged)
//   LEDR[1]    configuration error (a write was not acknowledged)
//   LEDR[2]    video present (a field arrived in the last 100 ms)
//   LEDR[9:3]  brightness bar, one LED per 32 levels
module video_probe #(
    parameter int T_DECODER = 500_000,      // 10 ms at 50 MHz: ADV7180 reset low
    parameter int T_CONFIG  = 1_000_000     // 20 ms: start the I2C configuration
) (
    input  logic       CLOCK_50,
    input  logic [3:0] KEY,                 // 0 while pressed
    input  logic [9:0] SW,
    output logic [9:0] LEDR,
    output logic [6:0] HEX0, HEX1, HEX2, HEX3, HEX4, HEX5,
    input  logic       TD_CLK27,            // ADV7180 pixel clock, 27 MHz
    input  logic [7:0] TD_DATA,             // ADV7180 BT.656 output
    output logic       TD_RESET_N,
    output logic       FPGA_I2C_SCLK,
    inout  wire        FPGA_I2C_SDAT
);
    // 1. Reset, 50 MHz domain. The flip-flops power up at 0, so this starts in reset.
    logic [1:0] rst_sync;
    logic       rst_n;

    always_ff @(posedge CLOCK_50)
        rst_sync <= {rst_sync[0], KEY[0]};
    assign rst_n = rst_sync[1];

    // 2. Decoder power-up: reset low for T_DECODER cycles, then configure at T_CONFIG.
    logic [20:0] pwr_cnt;
    logic        cfg_rst_n;

    always_ff @(posedge CLOCK_50) begin
        if (!rst_n) begin
            pwr_cnt    <= 0;
            TD_RESET_N <= 0;
            cfg_rst_n  <= 0;
        end else begin
            if (pwr_cnt != 21'(T_CONFIG))
                pwr_cnt <= pwr_cnt + 1'b1;
            TD_RESET_N <= (pwr_cnt >= 21'(T_DECODER));
            cfg_rst_n  <= (pwr_cnt == 21'(T_CONFIG));
        end
    end

    logic cfg_done, cfg_err;

    av_config cfg (
        .clk(CLOCK_50), .rst_n(cfg_rst_n),
        .I2C_SCLK(FPGA_I2C_SCLK), .I2C_SDAT(FPGA_I2C_SDAT),
        .done(cfg_done), .error(cfg_err));

    // 3. Video domain (TD_CLK27). It only runs while the decoder is out of reset.
    logic [1:0] vrst_sync;
    logic       vrst_n;

    always_ff @(posedge TD_CLK27)
        vrst_sync <= {vrst_sync[0], rst_n};
    assign vrst_n = vrst_sync[1];

    logic       trs, trs_f, trs_v, trs_h, y_valid;
    logic [7:0] y;
    logic [9:0] x;

    bt656_rx rx (
        .clk(TD_CLK27), .rst_n(vrst_n), .data(TD_DATA),
        .trs(trs), .trs_f(trs_f), .trs_v(trs_v), .trs_h(trs_h),
        .y_valid(y_valid), .y(y), .x(x));

    logic        v_tick;
    logic [10:0] v_active, v_total;
    logic [9:0]  v_samples;
    logic [7:0]  v_luma;

    video_stats stats (
        .clk(TD_CLK27), .rst_n(vrst_n),
        .trs(trs), .trs_f(trs_f), .trs_v(trs_v), .trs_h(trs_h),
        .y_valid(y_valid), .y(y), .x(x),
        .tick(v_tick), .frame_active(v_active), .frame_total(v_total),
        .line_samples(v_samples), .luma_avg(v_luma));

    // 4. Into the 50 MHz domain. tick goes through three flip-flops; when it changes,
    // the stats have been stable for at least two 50 MHz cycles and stay stable for
    // a whole field, so they are copied directly.
    logic [2:0]  tick_sync;
    logic        field_edge;
    logic [10:0] s_active, s_total;
    logic [9:0]  s_samples;
    logic [7:0]  s_luma;

    always_ff @(posedge CLOCK_50)
        tick_sync <= {tick_sync[1:0], v_tick};
    assign field_edge = tick_sync[2] ^ tick_sync[1];

    always_ff @(posedge CLOCK_50) begin
        if (!rst_n) begin
            s_active  <= 0;
            s_total   <= 0;
            s_samples <= 0;
            s_luma    <= 0;
        end else if (field_edge) begin
            s_active  <= v_active;
            s_total   <= v_total;
            s_samples <= v_samples;
            s_luma    <= v_luma;
        end
    end

    // 5. Fields per second, counted against the 50 MHz board clock.
    localparam int ONE_SEC = 50_000_000;
    logic [25:0] sec_cnt;
    logic [7:0]  fld_cnt, fps;

    always_ff @(posedge CLOCK_50) begin
        if (!rst_n) begin
            sec_cnt <= 0;
            fld_cnt <= 0;
            fps     <= 0;
        end else if (sec_cnt == 26'(ONE_SEC - 1)) begin
            sec_cnt <= 0;
            fps     <= fld_cnt + field_edge;
            fld_cnt <= 0;
        end else begin
            sec_cnt <= sec_cnt + 1'b1;
            fld_cnt <= fld_cnt + field_edge;
        end
    end

    // 6. Video present: a field arrived in the last 100 ms.
    logic [22:0] quiet;                     // cycles since the last field
    logic        present;

    always_ff @(posedge CLOCK_50) begin
        if (!rst_n)
            quiet <= '1;
        else if (field_edge)
            quiet <= 0;
        else if (quiet != '1)
            quiet <= quiet + 1'b1;
    end
    assign present = (quiet < 23'd5_000_000);

    // 7. Display
    function automatic logic [15:0] to_bcd(input logic [10:0] bin);   // 0-2047 -> 4 digits
        logic [15:0] bcd;
        bcd = 0;
        for (int i = 10; i >= 0; i--) begin
            for (int k = 0; k < 4; k++)
                if (bcd[4*k +: 4] >= 4'd5)
                    bcd[4*k +: 4] = bcd[4*k +: 4] + 4'd3;
            bcd = {bcd[14:0], bin[i]};
        end
        return bcd;
    endfunction

    logic [10:0] shown;
    logic [15:0] digits;

    always_comb begin
        case (SW[2:0])
            3'd0:    shown = s_active;
            3'd1:    shown = s_total;
            3'd2:    shown = {1'b0, s_samples};
            3'd3:    shown = {3'b0, fps};
            3'd4:    shown = {3'b0, s_luma};
            default: shown = 0;
        endcase
    end

    always_ff @(posedge CLOCK_50)
        digits <= to_bcd(shown);

    hex7seg h0 (.value(digits[3:0]),   .seg(HEX0));
    hex7seg h1 (.value(digits[7:4]),   .seg(HEX1));
    hex7seg h2 (.value(digits[11:8]),  .seg(HEX2));
    hex7seg h3 (.value(digits[15:12]), .seg(HEX3));
    assign HEX4 = 7'h7F;                    // blank
    hex7seg h5 (.value({1'b0, SW[2:0]}), .seg(HEX5));

    assign LEDR[0] = cfg_done;
    assign LEDR[1] = cfg_err;
    assign LEDR[2] = present;
    genvar k;
    generate
        for (k = 0; k < 7; k = k + 1) begin : bar
            assign LEDR[3 + k] = (s_luma >= 8'(32 * (k + 1)));
        end
    endgenerate
endmodule

`default_nettype wire
