`timescale 1ns/1ps
`default_nettype none

// Per-field measurements of a BT.656 stream, from bt656_rx. Runs on the pixel clock.
//
// A field starts when the F bit of a timing code changes (BT.656 changes F on an EAV).
// At each field boundary the counts of the field that just ended are published and
// `tick` toggles. The published values then stay fixed for a whole field (16-20 ms),
// so another clock domain can copy them safely a few cycles after it sees tick change.
// The partial field before the first boundary after reset is never published.
module video_stats #(
    parameter int WIN_X0 = 104,             // brightness window: 512 samples x 128 lines,
    parameter int WIN_L0 = 56               // centred for both PAL (288) and NTSC (240)
) (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        trs,
    input  logic        trs_f,
    input  logic        trs_v,
    input  logic        trs_h,
    input  logic        y_valid,
    input  logic [7:0]  y,
    input  logic [9:0]  x,
    output logic        tick,               // toggles when the values below are updated
    output logic [10:0] frame_active,       // active lines, last two fields (PAL 576, NTSC 480)
    output logic [10:0] frame_total,        // all lines, last two fields (PAL 625, NTSC 525)
    output logic [9:0]  line_samples,       // luma samples in the last active line (720)
    output logic [7:0]  luma_avg            // mean luma of the window, last field (0-255)
);
    logic        cur_f;                     // F of the field being counted
    logic        seen_field;                // a boundary has been seen since reset
    logic [9:0]  act_cnt, tot_cnt;          // active / all lines so far in this field
    logic [9:0]  act_f [2];                 // last complete count for F = 0 and F = 1
    logic [9:0]  tot_f [2];
    logic        line_active;               // between an active SAV and the next EAV
    logic [9:0]  line_idx;                  // active line number within the field
    logic [9:0]  samp_cnt;                  // luma samples so far in this line
    logic [23:0] luma_sum;                  // 65,536 samples x 255 < 2^24
    logic        in_win;

    assign in_win = line_active &&
                    (x >= 10'(WIN_X0)) && (x < 10'(WIN_X0 + 512)) &&
                    (line_idx >= 10'(WIN_L0)) && (line_idx < 10'(WIN_L0 + 128));

    // Sums of registers that only change at a field boundary, together with tick.
    assign frame_active = act_f[0] + act_f[1];
    assign frame_total  = tot_f[0] + tot_f[1];

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            cur_f        <= 0;
            seen_field   <= 0;
            act_cnt      <= 0;
            tot_cnt      <= 0;
            act_f[0]     <= 0;
            act_f[1]     <= 0;
            tot_f[0]     <= 0;
            tot_f[1]     <= 0;
            line_active  <= 0;
            line_idx     <= 0;
            samp_cnt     <= 0;
            luma_sum     <= 0;
            luma_avg     <= 0;
            line_samples <= 0;
            tick         <= 0;
        end else begin
            if (trs) begin
                // Every EAV ends the current line.
                if (trs_h && line_active) begin
                    line_samples <= samp_cnt;
                    line_active  <= 0;
                end

                if (trs_f != cur_f) begin
                    // Field boundary: publish the field that just ended, start the next.
                    if (seen_field) begin
                        act_f[cur_f] <= act_cnt;
                        tot_f[cur_f] <= tot_cnt;
                        luma_avg     <= luma_sum[23:16];    // sum / 65,536
                        tick         <= ~tick;
                    end
                    seen_field <= 1;
                    cur_f      <= trs_f;
                    act_cnt    <= 0;
                    tot_cnt    <= {9'd0, trs_h};            // this EAV is the new field's first line
                    luma_sum   <= 0;
                end else begin
                    if (trs_h)
                        tot_cnt <= tot_cnt + 1'b1;
                    if (!trs_h && !trs_v) begin             // SAV of an active line
                        line_idx    <= act_cnt;
                        act_cnt     <= act_cnt + 1'b1;
                        samp_cnt    <= 0;
                        line_active <= 1;
                    end
                end
            end

            // trs and y_valid are never high in the same cycle.
            if (y_valid) begin
                samp_cnt <= samp_cnt + 1'b1;
                if (in_win)
                    luma_sum <= luma_sum + y;
            end
        end
    end
endmodule

`default_nettype wire
