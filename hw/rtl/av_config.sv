`timescale 1ns/1ps
`default_nettype none

// Configures the DE1-SoC's ADV7180 video decoder (and the WM8731 audio codec on the
// same I2C bus) once after reset, by sending the Intel University Program init table
// (hw/ip/intel_up/). This is the auto-init half of the Platform Designer
// "Audio and Video Config" core with the Avalon register interface removed, so it
// needs no Qsys system and no HPS.
//
// 57 I2C writes: entries 0-9 audio, 10-56 video. The ADV7180 table selects composite
// input, autodetects PAL/NTSC and outputs 8-bit BT.656 on TD_DATA at 27 MHz.
//
// I2C rate: the bus clock is clk / 2^SCCW. The stereo_vision design ran this at
// 100 MHz; at 50 MHz it runs at half the rate, which the chips accept (I2C has no
// minimum rate). All 57 writes take well under a second.
module av_config (
    input  logic clk,
    input  logic rst_n,
    output logic I2C_SCLK,
    inout  wire  I2C_SDAT,
    output logic done,      // every entry was sent and acknowledged
    output logic error      // a chip did not acknowledge a write
);
    // Same constants as the generated Computer_System_AV_Config.v
    localparam int DW   = 26;   // 27-bit frame: 3 bytes, each followed by an ACK slot
    localparam int AIRS = 57;   // init ROM entries
    localparam int AIAW = 5;    // init ROM address width - 1
    localparam int SBCW = 4;    // serial bus counter width - 1
    localparam int SCCW = 11;   // slow clock counter width
    localparam logic [DW:0] WRITE_MASK = {8'h00, 1'b1, 8'h00, 1'b1, 8'h00, 1'b1};
    localparam logic [DW:0] READ_MASK  = {8'h00, 1'b1, 8'hFF, 1'b0, 8'h00, 1'b1};
    localparam logic [SBCW:0] RESTART_COUNTER = 'h9;

    logic            reset;
    logic [AIAW:0]   rom_address;
    logic [DW:0]     rom_data;
    logic [DW:0]     init_data;
    logic            init_transfer;
    logic            transfer_complete;
    logic [DW:0]     data_from_controller;
    logic            ack;

    assign reset = ~rst_n;

    // A 1 in any ACK slot means the chip did not pull SDA low: no acknowledge.
    assign ack = data_from_controller[18] | data_from_controller[9] | data_from_controller[0];

    altera_up_av_config_auto_init #(.ROM_SIZE(AIRS), .AW(AIAW), .DW(DW)) auto_init (
        .clk                (clk),
        .reset              (reset),
        .clear_error        (1'b0),
        .ack                (ack),
        .transfer_complete  (transfer_complete),
        .rom_data           (rom_data),
        .data_out           (init_data),
        .transfer_data      (init_transfer),
        .rom_address        (rom_address),
        .auto_init_complete (done),
        .auto_init_error    (error)
    );

    // Audio values as generated for the stereo_vision DE1-SoC Computer.
    altera_up_av_config_auto_init_ob_de1_soc #(
        .AUD_LINE_IN_LC  (9'h01A), .AUD_LINE_IN_RC  (9'h01A),
        .AUD_LINE_OUT_LC (9'h07B), .AUD_LINE_OUT_RC (9'h07B),
        .AUD_ADC_PATH    (9'd157), .AUD_DAC_PATH    (9'h006),
        .AUD_POWER       (9'h000), .AUD_DATA_FORMAT (9'd77),
        .AUD_SAMPLE_CTRL (9'd0),   .AUD_SET_ACTIVE  (9'h001)
    ) init_rom (
        .rom_address (rom_address),
        .rom_data    (rom_data)
    );

    altera_up_av_config_serial_bus_controller #(.DW(DW), .CW(SBCW), .SCCW(SCCW)) i2c (
        .clk                   (clk),
        .reset                 (reset),
        .start_transfer        (init_transfer),
        .data_in               (init_data),
        .transfer_mask         (WRITE_MASK),
        .restart_counter       (RESTART_COUNTER),
        .restart_data_in       ({8'h41, 1'b0, 8'h00, 1'b0, 8'h00, ack}),  // reads only; unused
        .restart_transfer_mask (READ_MASK),
        .serial_data           (I2C_SDAT),
        .serial_clk            (I2C_SCLK),
        .serial_en             (),
        .data_out              (data_from_controller),
        .transfer_complete     (transfer_complete)
    );
endmodule

`default_nettype wire
