// bt656_rx + frame_writer + frame_ram + tile_builder + vga_out: a generated BT.656 stream
// in, VGA out. Expected values are computed here from the stream's pattern, independently
// of the RTL.
//   Phase 1 (pattern 0, every sample different): every stored pixel, every tile pixel,
//            the write counts and tile ticks; then one whole VGA frame clock by clock
//            (syncs, blanking, every pixel, including the face-box frame and the tile
//            thumbnail), with no class yet (blue frame).
//   Phase 2 (pattern 1, flat over each tile block, luma 1-254): stored and tile pixels
//            again, which covers the stretch's clamps at 0 and 255; then three VGA
//            frames, one per class driven on cls (green, white, yellow, red frame), then one
//            with the face guides turned off, then one with the expression icon off.
//   Phase 3: one VGA frame of the colour-bar test pattern (guides and icon on: not
//            drawn there).
// The face guides and the expression icon are on in every camera-view frame except
// the one that turns each off.
// With +ppm=<dir>, every checked frame is also written as <dir>/frame<k>.ppm (what the
// DAC sampled, 640 x 480), k = 0, 1, ... in the order above.
// Run from the REPO ROOT:
//   iverilog -g2012 -o tb_video_vga.vvp hw/rtl/bt656_rx.sv hw/rtl/frame_writer.sv hw/rtl/frame_ram.sv hw/rtl/tile_builder.sv hw/rtl/vga_out.sv hw/tb/tb_video_vga.sv
//   vvp -n tb_video_vga.vvp
// NTSC timing instead of PAL: add -Ptb_video_vga.PAL=0 to the iverilog line.
`timescale 1ns/1ps
`default_nettype none

