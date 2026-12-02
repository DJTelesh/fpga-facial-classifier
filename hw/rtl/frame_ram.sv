`timescale 1ns/1ps
`default_nettype none

// Frame buffer: simple dual-port RAM with separate write and read clocks (video in on
// TD_CLK27, VGA out on CLOCK_50). Quartus builds it from M10K blocks.
// Read latency: rdata holds mem[raddr] one rclk cycle after raddr is presented.
// Writes and reads are not synchronised to each other, so a frame shown on VGA can
// contain parts of two video fields (tearing); for a live camera view that is acceptable.
module frame_ram #(
    parameter int DEPTH = 320 * 240,
    parameter int AW    = 17
) (
    input  logic          wclk,
    input  logic          we,
    input  logic [AW-1:0] waddr,
    input  logic [7:0]    wdata,
    input  logic          rclk,
    input  logic [AW-1:0] raddr,
    output logic [7:0]    rdata
);
    logic [7:0] mem [0:DEPTH-1];

    always_ff @(posedge wclk)
        if (we)
            mem[waddr] <= wdata;

    always_ff @(posedge rclk)
        rdata <= mem[raddr];
endmodule

`default_nettype wire
