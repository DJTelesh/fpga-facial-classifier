`timescale 1ns/1ps
`default_nettype none

// ITU-R BT.656 receiver, luma only. Runs on the decoder's 27 MHz pixel clock
// (TD_CLK27 on the DE1-SoC), one byte of TD_DATA per rising edge.
//
// The stream, per line:
//   FF 00 00 XY   EAV (end of active video), XY bit 4 (H) = 1
//   80 10 80 10 ...   horizontal blanking
//   FF 00 00 XY   SAV (start of active video), H = 0
//   Cb Y Cr Y Cb Y Cr Y ...   active video, 1440 bytes = 720 luma samples
// XY = 1 F V H P3 P2 P1 P0: F = field, V = 1 in vertical blanking lines.
// 00 and FF never occur in video data, so FF 00 00 can only be a timing code.
//
// Outputs are registered; y/x are valid when y_valid is high, and trs_* when trs is.
module bt656_rx #(
    parameter int MAX_X = 720               // luma samples per line that are passed on
) (
    input  logic       clk,
    input  logic       rst_n,
    input  logic [7:0] data,                // TD_DATA, straight from the pin
    output logic       trs,                 // an EAV or SAV code was just received
    output logic       trs_f,               // its F, V and H bits
    output logic       trs_v,
    output logic       trs_h,               // 1 = EAV, 0 = SAV
    output logic       y_valid,             // y is one luma sample of an active line
    output logic [7:0] y,
    output logic [9:0] x                    // its position in the line, 0 .. MAX_X-1
);
    logic [7:0]  d;                         // the current byte, registered at the pin
    logic [7:0]  p1, p2, p3;                // the three bytes before it
    logic        is_xy;                     // d is the XY byte of a timing code
    logic        active;                    // inside the active part of an active line
    logic [10:0] idx;                       // bytes since SAV: 0 Cb, 1 Y, 2 Cr, 3 Y, ...

    assign is_xy = (p3 == 8'hFF) && (p2 == 8'h00) && (p1 == 8'h00);

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            d  <= 8'h80;
            p1 <= 8'h80;
            p2 <= 8'h80;
            p3 <= 8'h80;
        end else begin
            d  <= data;
            p1 <= d;
            p2 <= p1;
            p3 <= p2;
        end
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            active  <= 0;
            idx     <= 0;
            trs     <= 0;
            trs_f   <= 0;
            trs_v   <= 0;
            trs_h   <= 0;
            y_valid <= 0;
            y       <= 0;
            x       <= 0;
        end else begin
            trs     <= 0;
            y_valid <= 0;
            if (is_xy) begin
                trs    <= 1;
                trs_f  <= d[6];
                trs_v  <= d[5];
                trs_h  <= d[4];
                // Active video follows an SAV (H = 0) outside vertical blanking (V = 0).
                // Bit 7 of a real XY is always 1.
                active <= d[7] && !d[5] && !d[4];
                idx    <= 0;
            end else if (active) begin
                if (d == 8'hFF) begin
                    active <= 0;            // first byte of the next code: the line is over
                end else begin
                    if (idx[0] && (idx[10:1] < MAX_X)) begin
                        y_valid <= 1;       // odd bytes are luma
                        y       <= d;
                        x       <= idx[10:1];
                    end
                    idx <= idx + 1'b1;
                end
            end
        end
    end
endmodule

`default_nettype wire
