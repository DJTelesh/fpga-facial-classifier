// Run from the REPO ROOT (the $readmemh paths are relative to it):
//   iverilog -g2012 -I test_vectors -o tb_network.vvp hw/rtl/mac_unit.sv hw/rtl/weight_rom.sv hw/rtl/dense_layer.sv hw/rtl/requant.sv hw/rtl/ram.sv hw/rtl/network.sv hw/tb/tb_network.sv
//   vvp -n tb_network.vvp
// int8 only for now. Another model, e.g. the 4-class fer4_far:
//   -I test_vectors/fer4_far -Ptb_network.VEC=\"test_vectors/fer4_far/\" -Ptb_network.N_CLASS=4
`timescale 1ns/1ps
`default_nettype none

module tb_network;

    localparam int N_IN     = 2304;
    localparam int N_HIDDEN = 64;
    parameter      VEC      = "test_vectors/";   // weights and golden values
    parameter  int N_CLASS  = 3;                 // 3 (fer3 models) or 4 (fer4: + angry)
    localparam int N_IMAGES = 4;        // must match N_IMAGES in gen_vectors.py
    localparam int EXPECTED = 147_649 + N_CLASS * (1 + 64 + 1 + 1);   // 147,850 for 3 classes
    localparam int TIMEOUT  = 200000;

    // 1. one signal per network port
    logic              clk;
    logic              rst_n;
    logic              start;
    logic signed [7:0] x_data;
    logic [11:0]       x_addr;
    logic [1:0]        pred;
    logic              done;

    // the image ROM, outside the network as on the board: all 4 images in one
    // ROM, image k starting at word k*2304
    logic [1:0]  img;           // which image this run uses
    logic [13:0] rom_addr;      // 9216 words need 14 bits

    //for python golden numbers, one image at a time
    logic signed [31:0] acc1_mem [0:N_HIDDEN-1];
    logic        [7:0]  h_mem    [0:N_HIDDEN-1];
    logic signed [31:0] acc2_mem [0:N_CLASS-1];
    logic        [7:0]  pred_mem [0:0];

    int fails = 0;      // mismatches, all images and stages
    int n1, nh, n2;     // acc1, h and acc2 values checked for this image
    int cycles;         // clock cycles from start to done

    // 2. the design under test, ports connected by name
    network #(.W1_FILE({VEC, "w1.hex"}), .B1_FILE({VEC, "b1.hex"}),
              .W2_FILE({VEC, "w2.hex"}), .B2_FILE({VEC, "b2.hex"}), .N_CLASSES(N_CLASS)) dut (
        .clk    (clk),
        .rst_n  (rst_n),
        .start  (start),
        .x_data (x_data),
        .x_addr (x_addr),
        .pred   (pred),
        .done   (done)
    );

    assign rom_addr = img * N_IN + x_addr;

    weight_rom #(.DATA_WIDTH(8), .DEPTH(N_IMAGES*N_IN), .INIT_FILE({VEC, "imgs_x.hex"})) x_rom (
        .clk  (clk),
        .addr (rom_addr),
        .data (x_data)
    );

    // Every task drives inputs on the negedge, so the network captures them on
    // the NEXT posedge.
    task automatic do_reset();
        start = 0;
        repeat (3) @(negedge clk) begin
            rst_n = 0;
        end
        @(negedge clk) begin
            rst_n = 1;
        end
    endtask

    // start high for exactly one cycle; layer 1 is in LOAD_BIAS when this returns
    task automatic pulse_start();
        @(negedge clk) begin
            start = 1;
        end
        @(negedge clk) begin
            start = 0;
        end
    endtask

    task automatic fail(input string msg);
        fails++;
        if (fails <= 10)   // don't bury the log
            $display("FAIL %s", msg);
    endtask

    // 3. 50 MHz clock
    initial clk = 0;
    always #10 clk = ~clk;

    initial begin
        rst_n = 0;
        start = 0;

        for (int k = 0; k < N_IMAGES; k++) begin
            $readmemh($sformatf("%simg%0d_acc1.hex", VEC, k), acc1_mem);
            $readmemh($sformatf("%simg%0d_h.hex", VEC, k),    h_mem);
            $readmemh($sformatf("%simg%0d_acc2.hex", VEC, k), acc2_mem);
            $readmemh($sformatf("%simg%0d_pred.hex", VEC, k), pred_mem);
            if ($isunknown(acc2_mem[0]) || $isunknown(pred_mem[0]))
                $fatal(1, "test vectors not loaded -- run vvp from the repo root");

            img = k;    // pick image k in the ROM, before the run starts

            do_reset();
            pulse_start();
            n1 = 0;
            nh = 0;
            n2 = 0;
            cycles = 0;

            // Watch every stage inside the network, so a mismatch points at a
            // layer (contract section 8): acc1, then h_q, then acc2.
            while (!done && cycles < TIMEOUT) begin
                @(negedge clk);
                cycles++;
                if (dut.l1_valid) begin
                    if (dut.l1_idx !== n1 || dut.l1_result !== acc1_mem[n1])
                        fail($sformatf("img %0d acc1[%0d] = %0d, expected %0d",
                                       k, n1, dut.l1_result, acc1_mem[n1]));
                    n1++;
                end
                if (dut.h_valid) begin
                    if (dut.h_idx !== nh || dut.h !== h_mem[nh])
                        fail($sformatf("img %0d h[%0d] = %0d, expected %0d",
                                       k, nh, dut.h, h_mem[nh]));
                    nh++;
                end
                if (dut.l2_valid) begin
                    if (dut.l2_idx !== n2 || dut.l2_result !== acc2_mem[n2])
                        fail($sformatf("img %0d acc2[%0d] = %0d, expected %0d",
                                       k, n2, dut.l2_result, acc2_mem[n2]));
                    n2++;
                end
            end

            if (!done)
                fail($sformatf("img %0d: no done after %0d cycles", k, TIMEOUT));
            if (n1 != N_HIDDEN || nh != N_HIDDEN || n2 != N_CLASS)
                fail($sformatf("img %0d: saw %0d acc1, %0d h, %0d acc2", k, n1, nh, n2));
            if (pred !== pred_mem[0][1:0])
                fail($sformatf("img %0d: pred = %0d, expected %0d", k, pred, pred_mem[0]));
            if (cycles != EXPECTED)
                fail($sformatf("img %0d: %0d cycles, predicted %0d", k, cycles, EXPECTED));

            $display("img %0d: pred = %0d (expected %0d), acc1 %0d, h %0d, acc2 %0d checked, %0d cycles",
                     k, pred, pred_mem[0], n1, nh, n2, cycles);
        end

        if (fails == 0)
            $display("ALL TESTS PASSED");
        else
            $display("*** %0d FAIL(s) ***", fails);
        $fflush();      // vvp here can crash on exit and lose unflushed output
        $finish;
    end

endmodule

`default_nettype wire