module tb_video_vga;

    parameter int PAL = 1;
    localparam int BYTES_PER_LINE = PAL ? 1728 : 1716;
    localparam int ACTIVE = PAL ? 288 : 240;             // active lines per field
    localparam int LINES0 = PAL ? 312 : 262;
    localparam int LINES1 = PAL ? 313 : 263;
    localparam int TOP0   = PAL ? 22  : 19;
    localparam int TOP1   = PAL ? 23  : 20;
    localparam int W = 320, H = 240, X0 = 40;
    localparam int V_OFF  = (ACTIVE - H) / 2;            // first stored active line
    localparam int TN = 48, BOX_R0 = 24, BOX_C0 = 64;    // tile, face box (stored pixels)

    logic clk27 = 0, clk50 = 0;
    always #18.5 clk27 = ~clk27;
    always #10   clk50 = ~clk50;

    logic        rst_n, test_pattern, guides, icon;
    logic [1:0]  cls;
    logic        cls_valid;
    logic [7:0]  data;
    logic        trs, trs_f, trs_v, trs_h, y_valid;
    logic [7:0]  y;
    logic [9:0]  x;
    logic        we;
    logic [16:0] waddr, raddr;
    logic [7:0]  wdata, rdata;
    logic [7:0]  wrow;
    logic [8:0]  wcol;
    logic        t_we, tick;
    logic [11:0] t_addr, taddr;
    logic [7:0]  t_data, tdata;
    logic [7:0]  VGA_R, VGA_G, VGA_B;
    logic        VGA_CLK, VGA_HS, VGA_VS, VGA_BLANK_N, VGA_SYNC_N;

    bt656_rx rx (
        .clk(clk27), .rst_n(rst_n), .data(data),
        .trs(trs), .trs_f(trs_f), .trs_v(trs_v), .trs_h(trs_h),
        .y_valid(y_valid), .y(y), .x(x));

    frame_writer #(.W(W), .H(H), .X0(X0)) fw (
        .clk(clk27), .rst_n(rst_n),
        .trs(trs), .trs_f(trs_f), .trs_v(trs_v), .trs_h(trs_h),
        .y_valid(y_valid), .y(y), .x(x),
        .we(we), .waddr(waddr), .wdata(wdata), .wrow(wrow), .wcol(wcol));

    frame_ram #(.DEPTH(W * H), .AW(17)) ram (
        .wclk(clk27), .we(we), .waddr(waddr), .wdata(wdata),
        .rclk(clk50), .raddr(raddr), .rdata(rdata));

    tile_builder #(.N(TN), .ROW0(BOX_R0), .COL0(BOX_C0)) tiles (
        .clk(clk27), .rst_n(rst_n),
        .we(we), .wrow(wrow), .wcol(wcol), .wdata(wdata),
        .t_we(t_we), .t_addr(t_addr), .t_data(t_data), .tick(tick));

    frame_ram #(.DEPTH(TN * TN), .AW(12)) tile (
        .wclk(clk27), .we(t_we), .waddr(t_addr), .wdata(t_data),
        .rclk(clk50), .raddr(taddr), .rdata(tdata));

    vga_out #(.W(W), .H(H), .BOX_R0(BOX_R0), .BOX_C0(BOX_C0), .BOX_SIDE(4 * TN),
              .TN(TN), .THUMB_X(16), .THUMB_Y(16)) vga (
        .clk(clk50), .rst_n(rst_n), .test_pattern(test_pattern), .guides(guides), .icon(icon),
        .raddr(raddr), .rdata(rdata), .taddr(taddr), .tdata(tdata),
        .cls(cls), .cls_valid(cls_valid),
        .VGA_R(VGA_R), .VGA_G(VGA_G), .VGA_B(VGA_B), .VGA_CLK(VGA_CLK),
        .VGA_HS(VGA_HS), .VGA_VS(VGA_VS), .VGA_BLANK_N(VGA_BLANK_N),
        .VGA_SYNC_N(VGA_SYNC_N));

    // ---- BT.656 stream (same generator as tb_video_stats) ----
    function automatic logic [7:0] xy(input logic f, input logic v, input logic h);
        return {1'b1, f, v, h, v ^ h, f ^ h, f ^ v, f ^ v ^ h};
    endfunction

    // Luma of active line `line`, sample `px`. Never 00 or FF.
    //   0: 16-235, every neighbouring sample different
    //   1: 1-254, constant over 8 samples x 4 lines (one tile block, which starts at a
    //      sample multiple of 8 and a line multiple of 4 in both PAL and NTSC)
    int pat_mode = 0;

    function automatic logic [7:0] pattern(input int line, input int px);
        if (pat_mode == 0)
            return 8'(16 + ((px * 3 + line * 7) % 220));
        else
            return 8'(1 + (((px / 8) * 37 + (line / 4) * 53) % 254));
    endfunction

    task automatic send(input logic [7:0] b);
        @(negedge clk27);
        data = b;
    endtask

    task automatic send_line(input logic f, input logic v, input int aline);
        send(8'hFF); send(8'h00); send(8'h00); send(xy(f, v, 1'b1));
        for (int i = 0; i < BYTES_PER_LINE - 1448; i += 2) begin
            send(8'h80); send(8'h10);
        end
        send(8'hFF); send(8'h00); send(8'h00); send(xy(f, v, 1'b0));
        for (int px = 0; px < 720; px++) begin
            send(v ? 8'h80 : (px % 2 == 0) ? 8'h60 : 8'hA0);
            send(v ? 8'h10 : pattern(aline, px));
        end
    endtask

    task automatic send_field(input logic f);
        int lines, top;
        logic v;
        lines = f ? LINES1 : LINES0;
        top   = f ? TOP1   : TOP0;
        for (int l = 0; l < lines; l++) begin
            v = (l < top) || (l >= top + ACTIVE);
            send_line(f, v, l - top);
        end
    endtask

    // ---- Expected values ----
    // Stored pixel (r, c): mean of luma samples X0+2c and X0+2c+1 of active line r+V_OFF.
    function automatic logic [7:0] stored(input int r, input int c);
        return 8'((int'(pattern(r + V_OFF, X0 + 2 * c)) +
                   int'(pattern(r + V_OFF, X0 + 2 * c + 1))) / 2);
    endfunction

    // Tile pixel (i, j): sum of the 4 x 4 stored pixels, mapped 16*16 -> 0, 16*235 -> 255.
    logic [7:0] exp_tile [TN * TN];

    task automatic compute_tile();
        int s, p;
        for (int i = 0; i < TN; i++)
            for (int j = 0; j < TN; j++) begin
                s = 0;
                for (int a = 0; a < 4; a++)
                    for (int b = 0; b < 4; b++)
                        s += stored(BOX_R0 + 4 * i + a, BOX_C0 + 4 * j + b);
                p = (s <= 256) ? 0 : ((s - 256) * 299) / 4096;
                exp_tile[i * TN + j] = 8'((p > 255) ? 255 : p);
            end
    endtask

    int fails = 0;

    task automatic check(input string name, input int got, input int expected);
        if (got == expected)
            $display("PASS %s: %0d", name, got);
        else begin
            $display("FAIL %s: %0d, expected %0d", name, got, expected);
            fails++;
        end
    endtask

    int   writes = 0, t_writes = 0, ticks = 0;
    logic tick_prev = 0;
    always @(posedge clk27)
        if (rst_n) begin
            if (we)
                writes++;
            if (t_we)
                t_writes++;
            if (tick !== tick_prev)
                ticks++;
            tick_prev = tick;
        end

    // Stream two fields, then check both RAMs.
    task automatic run_fields(input string tag);
        int errs, n0, n255;
        writes = 0;
        t_writes = 0;
        ticks = 0;
        send_field(1'b0);
        send_field(1'b1);
        repeat (3) send_line(1'b0, 1'b1, 0);
        repeat (10) @(negedge clk27);

        // Field 0 may be stored with a different row offset (phase 1: none measured yet);
        // field 1 overwrites every row and every tile pixel, so the RAMs hold field 1.
        check({tag, " frame buffer writes, 2 fields"}, writes, 2 * W * H);
        check({tag, " tile writes, 2 fields"}, t_writes, 2 * TN * TN);
        check({tag, " tile ticks, 2 fields"}, ticks, 2);

        errs = 0;
        for (int r = 0; r < H; r++)
            for (int c = 0; c < W; c++)
                if (ram.mem[r * W + c] !== stored(r, c)) begin
                    errs++;
                    if (errs <= 10)
                        $display("FAIL stored pixel row %0d col %0d: %h, expected %h",
                                 r, c, ram.mem[r * W + c], stored(r, c));
                end
        check({tag, " stored pixel mismatches"}, errs, 0);

        compute_tile();
        errs = 0;
        n0 = 0;
        n255 = 0;
        for (int k = 0; k < TN * TN; k++) begin
            if (tile.mem[k] !== exp_tile[k]) begin
                errs++;
                if (errs <= 10)
                    $display("FAIL tile pixel %0d (row %0d col %0d): %0d, expected %0d",
                             k, k / TN, k % TN, tile.mem[k], exp_tile[k]);
            end
            n0   += (exp_tile[k] == 8'd0);
            n255 += (exp_tile[k] == 8'd255);
        end
        check({tag, " tile pixel mismatches"}, errs, 0);
        $display("     (%s %0d tile pixels clamped to 0, %0d to 255)", tag, n0, n255);
    endtask

    // Expression icon, top right: 96 x 96 at x 528-623, y 16-111. (px, py) = a pixel's
    // centre relative to the square's centre; shapes in pixels (see vga_out.sv).
    function automatic logic [23:0] icon_rgb(input int h, input int v, input logic [1:0] c,
                                             input logic valid, input logic [23:0] colour);
        real px, py, my;
        bit face, eyes, mouth;
        px = h - 528 - 47.5;
        py = v - 16 - 47.5;
        face = px * px + py * py < 44.0 * 44.0;
        eyes = ((px + 16) ** 2 + (py + 12) ** 2 < 36.0) || ((px - 16) ** 2 + (py + 12) ** 2 < 36.0);
        case (c)
            2'd0: mouth = (px * px + (py - 2) ** 2 >= 22.0 * 22.0) &&
                          (px * px + (py - 2) ** 2 < 28.0 * 28.0) && (py - 2 >= 10.0);
            2'd1: mouth = (px > -16.0) && (px < 16.0) && (py >= 14.0) && (py < 20.0);
            2'd2: begin
                my = py - 20;
                mouth = (px * px / 121.0 + my * my / 196.0 < 1.0) &&
                        !(px * px / 25.0 + my * my / 64.0 < 1.0);
            end
            default: begin   // angry: eyebrows within 3 px (vertically) of the lines from
                             // (-26, -30) to (-6, -21) and mirrored; frown
                my = py - 42;
                mouth = (px >= -26 && px <= -6 && (py - (-21 + 0.45 * (px + 6))) ** 2 < 9.0) ||
                        (px >= 6 && px <= 26 && (py - (-21 - 0.45 * (px - 6))) ** 2 < 9.0) ||
                        (px * px + my * my >= 20.0 * 20.0 && px * px + my * my < 26.0 * 26.0 &&
                         my <= -10.0);
            end
        endcase
        if (!face || (valid && (eyes || mouth)))
            return 24'h000000;
        return colour;
    endfunction

    string ppm_dir = "";
    int    frame_no = 0;

    // Wait until the DAC sees VGA_VS fall: that sample is pixel h = 0 of line v = 490.
    // prev starts from the current VS, so a call made while VS is already low waits
    // for the next frame's fall.
    task automatic wait_vs_fall();
        logic prev;
        prev = VGA_VS;
        forever begin
            @(posedge VGA_CLK);
            if (prev && !VGA_VS)
                return;
            prev = VGA_VS;
        end
    endtask

    // Check every DAC sample of one frame, from a VS fall to the next one inclusive,
    // against the VGA timing and screen layout written out independently of vga_out:
    // thumbnail at x 16-111, y 16-111; expression icon x 528-623, y 16-111 (icon_rgb);
    // face box x 128-511, y 48-431, frame 2 pixels wide
    // around it in the class colour; magenta guides in the box (tile pixel = 8 x 8 screen
    // pixels): eye crosses centred between x 251/252 and 387/388 (tile columns 15 and 32)
    // and y 187/188 (tile row 17), arms 16 long and 2 thick; mouth bar y 355-356 (tile row
    // 38), x 264-375 (tile columns 17-30), with 2-wide end ticks y 350-361.
    // Counts the guide pixels drawn.
    task automatic check_frame(input bit bars, output int errs, output int n_guide);
        int h, v, k, fd;
        bit vis, hs, vs, thumb, box, frame, guide, isq;
        logic [7:0] er, eg, eb;
        logic [23:0] colour;
        logic [2:0] bar;
        errs = 0;
        n_guide = 0;
        fd = 0;
        if (ppm_dir != "") begin
            fd = $fopen($sformatf("%s/frame%0d.ppm", ppm_dir, frame_no), "w");
            $fwrite(fd, "P3\n640 480\n255\n");
        end
        frame_no++;
        for (k = 0; k <= 525 * 800; k++) begin
            if (k > 0)
                @(posedge VGA_CLK);
            h = k % 800;
            v = (490 + k / 800) % 525;
            vis   = (h < 640) && (v < 480);
            hs    = !((h >= 656) && (h < 752));
            vs    = !((v >= 490) && (v < 492));
            thumb = (h >= 16) && (h < 112) && (v >= 16) && (v < 112);
            box   = (h >= 128) && (h < 512) && (v >= 48) && (v < 432);
            frame = (h >= 126) && (h < 514) && (v >= 46) && (v < 434) && !box;
            isq   = icon && (h >= 528) && (h < 624) && (v >= 16) && (v < 112);
            colour = !cls_valid  ? 24'h0000FF :   // no result: blue
                     cls == 2'd0 ? 24'h00FF00 :   // smiling: green
                     cls == 2'd1 ? 24'hFFFFFF :   // neutral: white
                     cls == 2'd2 ? 24'hFFFF00 :   // surprised: yellow
                                   24'hFF0000;    // angry: red
            guide = guides && (
                    ((v == 187 || v == 188) && ((h >= 244 && h < 260) || (h >= 380 && h < 396))) ||
                    ((v >= 180 && v < 196) && (h == 251 || h == 252 || h == 387 || h == 388)) ||
                    ((v == 355 || v == 356) && (h >= 264 && h < 376)) ||
                    ((v >= 350 && v < 362) && (h == 264 || h == 265 || h == 374 || h == 375)));
            bar   = 3'(h / 80);
            if (!vis)
                {er, eg, eb} = 24'h0;
            else if (bars)
                {er, eg, eb} = {{8{~bar[1]}}, {8{~bar[2]}}, {8{~bar[0]}}};
            else if (thumb) begin
                er = exp_tile[((v - 16) / 2) * TN + (h - 16) / 2];
                eg = er;
                eb = er;
            end else if (isq)
                {er, eg, eb} = icon_rgb(h, v, cls, cls_valid, colour);
            else if (frame)
                {er, eg, eb} = colour;
            else if (guide) begin
                {er, eg, eb} = 24'hFF00FF;
                n_guide++;
            end else begin
                er = stored(v / 2, h / 2);
                eg = er;
                eb = er;
            end
            if (VGA_HS !== hs || VGA_VS !== vs || VGA_BLANK_N !== vis || VGA_SYNC_N !== 1'b0 ||
                VGA_R !== er || VGA_G !== eg || VGA_B !== eb) begin
                errs++;
                if (errs <= 10)
                    $display("FAIL VGA h %0d v %0d: HS %b VS %b BLANK_N %b RGB %h %h %h, expected %b %b %b %h %h %h",
                             h, v, VGA_HS, VGA_VS, VGA_BLANK_N, VGA_R, VGA_G, VGA_B,
                             hs, vs, vis, er, eg, eb);
            end
            if (fd != 0 && vis)
                $fwrite(fd, "%0d %0d %0d\n", VGA_R, VGA_G, VGA_B);
        end
        if (fd != 0)
            $fclose(fd);
    endtask

    int vga_errs, n_guide;

    initial begin
        $display("%s timing: %0d active lines/field, rows %0d-%0d stored, samples %0d-%0d",
                 PAL ? "PAL" : "NTSC", ACTIVE, V_OFF, V_OFF + H - 1, X0, X0 + 2 * W - 1);
        data = 8'h80;
        test_pattern = 0;
        guides = 1;
        icon = 1;
        cls = 2'd0;
        void'($value$plusargs("ppm=%s", ppm_dir));
        cls_valid = 0;
        rst_n = 0;
        repeat (4) @(negedge clk27);
        rst_n = 1;

        pat_mode = 0;
        run_fields("pattern 0:");
        wait_vs_fall();
        check_frame(0, vga_errs, n_guide);
        check("VGA frame mismatches, camera view, no class", vga_errs, 0);
        // 2 crosses x (16 x 2 + 2 x 16 - 2 x 2 overlap) + bar 112 x 2 + 2 ticks x
        // (12 x 2 - 2 x 2 overlap) = 120 + 224 + 40
        check("guide pixels in the frame", n_guide, 384);

        pat_mode = 1;
        run_fields("pattern 1:");

        // cls is changed (at a CLOCK_50 negedge) before the checked frame starts.
        for (int c = 0; c < 4; c++) begin
            @(negedge clk50);
            cls = 2'(c);
            cls_valid = 1;
            wait_vs_fall();
            check_frame(0, vga_errs, n_guide);
            check($sformatf("VGA frame mismatches, camera view, class %0d", c), vga_errs, 0);
        end

        @(negedge clk50);
        guides = 0;
        wait_vs_fall();
        check_frame(0, vga_errs, n_guide);
        check("VGA frame mismatches, camera view, guides off", vga_errs, 0);
        check("guide pixels in the frame, guides off", n_guide, 0);
        guides = 1;

        @(negedge clk50);
        icon = 0;
        wait_vs_fall();
        check_frame(0, vga_errs, n_guide);
        check("VGA frame mismatches, camera view, icon off", vga_errs, 0);
        icon = 1;

        @(negedge clk50);
        test_pattern = 1;
        wait_vs_fall();
        check_frame(1, vga_errs, n_guide);
        check("VGA frame mismatches, colour bars", vga_errs, 0);

        if (fails == 0)
            $display("ALL TESTS PASSED");
        else
            $display("*** %0d FAIL(s) ***", fails);
        $fflush();      // vvp here can crash on exit and lose unflushed output
        $finish;
    end

endmodule

`default_nettype wire
