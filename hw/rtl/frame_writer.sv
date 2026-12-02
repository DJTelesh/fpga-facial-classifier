`timescale 1ns/1ps
`default_nettype none

// Writes each video field into a W x H grayscale frame buffer. Runs on the pixel clock
// (TD_CLK27), fed by bt656_rx.
//
// Horizontal: luma samples X0 .. X0+2W-1 are used (640 of the 720 for W = 320, centred);
// each stored pixel is the mean of two neighbouring samples.
// Vertical: one stored row per active line of the field. H rows are taken from the middle
// of the field: the offset is set from the active-line count of the previous field, so
// PAL (288 lines) skips 24 lines at the top and NTSC (240) skips none.
// Both fields are written to the same rows (no interlacing), so the picture is updated
// 50 or 60 times a second at half the vertical resolution of a full frame.
//
// Row r, column c is at address r*W + c. One write per two luma samples; wrow and wcol
// give the same position as numbers (for tile_builder).
module frame_writer #(
    parameter int W  = 320,                 // stored columns
    parameter int H  = 240,                 // stored rows
    parameter int X0 = 40                   // first luma sample used; must be even
) (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        trs,                // from bt656_rx
    input  logic        trs_f,
    input  logic        trs_v,
    input  logic        trs_h,
    input  logic        y_valid,
    input  logic [7:0]  y,
    input  logic [9:0]  x,
    output logic        we,                 // to the frame buffer
    output logic [16:0] waddr,
    output logic [7:0]  wdata,
    output logic [7:0]  wrow,               // row of the pixel being written (H <= 256)
    output logic [8:0]  wcol                // its column (W <= 512)
);
    logic        cur_f;                     // F of the field being written
    logic [9:0]  act_cnt;                   // active lines so far in this field
    logic [9:0]  v_off;                     // first active line that is stored
    logic        row_ok;                    // the current line is one of the H stored rows
    logic [16:0] row_base;                  // address of column 0 of the current row
    logic [7:0]  row_cur;                   // number of the current row
    logic [7:0]  y_even;                    // first sample of the current pair

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            cur_f    <= 0;
            act_cnt  <= 0;
            v_off    <= 0;
            row_ok   <= 0;
            row_base <= 0;
            row_cur  <= 0;
            y_even   <= 0;
            we       <= 0;
            waddr    <= 0;
            wdata    <= 0;
            wrow     <= 0;
            wcol     <= 0;
        end else begin
            we <= 0;

            if (trs) begin
                if (trs_f != cur_f) begin
                    // Field boundary (always on an EAV): centre the next field's rows.
                    cur_f   <= trs_f;
                    act_cnt <= 0;
                    v_off   <= (act_cnt > 10'(H)) ? (act_cnt - 10'(H)) >> 1 : 10'd0;
                    row_ok  <= 0;
                end else if (!trs_h && !trs_v) begin
                    // SAV of an active line
                    act_cnt  <= act_cnt + 1'b1;
                    row_ok   <= (act_cnt >= v_off) && (act_cnt < v_off + 10'(H));
                    row_base <= 17'((act_cnt - v_off) * W);
                    row_cur  <= 8'(act_cnt - v_off);
                end else if (trs_h) begin
                    row_ok <= 0;                // EAV: the line is over
                end
            end

            // trs and y_valid are never high in the same cycle.
            if (y_valid && row_ok && (x >= 10'(X0)) && (x < 10'(X0 + 2 * W))) begin
                if (!x[0]) begin
                    y_even <= y;
                end else begin
                    we    <= 1;
                    waddr <= row_base + 17'((x - 10'(X0)) >> 1);
                    wdata <= 8'(({1'b0, y_even} + {1'b0, y}) >> 1);
                    wrow  <= row_cur;
                    wcol  <= 9'((x - 10'(X0)) >> 1);
                end
            end
        end
    end
endmodule

`default_nettype wire
