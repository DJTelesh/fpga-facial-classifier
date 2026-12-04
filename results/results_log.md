# Results log

One entry per measurement. Newest at the bottom. Never edit an old entry; add a new one.

---

## TODO date (week 2) — Float vs int8 accuracy
- Config: 2304→64→3, ReLU, Adam lr=0.001, best-val epoch kept. Weights sha256: TODO
- Train acc (float): 0.88
- Val acc: float 0.6747, int8 0.6763, prediction agreement 99.20%
- Caveats: val set is 1,245 images, so 0.16% = 2 images. Read as "no measurable loss
  from int8", not "int8 is better". Model overfits (train 0.88 vs val ~0.67).

## 2026-10-22 — MAC unit, directed tests
- Config: hw/rtl/mac_unit.sv, DATA_WIDTH=8, ACC_WIDTH=32. Icarus Verilog 13.0. Commit: TODO
- Result: 5/5 PASS (reset, hold, lb-requires-en, bias load incl. >8-bit bias,
  mixed-sign accumulate, −128 × −127)

## 2026-10-22 — MAC unit vs golden model
- Config: same commit. Vectors from gen_vectors.py, weights sha256: TODO (manifest.txt)
- Input: x_val[0]
- Result: 64/64 layer-1 accumulators bit-exact against infer_int()
- Max |acc1| seen: ~814,000 (contract bound ~54M)

## 2026-10-22 — Layer-1 latency, one MAC (SIMULATED)
- 64 neurons × (1 bias + 2304 MAC + 1 idle) = 147,584 cycles → 2.95 ms at 50 MHz
- Matches feasibility estimate (~338 inf/s at NUM_MACS=1)
- Caveats: testbench-driven, not the real FSM. Layer 1 only. Simulation, not hardware.

## 2026-10-22 — Quartus synthesis, mac_unit standalone
- Config: 5CSEMA5F31C6 (confirmed against chip label), Quartus Prime Lite TODO version,
  Analysis & Synthesis only, top-level = mac_unit. Commit: TODO
- Result: 1 DSP block, 32 registers, 84 pins
- Caveats: pins are an artifact of mac_unit being top-level (every port became a pin).
  Single multiplier, so says nothing yet about DSP packing with many MACs.

## 2026-11-19 — Accuracy vs DATA_WIDTH (golden model)
- Config: arithmetic contract v2, `quantize.py --sweep`. Float weights
  weights/fer3_float.npz (train.py, seed 0, best-val epoch). Per-tensor symmetric weight
  scales, s_h calibrated on the train max. For b < 8 the input is the top b bits of the
  pixel (truncation). ACC_WIDTH 32 for b ≤ 8, 48 above. Commit: 39a0422
- Result:

  | bits | val acc | test acc | val agree | test agree |
  |------|---------|----------|-----------|------------|
  | float| 0.6747  | 0.6851   | —         | —          |
  | 2    | 0.3333  | 0.3333   | 0.3108    | 0.3317     |
  | 3    | 0.5807  | 0.5994   | 0.6916    | 0.6979     |
  | 4    | 0.6498  | 0.6651   | 0.8458    | 0.8550     |
  | 5    | 0.6723  | 0.6827   | 0.9309    | 0.9319     |
  | 6    | 0.6691  | 0.6883   | 0.9663    | 0.9599     |
  | 7    | 0.6715  | 0.6859   | 0.9823    | 0.9888     |
  | 8    | 0.6763  | 0.6859   | 0.9920    | 0.9928     |
  | 12   | 0.6747  | 0.6851   | 1.0000    | 1.0000     |
  | 16   | 0.6747  | 0.6851   | 1.0000    | 1.0000     |

  (agree = same prediction as the float model)
- Reading: accuracy holds down to ~5 bits, drops at 4, and is chance at 2 (predicts one
  class). Agreement with float falls steadily below 16 bits and is the sharper metric.
- Caveats: n = 1,245 (val) / 1,248 (test), so accuracy has ~±1.3 pt standard error; 5–8
  bits cannot be separated from float by accuracy alone. Golden model only: the hardware
  configurations are 8 and 16 bits. One trained model with per-tensor scales; per-channel
  scales would likely move the knee lower. Nothing was tuned on test.

## 2026-11-19 — MAC unit vs golden model, DATA_WIDTH 8 and 16
- Config: hw/rtl/mac_unit.sv identical for both widths (DATA_WIDTH/ACC_WIDTH = 8/32 and
  16/48, set with `iverilog -P` overrides on tb_mac_unit.sv). Icarus Verilog 14.0 (devel),
  OSS CAD Suite 2026-11-19. Vectors: test_vectors/ (int8, weights sha256 f1c6b884…) and
  test_vectors/int16/ (int16, weights sha256 5e3b3d0c…). Commit: 39a0422
- Input: x_val[0:4]
- Result: 256/256 layer-1 accumulators bit-exact against infer_int() at BOTH widths.
  Directed tests 5/5 at both widths.
- Max |acc| over val + test (golden model): int8 acc1 1,388,056, acc2 37,670.
  int16 acc1 357,785,919, acc2 2,514,147,016. The int16 acc2 exceeds int32
  (2,147,483,647) on real data, so ACC_WIDTH 48 is required, not just a worst-case margin.
- Caveats: one MAC lane, layer 1 only, simulation. Not re-synthesized at 16 bits, so DSP
  use at 16 bits is still unmeasured.

## 2026-11-30 — Weight ROM read latency, DATA_WIDTH 8 and 16
- Config: hw/rtl/weight_rom.sv, DEPTH 147,456 (all of W1), INIT_FILE = test_vectors/w1.hex
  (int8, sha256 f851c17d…) and test_vectors/int16/w1.hex (int16, sha256 918d39f5…), set
  with `iverilog -P` override on tb_weight_rom.sv. Icarus Verilog 13.0. Commit: 7cac93c
- Input: addr parked on word 147,455, then addresses 0–3 back to back (one per clock),
  then one idle cycle. Checked on each negedge right after addr changes.
- Result: 6/6 PASS at BOTH widths. Every word appears on data exactly one cycle after its
  address; right after addr changes, data still holds the previous address's word.
  int16 words 0–3: f9a8 f073 e7b7 ea4b (int8: fa f1 e8 ea), matching w1.hex.
- Reading: the FSM must issue a weight address one cycle before the MAC consumes that
  weight (en=1 with w = data).
- Caveats: simulation only, 5 of 147,456 addresses read. M10K inference was checked in
  Quartus only at int8 (39a0422: 1,179,648 block memory bits); int16 not synthesized.


## 2026-12-01 — dense_layer FSM, layer 1 vs golden model and latency (SIMULATED)
- Config: hw/rtl/dense_layer.sv (FSM + one mac_unit + weight_rom for W1, x and b1),
  DATA_WIDTH=8, ACC_WIDTH=32, N_IN 2304, N_OUT 64. ROM files hardcoded to test_vectors/
  (int8): w1.hex sha256 f851c17d…, b1.hex 50fe7a16…, img0_x.hex 8c7ad1e6…,
  img0_acc1.hex 16c4fdde…. tb_dense_layer.sv, Icarus Verilog 13.0. Commit: b8a5c2b
- Input: x_val[0] (img0), one start pulse after reset.
- Result: 64/64 layer-1 accumulators bit-exact against infer_int(), neuroIDX in order
  0–63, one valid pulse per neuron, done asserted.
- Latency: 147,648 cycles from start to done = 64 × 2,307 (1 LOAD_BIAS + 2,304
  ACCUMULATE + 1 STALL + 1 OUTPUT) → 2.95 ms at 50 MHz. The 2026-10-22 testbench-driven
  figure was 147,584; the extra 64 cycles are the one STALL per neuron that covers the
  one-cycle ROM read.
- Check: a copy of dense_layer with the one-cycle mac_en/mac_lb delay removed fails
  0/64, so the test catches the ROM-latency misalignment.
- Caveats: simulation only, int8 only, one image (img0 baked into the x ROM), layer 1
  only, one MAC lane. Not synthesized.


## 2026-12-01 — dense_layer, Quartus full compile
- Config: dense_layer (FSM + 3 ROMs + 1 MAC), NUM_MACS=1, DATA_WIDTH=8, ACC_WIDTH=32, same
  RTL as the simulation entry above plus W_FILE/X_FILE/B_FILE overrides. Device
  5CSEMA5F31C6. Quartus Prime Lite 18.1.0 Build 625. Top-level = dense_layer (standalone,
  not the board top). SDC: hw/quartus/dense_layer.sdc, create_clock -period 20.000
  (50 MHz). Commit: a62a9c6
- Analysis & Synthesis: 1,198,080 block memory bits; 1 DSP block; 43 pins
- Fitter: 148 M10K blocks of 397 (37%); 1 DSP; 119 ALMs; 98 registers
- M10K breakdown (Fitter → RAM Summary): weights 144, input 4
- Bias ROM (64 × 32 = 2,048 bits) NOT inferred as block RAM; built in logic.
- Timing, Slow 1100mV 85C corner: Fmax 74.05 MHz → timing met at 50 MHz
  (critical path ≈ 13.5 ns, slack ≈ 6.5 ns at the target)
- Critical path: from TODO to TODO
- Synthesis time: ~3–4 min
- Reading: 50 MHz is met, so the simulated 147,648 cycles hold on this device:
  2.95 ms per layer-1 pass (~339/s).
- Notes:
  - Block memory bits = W1 1,179,648 + x 18,432; the bias ROM is not in that count.
  - 148 not 116 M10K: blocks are natively 1K × 10 bits, so 8-bit weights use 8 of 10
    bits per block → 147,456 / 1,024 = 144 blocks for weights alone.
  - Unconstrained I/O (2 in, 40 out) = the standalone module's ports; expected.
  - ESTIMATE, not measured: 16-bit weights → 512 × 20 layout → ~288 M10K for weights
    alone (~73% of 397).
- Raw reports: results/2026-12-01_dense_layer_macs1_int8/ (commit f65845a)

## 2026-12-01 — layer_selftest ON HARDWARE (DE1-SoC)
- Config: layer_selftest (dense_layer + golden-result ROM + on-chip checker),
  NUM_MACS=1, DATA_WIDTH=8, ACC_WIDTH=32. Device 5CSEMA5F31C6, Quartus 18.1 Lite.
  Commit: f60c3ee (RTL from cb5b27e; qsf with layer_selftest as top level)
- Pins: copied from DE1_SoC_Computer.qsf (5760 template). SDC: layer_selftest.sdc,
  CLOCK_50, 20 ns.
- Resources: 202 ALMs, 187 registers, 57 pins, 1 DSP. M10K: TODO from fitter report
- Timing: Fmax 72.1 MHz at Slow 1100mV 85C; Unconstrained Clocks = 0. Met at 50 MHz.
- RESULT: PASS. 64/64 layer-1 accumulators bit-exact vs infer_int() on x_val[0]
- Measured on hardware: HEX = 0x0240C0 = 147,648 cycles start->done, counted on chip
  (matches tb_dense_layer and tb_layer_selftest exactly) = 2.95 ms at 50 MHz
- Negative control, on hardware: separate compile with E_FILE = img1_acc1.hex (wrong
  answer key) -> FAIL, 64/64 mismatches (LEDR[9:3] = 1000000). Checker confirmed able
  to fail. That E_FILE override is not in the committed qsf.
- Reading: the wrapper adds 83 ALMs and 89 registers over standalone dense_layer
  (119 / 98), and Fmax drops from 74.05 to 72.1 MHz; still met at 50 MHz.
- Caveats: one image, layer 1 only, int8 only, one MAC lane. No raw reports in the repo
  for this compile yet.

## 2026-12-01 — network (full int8 inference), simulation vs golden model
- Config: hw/rtl/network.sv = image ROM -> dense_layer (2304->64) -> requant -> h RAM
  (ram, 64 x 8) -> dense_layer (64->3) -> argmax. One MAC per layer (two dense_layer
  instances), DATA_WIDTH=8, ACC_WIDTH=32. M1 30446, S1 28 from
  test_vectors/quant_params.svh. Vectors: test_vectors/ (int8, weights sha256
  f1c6b884…), from gen_vectors.py at 2bb478b. tb_network.sv, Icarus Verilog 13.0.
  Commit: 6369a11
- Input: x_val[0:4] (img0–img3), one run per image, reset before each. The testbench
  swaps the image by reloading the image ROM (simulation only).
- Stages checked, every value as it appears, bit-exact vs infer_int():
  acc1 (layer 1 result + neuroIDX) 64/64, h_q (requant output + index) 64/64,
  acc2 (layer 2 result + neuroIDX) 3/3, pred 1/1 — per image. 4 × 132 = 528 values,
  0 mismatches.
- Result: pred img0 2, img1 1, img2 1, img3 0, all matching img{k}_pred.hex.
- Cycles start->done: 147,850 for every image, predicted before running:
  147,648 (layer 1 = 64 × 2,307) + 1 (layer 1's DONE cycle, when layer 2 sees start)
  + 201 (layer 2 = 3 × (1 LOAD_BIAS + 64 ACCUMULATE + 1 STALL + 1 OUTPUT)).
  Counted as in tb_dense_layer: clock edges from the edge that captures start (layer 1
  enters LOAD_BIAS) to the edge that enters layer 2's DONE. At 50 MHz: 2.957 ms per
  inference (~338/s). Layer 2 + handoff is 202 cycles (0.14%).
- Check: two broken copies of network. Argmin instead of argmax: pred wrong on 4/4
  images. h RAM written one address off: acc1 and h_q still pass, first mismatch at
  acc2, so a fault is located to the right stage.
- Caveats: simulation only, int8 only, 4 images. Not synthesized; two dense_layer
  instances means 2 MACs (2 DSPs expected, unmeasured). No board top level yet.

## 2026-12-02 — network_selftest ON HARDWARE (DE1-SoC), full int8 network
- Config: network_selftest = network (2 × dense_layer, requant, h RAM, argmax) + 4-image
  ROM (imgs_x.hex, image k at word k*2304) + golden-class ROM (imgs_pred.hex) + on-chip
  checker. NUM_MACS=1 per layer, DATA_WIDTH=8, ACC_WIDTH=32, M1 30446, S1 28. Device
  5CSEMA5F31C6, Quartus Prime Lite 18.1.0 Build 625. SDC: layer_selftest.sdc (CLOCK_50,
  20 ns). Commit: adbb091 (RTL from dfe6014; qsf with network_selftest as top level and
  SW[9:0] pins)
- Vectors (sha256 of the committed files): w1 f851c17d…, b1 50fe7a16…, w2 9d6e2b0a…,
  b2 32dd5f0a…, imgs_x a2e28de9…, imgs_pred c890e268…, quant_params.svh bbc3a686…
  (int weights sha256 f1c6b884…)
- Input: x_val[0:4], selected with SW[1:0], one KEY1 run per image.
- RESULT: PASS on all 4 images (LEDR1). HEX0 = predicted class, checked for each
  setting: SW 00 → 2, 01 → 1, 10 → 1, 11 → 0, matching imgs_pred.hex (2, 1, 1, 0) and
  the 2026-12-01 network simulation. HEX0 changing with SW also confirms the SW pins.
- Cycles on HEX5–HEX1: TODO (simulation: 0x2418A = 147,850 = 2.957 ms at 50 MHz)
- Resources (Fitter): 252 ALMs, 268 registers, 67 pins, 4 DSP blocks, 155 M10K of 397
  (39%), 1,255,424 block memory bits.
  - M10K: W1 144, image ROM 9 (9,216 × 8), W2 1, h RAM 1. Bias ROMs (b1, b2) and the
    golden-class ROM are built in logic, not M10K.
  - DSP: 1 per MAC (layer 1, layer 2) + 2 for the requant multiply (32-bit acc × M1).
- Timing: Fmax 72.35 MHz at Slow 1100mV 85C. Worst setup slack 6.171 ns (Slow 0C),
  worst hold slack 0.168 ns (Fast corner). Unconstrained clocks 0. Met at 50 MHz.
- Unconstrained I/O: 4 inputs (KEY0, KEY1, SW0, SW1), 44 outputs (LEDR, HEX); expected,
  no I/O delays set.
- Critical Warning 127005 (b2 ROM: design depth 4, file depth 3): the bias ROM address is
  $clog2(3) = 2 bits, so Quartus builds 4 words and zero-fills word 3. Never loaded as a
  bias (only neurons 0–2 are); the generated MIF holds the right b2 values. Expected.
- Compile time: Analysis & Synthesis 4:46, total 5:55.
- Reading: the full network adds 50 ALMs, 81 registers, 3 DSP and 7 M10K over
  layer_selftest (202 / 187 / 1 / 148), and Fmax goes 72.1 → 72.35 MHz (noise): adding
  layer 2 and requant did not lower Fmax. Critical path not identified (the default
  timing report has no path detail).
- Raw reports: results/2026-12-02_network_selftest_int8/
- Caveats: 4 images, int8 only, one MAC per layer. No negative control yet on this
  build (LEDR2 / FAIL not seen lit); the layer_selftest negative control does not cover
  pred. Cycle count not yet recorded from the board.

## 2026-12-02 — 5 V supply for the camera, located on GPIO0 with an oscilloscope
- Goal: power the FPV camera for the video_probe test from the DE1-SoC itself, which
  needs a 5 V pin on the board.
- Problem: could not find documentation saying which header pin carries 5 V.
- Method: probed the GPIO0 header pins with an oscilloscope.
- RESULT: 4.92 V average on GPIO0, the pin six down from the top left of the header.
- Cross-check (from the DE1-SoC user manual's 40-pin header pinout, not measured):
  header pin 11 is VCC5 and pin 12 is GND. Pin 11 is the 6th pin of the odd-numbered
  row, so this matches if pin 1 is the top-left pin as the board was held.
- Caveats: whether the camera was connected during the measurement, and which point
  was used as ground, were not recorded. The neighbouring header pins are 3.3 V FPGA
  I/O, so a 5 V short onto them can damage the FPGA.

## 2026-12-02 — video_vga ON HARDWARE (DE1-SoC): live camera picture on VGA
- Config: video_vga = video_probe (ADV7180 reset, I2C configuration from the Intel UP
  auto-init table, LED/HEX diagnostics) + bt656_rx + frame_writer + frame_ram + vga_out.
  - frame_writer: 320 × 240 grayscale. Luma samples 40–679 of 720, each stored pixel the
    mean of two neighbouring samples. 240 rows centred in the field, offset set from the
    previous field's active-line count (PAL 24, NTSC 0). Both fields write the same rows.
  - frame_ram: 76,800 × 8, written on TD_CLK27, read on CLOCK_50 (no double buffering).
  - vga_out: 640 × 480 at 60 Hz, 25.000 MHz pixel step from CLOCK_50 (no PLL), each
    stored pixel drawn 2 × 2. SW9 = colour bars instead of the camera.
  - Device 5CSEMA5F31C6, Quartus Prime Lite 23.1std.0 Build 991. SDC video_vga.sdc
    (CLOCK_50 20 ns, TD_CLK27 37.037 ns, asynchronous groups). Commit: the one that adds
    this entry.
- Camera: FPV camera, composite into VIDEO IN.
- Simulation (tb_video_vga, generated BT.656 stream, PAL and NTSC, both PASS):
  - Frame buffer writes over 2 fields: 153,600 (2 × 320 × 240).
  - Stored pixels vs expected: 0 of 76,800 mismatched.
  - One full VGA frame checked at every DAC sample (420,001 samples: HS, VS, BLANK_N,
    SYNC_N, R, G, B) against the timing written out in the testbench: 0 mismatches with
    the camera picture, 0 with the colour bars.
  - Negative controls: averaging removed → 76,800 stored-pixel mismatches; HS width 95
    instead of 96 → 525 mismatches per frame (one per line). Both caught.
- RESULT (board): SW9 up shows the colour bars; SW9 down shows the live camera picture
  in grayscale on the VGA monitor.
- Resources (Fitter): 455 ALMs, 677 registers, 108 pins, 76 M10K of 397 (19%),
  614,400 block memory bits, 0 DSP, 0 PLL. The frame buffer was inferred as one
  dual-clock altsyncram.
- Timing: Fmax CLOCK_50 106.56 MHz, TD_CLK27 165.18 MHz (Slow 1100mV 85C). Worst setup
  slack 10.616 ns (CLOCK_50), 30.983 ns (TD_CLK27); worst hold slack 0.133 ns.
  Unconstrained clocks 0.
- Warnings: 31, no critical warnings. Kinds: truncation (10230) and a dangling port comma
  (10238) in the unmodified Intel UP files; pins stuck at a constant (13024: HEX4 blank,
  VGA_SYNC_N = 0, HEX3 segment b, since the thousands digit is only 0–2); 9 unused inputs
  (21074: KEY[3:1], SW[8:3]); undefined read-during-write on the dual-clock frame buffer
  (276027, expected: reads and writes are unsynchronised by design); incomplete I/O
  assignments (15714); LogicLock licence (292013); processor-count notes (18236).
- Compile time: total 1:37 (Fitter 1:21).
- Raw reports: results/2026-12-02_video_vga/
- Caveats: pass/fail by eye, no picture quality measured. Not recorded: video standard
  (PAL/NTSC), camera supply, the HEX readouts and the LED states. Luma is shown as
  received (16–235), so black is dark grey. 640 of 720 samples and 240 of the field's
  lines are shown, with no aspect correction. A displayed frame can mix two fields
  (tearing). The pixel clock is 25.000 MHz, not the standard 25.175 MHz; this monitor
  accepted it.

## 2026-12-02 — video_vga + face box and 48 × 48 tile ON HARDWARE (DE1-SoC)
- Config: video_vga as in the previous entry, plus:
  - frame_writer: also outputs the row and column of each stored pixel.
  - tile_builder (TD_CLK27): the face box, stored pixels rows 24–215 and columns 64–255
    (centre 192 × 192), is reduced to 48 × 48 while the field arrives. Each tile pixel is
    the sum of 4 × 4 stored pixels (8 luma samples × 4 lines), then stretched:
    t = clamp((sum − 256) × 299 / 4096, 0, 255), so luma 16 → 0 and 235 → 255. Written
    to a 2304 × 8 dual-clock tile RAM, address row × 48 + column. A tick toggles after
    each complete tile (not used yet).
  - vga_out: a green frame 2 pixels wide just outside the box (screen x 128–511,
    y 48–431), and the tile drawn 2 × 2 per pixel at screen x 16–111, y 16–111.
  - Quartus Prime Lite 23.1std.0 Build 991. Commit: the one that adds this entry.
- Simulation (tb_video_vga, PAL and NTSC, both PASS):
  - Pattern 0 (every sample different): 153,600 frame-buffer writes, 4,608 tile writes
    and 2 tile ticks over 2 fields. 0 of 76,800 stored pixels and 0 of 2,304 tile pixels
    mismatched. One full VGA frame, every DAC sample including the frame and thumbnail:
    0 mismatches.
  - Pattern 1 (flat over each tile block, luma 1–254): 0 stored and 0 tile mismatches.
    145 tile pixels clamp to 0 and 178 to 255, so both clamps are exercised.
  - Colour-bar frame: 0 mismatches.
  - Negative controls: stretch constant 298 instead of 299 → 1,048 tile mismatches
    (pattern 0); green frame starting 1 pixel late on the left → 388 VGA mismatches (one
    per frame row). Both caught.
- RESULT (board): green face box and tile thumbnail shown over the live camera picture.
  Checked by eye and reported as correct ("perfect"): the thumbnail shows the box
  contents. Brightness stretch and box size accepted as they are.
- Resources (Fitter): 1,045 ALMs, 1,303 registers, 108 pins, 80 M10K of 397 (20%),
  632,832 block memory bits (frame buffer 614,400 + tile 18,432), 1 DSP (the × 299 in
  the stretch). The tile_builder column accumulators (48 × 12 bits) are in registers
  (asynchronous read, not inferred as RAM).
- Timing: Fmax CLOCK_50 108.37 MHz, TD_CLK27 69.81 MHz (Slow 1100mV 85C; it was
  165.18 MHz without tile_builder). Worst setup slack 10.772 ns (CLOCK_50), 22.713 ns
  (TD_CLK27); worst hold slack 0.139 ns. Met at 50 and 27 MHz.
- Warnings: 32, no critical warnings. The same kinds as the previous entry, plus a
  second 276027 (undefined read-during-write) for the dual-clock tile RAM.
- Compile time: total 4:18 (Fitter 4:01).
- Raw reports: results/2026-12-02_video_vga_tile/
- Caveats: pass/fail by eye only. The tile was not compared with Python on real camera
  data. The camera standard (PAL/NTSC) is still not recorded. The box is 9% wider than
  tall on the sensor in PAL (stored-pixel aspect about 1.09), with no correction.

## 2026-12-02 — Design note: clock-domain crossing between the camera and the network
Not a measurement: the design issue met while connecting the network to the video feed
(video_vga.sv, network section), and how it was handled.
- Issue: the design has two unrelated clocks.
  - TD_CLK27 (27 MHz) is generated by the ADV7180 decoder and comes with its data
    (TD_DATA). The video receiver, frame_writer and tile_builder must run on it.
  - CLOCK_50 (50 MHz) is the board's crystal. The network, VGA output and I2C
    configuration run on it.
  - The two have no fixed phase relationship. The 48 × 48 tile is built on TD_CLK27,
    but the network that reads it, and its start signal, are on CLOCK_50.
- Risks:
  - Metastability: a flip-flop on CLOCK_50 that samples a TD_CLK27 signal while it is
    changing can be left between 0 and 1 for a while, and logic using it can see a
    different value on each path.
  - A missed or doubled start.
  - The network reading a tile while the next field is overwriting it.
- Handled by:
  - "Tile ready" event: tile_builder toggles tile_tick once per finished tile, and it
    then holds for a whole field (17–20 ms). A level held that long cannot be missed by
    the other clock; a one-cycle pulse could be.
  - Synchroniser: three flip-flops on CLOCK_50 (tile_tick_1 → tile_tick_2 → tile_tick_3).
    tile_tick_1 may go metastable and is never used directly. tile_tick_2 has had a full
    20 ns cycle to settle. tile_tick_3 is its previous value.
  - New tile = tile_tick_2 != tile_tick_3. This catches both directions of the toggle.
    A first version detected only 0 → 1, which would have run the network on every
    other tile only; it was fixed before any compile.
  - Start: a one-cycle registered pulse, issued only when the network is not running.
    `running` is set together with start and cleared on done. On done, pred is saved
    into cls and cls_valid is set.
  - Pixel data: crosses through a second dual-clock M10K tile RAM (tile_net), written on
    TD_CLK27 by tile_builder and read on CLOCK_50 by the network. Each port's address and
    data stay in that port's own clock domain (x_addr and x_data never cross); the
    memory itself is the crossing. x_data = pixel − 128, the RAM byte with bit 7 flipped.
  - Read during write: avoided by timing, not by logic. The network needs 2.96 ms per
    tile; the next field starts rewriting the tile about 4.4 ms (NTSC) or 7.7 ms (PAL)
    after it was finished.
  - Timing constraints: video_vga.sdc declares both clocks and sets them asynchronous,
    so Quartus does not time paths between them. The synchroniser and the dual-clock RAM
    are what make those paths safe.
  - Other crossings, already present: KEY[0] reset synchronised separately into each
    domain; video_probe's field statistics via the same toggle-and-three-flip-flop
    scheme; the frame buffer and the VGA thumbnail's tile RAM, both dual-clock.
- Status: written; video_vga compiles in Icarus with the network included (declaration
  order fixed). Not yet simulated, compiled in Quartus or run on the board; the result
  (cls) is not yet shown on HEX or VGA.

## 2026-12-03 — video_vga + network: live classification, simulation and Quartus (board not yet run)
- Config: video_vga with the int8 network (2304→64→3, NUM_MACS=1 per layer, DATA_WIDTH 8,
  ACC_WIDTH 32, M1 30446, S1 28) classifying each 48 × 48 tile, once per field.
  - Glue as in the 2026-12-02 design note: second dual-clock tile RAM (tile_net) read
    by the network, x_data = tile byte with bit 7 flipped (pixel − 128), tile-ready
    toggle through three flip-flops into CLOCK_50, one-cycle start only when not
    running, cls/cls_valid saved on done.
  - Display: SW8 up → HEX0 = class (blank until the first result), HEX5–HEX1 blank;
    SW8 down → video_probe readout as before. Face-box frame colour: blue = no result,
    green = 0 smiling, white = 1 neutral, yellow = 2 surprised.
  - Weights: test_vectors/{w1,b1,w2,b2}.hex, quant_params.svh via SEARCH_PATH.
  - Quartus Prime Lite 23.1std.0 Build 991. Commit: the one that adds this entry.
- Simulation 1, tb_video_vga (vga_out with the class inputs), PAL and NTSC: ALL PASS.
  Same checks as before, plus three full VGA frames with cls = 0, 1, 2 (frame green,
  white, yellow) and one with no class (blue): 0 mismatches each.
- Simulation 2, tb_video_classify (new): the whole video_vga top level, with
  validation image IMG drawn into the face box of a generated BT.656 stream (each tile
  pixel → luma 16 + p × 219 / 255 over its 8 samples × 4 lines), 3 fields. Run for
  images 0–3 in PAL and image 0 in NTSC: ALL PASS in all 5.
  - 3 tiles finished, 3 network starts, 3 dones; every run 147,850 cycles from start to
    done (same as tb_network and the board's network_selftest).
  - 0 tile writes while the network was running (the read-during-write timing holds).
  - cls = last pred, cls_valid set, HEX0 shows cls with SW8 up.
  - check_classify.py: the Python golden model (infer_int) on each tile the network
    read (tile RAM dumped at done) gives the same class and the same three layer-2 sums
    (acc2) as the hardware: 15 of 15 runs match exactly.
  - Classes on the aligned tiles: image 0 → 2, 1 → 1, 2 → 1, 3 → 0, the same as the
    images' own golden classes (imgs_pred.hex 2, 1, 1, 0), although the tile is a
    re-sampled copy of the image (stretch can be off by one per pixel). PAL run 0 uses
    the first field, stored with no row offset, so its tile is shifted; it still
    matches Python exactly.
  - Negative control: bit-7 flip removed (x_data = raw pixel), image 3 → 3 of 3 runs
    FAIL in check_classify.py (acc2 differs; class differs in 1 of 3). Comparing acc2
    rather than only the class is what catches all 3.
  - The simulator (vvp) segfaults on exit when run as a background job (exit code 139),
    after all results are written; the testbench flushes its output before $finish.
- Weight ROM contents: the four generated init files in hw/quartus/db (w1 147,456 × 8,
  b1 64 × 32, w2 192 × 8, b2 3 × 32) were compared word by word with test_vectors/*.hex:
  all match.
- Resources (Fitter): 1,252 ALMs, 1,542 registers, 108 pins, 230 M10K of 397 (58%),
  1,832,960 block memory bits, 5 DSP blocks.
- Timing: Fmax CLOCK_50 71.77 MHz, TD_CLK27 62.5 MHz (Slow 1100mV 85C). Worst setup
  slack 6.066 ns (CLOCK_50), 21.038 ns (TD_CLK27); worst hold slack 0.141 ns. Met.
  network_selftest alone: 72.35 MHz.
- Warnings: 51 (46 synthesis, 3 fitter, 1 assembler, 1 timing; Quartus counts
  per-pin sub-warnings). 1 critical: 127005, the b2 ROM depth (3 vs 4), the same as
  network_selftest. Others: 10030 × 12 (the 4 weight ROMs have no write port, 3 per
  ROM; network_selftest has 18 for its 6 ROMs); 10230 truncations in the Intel UP files
  (3) and in dense_layer/requant (7, the same as network_selftest); 276027 × 3 (three
  dual-clock RAMs); 21074 (8 unused inputs: KEY[3:1], SW[7:3]); pins stuck at a
  constant (HEX4 blank, VGA_SYNC_N); 10238, 15714, 18236, 292013 as before.
- Compile time: total 7:57 (Analysis & Synthesis 3:46, Fitter 4:01).
- Raw reports: results/2026-12-03_video_classify/
- Caveats: simulation only, board not yet run. 4 validation images. Accuracy on the
  live camera is not measured here; the model's FER validation accuracy is 0.676
  (int8). The camera standard (PAL/NTSC) is still not recorded.

## 2026-12-03 — Alignment sensitivity of the network, and face guides on VGA (board not yet run with the guides)
- Why: on the board, live classification (entry above) was "kinda working but pretty
  bad at detecting" (first impression, nothing measured yet). Question: does the face
  have to sit in a particular place in the box?
- Experiment (software): int8 golden model (infer_int) on the FER validation set,
  1,245 images (415 per class, chance 0.333). Each image shifted by s tile pixels (the
  edge row/column repeated into the gap), or scaled about its centre (bilinear; cropped
  to 48 × 48 when larger, padded with the image's mean when smaller).

  | Change | Accuracy |
  |---|---|
  | none | 0.676 |
  | shift 2 px (4 % of the tile) | down 0.610, up 0.614, right 0.611, left 0.624 |
  | shift 4 px (8 %) | down 0.516, up 0.545, right 0.498, left 0.520 |
  | shift 6 px (12 %) | down 0.455, up 0.480, right 0.446, left 0.441 |
  | shift 8 px (17 %) | down 0.394, up 0.411, right 0.414, left 0.404 |
  | scale 0.8 / 0.9 / 1.1 / 1.25 | 0.541 / 0.617 / 0.647 / 0.595 |

  - One tile pixel is 8 × 8 screen pixels on the VGA face box, so a face 32 screen
    pixels off loses about 15 points and 64 pixels is close to chance. A face 10–20 %
    too small costs 6–14 points; 10 % too large costs 3.
  - Cause: the first (dense) layer ties each weight to one pixel position, and FER-2013
    faces are cropped and aligned, so the network never learned to handle a face that
    moves. Alignment, not the hardware (which matches the golden model exactly), is the
    first thing to fix on the live camera.
- Average training face (mean of the 9,513 training images, tile coordinates): eye row
  17 (darkest row, columns 14–33), eyes at columns 15 and 32 (darkest points of that
  row); mouth row 38 (per class: smiling 36, neutral 38, surprised 39), darker than the
  cheeks over columns 17–30.
- Change: vga_out draws magenta guides inside the face box at those positions: a cross
  on each eye (centres screen x 251.5 and 387.5, y 187.5; arms 16 long, 2 thick) and a
  mouth bar (y 355–356, x 264–375) with 2-wide end ticks (y 350–361). Positions are
  parameters in tile pixels (EYE_ROW, EYE_COL_L/R, MOUTH_ROW, MOUTH_COL0/1). Drawn on
  the VGA output only: the tile the network reads is built from the video and never
  contains them. SW7 up hides them.
- Simulation:
  - tb_video_vga, PAL and NTSC: ALL PASS. The expected guide pixels are written as
    literal screen coordinates in the testbench. 384 guide pixels per frame and 0
    mismatches in the four camera-view frames with guides on (no class, classes 0–2);
    a new frame with guides off: 0 guide pixels, 0 mismatches; colour bars: no guides
    drawn, 0 mismatches.
  - Negative control: vga_out with EYE_ROW = 18 (crosses one tile pixel low): 176
    mismatching pixels in each of the 4 guides-on frames → FAIL; the guides-off and
    colour-bar frames still pass.
  - tb_video_classify (PAL, image 0, guides on) + check_classify.py: ALL PASS, 3 of 3
    runs match the golden model exactly, same acc2 as before the change.
- Quartus Prime Lite 23.1std.0: 1,270 ALMs (+18), 1,541 registers, 108 pins, 230 M10K
  (58 %), 5 DSP blocks. Fmax (Slow 1100mV 85C) CLOCK_50 72.12 MHz, TD_CLK27 68.11 MHz;
  worst setup slack 6.135 ns (CLOCK_50), 22.355 ns (TD_CLK27); worst hold slack
  0.122 ns. Met. Warnings: 50, the same as before except 21074 now lists 7 unused inputs
  (SW[7] is now used); 1 critical, 127005 (b2), as before. Compile 7:27 (Analysis &
  Synthesis 3:26, Fitter 3:52).
- Raw reports: results/2026-12-03_face_guides/
- Caveats: the guides mark the average face, so one person's eyes and mouth will not
  all line up at once. The box's PAL aspect (about 9 % wider than tall in the camera
  picture) is not corrected. The shift/scale experiment was run from a scratch script
  that is not in the repo. Board not yet run with the guides; live accuracy not
  measured.

## 2026-12-03 — Live classification ON HARDWARE: mostly "neutral"; diagnosis and planned fix
- Board observation (qualitative, nothing counted yet): with a face in the box, video_vga
  mostly shows class 1 (neutral); smiling and surprised are rarely shown, including with
  the face guides (entry above). Camera standard (PAL/NTSC) still not recorded.
- The hardware is not the cause: in simulation the network on the tile matches the
  Python golden model exactly (15 of 15 runs, then 3 of 3 after the guides change),
  including all three layer-2 sums.
- Experiment (software): int8 golden model (infer_int) on the FER validation set (1,245
  images, 415 per class) with camera-like changes, and on generated tiles with no face
  (2,000 each, seed 0). "Predicted" is the share of each class the network outputs
  (smiling / neutral / surprised).

  | Input | Accuracy | Predicted (smil / neut / surp) |
  |---|---|---|
  | validation, aligned | 0.676 | 0.31 / 0.36 / 0.33 |
  | shifted 8 tile px down (edge rows repeated) | 0.394 | 0.34 / 0.53 / 0.13 |
  | shifted 8 tile px right | 0.414 | 0.42 / 0.47 / 0.11 |
  | brightness −50 | 0.637 | 0.32 / 0.42 / 0.26 |
  | brightness −25 | 0.663 | 0.33 / 0.38 / 0.29 |
  | brightness +25 | 0.673 | 0.30 / 0.34 / 0.36 |
  | brightness +50 | 0.650 | 0.27 / 0.32 / 0.41 |
  | contrast × 0.7 (about each image's mean) | 0.671 | 0.32 / 0.34 / 0.34 |
  | contrast × 0.5 | 0.676 | 0.32 / 0.33 / 0.35 |
  | contrast × 0.3 | 0.656 | 0.33 / 0.32 / 0.36 |
  | no face: uniform noise 0–255 | – | 0.51 / 0.31 / 0.18 |
  | no face: smooth blobs (noise, Gaussian blur 3) | – | 0.55 / 0.31 / 0.14 |
  | no face: smooth blobs (blur 8) | – | 0.45 / 0.45 / 0.10 |
  | no face: brightness gradients | – | 0.36 / 0.52 / 0.12 |
  | no face: flat grey 0, 40, 80, 128 | – | smiling (all four) |
  | no face: flat grey 170, 210, 255 | – | surprised (all three) |

  Blobs: rescaled to a random spread (std 10–60) and level (mean 60–200). Gradients:
  linear ramps at a random angle, 0.5–4 levels per pixel, mean 60–200, clipped to 0–255.
  Confusion on the aligned validation set (rows true, columns predicted, smiling /
  neutral / surprised): smiling 268 / 103 / 44, neutral 82 / 267 / 66, surprised
  35 / 73 / 307.
- Findings:
  - Neutral is the network's fallback for a face whose features are not where it
    learned them. Shifted 8 tile pixels, neutral rises to 0.47–0.53 of the outputs and
    surprised falls to 0.11–0.13: surprised depends on a dark open mouth at one
    position (row 38 of the average face), so it is the first class lost. A darker
    picture also pushes toward neutral (0.42 at −50).
  - Contrast barely matters (0.656 at × 0.3), so a washed-out camera picture is not the
    main problem.
  - An empty box is not read as neutral: flat grey gives smiling (≤ 128) or surprised
    (≥ 170), noise and blobs mostly smiling. With no face the output is arbitrary; the
    network has no "no face" answer.
  - Likely cause on the board: the face's position and size in the tile (with the
    alignment loss in the 2026-12-03 alignment entry), and possibly lighting. Not
    confirmed: the board's tile has not been captured or photographed yet.
- Planned fix (chosen): retrain the same 2304→64→3 network on the same FER images plus
  shifted copies of them (random translation of a few tile pixels, also small scale
  and brightness changes), so it learns that a face slightly off-position is the same
  expression. This is data augmentation, the standard way to give a network tolerance
  it does not have by construction (a dense layer has no translation invariance). It
  costs nothing in hardware: the network is unchanged and only the weight files
  (test_vectors/w1, b1, w2, b2) change. To measure: validation accuracy aligned and
  shifted (same tests as above), against 0.676 aligned / about 0.40 at 8 px now.
- Option considered, not decided: a fourth class "no face". Hardware: layer 2 N_OUT 3 →
  4 (w2 256 weights, b2 4 entries, which also removes the 127005 critical warning),
  pred already 2 bits, a frame colour for class 3, about 70 more cycles per run.
  Training data is the hard part (FER-2013 has no non-face images): generated tiles
  as above, FER faces shifted far off-centre or cut off, or tiles captured from this
  camera with nothing in the box (needs a capture path off the board for training;
  not part of the runtime pipeline). It would fix the arbitrary output on an empty box,
  not the neutral bias on a real face.
- Caveats: the board observation is a first impression, not a count. The experiment
  was run from a scratch script that is not in the repo.

## 2026-12-03 — Retrained on shifted copies of the images (data augmentation): fer3_aug (software; the board still runs fer3)
- Config: the same network (2304→64→3), data split, seed 0, Adam lr 0.001, batch 64.
  New `train.py --augment`: every batch is replaced by a random new copy of each image,
  shifted up to ±6 pixels on each axis (uniform, sub-pixel, bilinear), zoomed 0.85–1.15,
  mirrored left-right half the time, brightness ±40 levels; gaps at the edges are filled
  by repeating the border pixels (torch affine_grid + grid_sample, padding "border").
  200 epochs; the epoch with the best clean validation accuracy is kept (epoch 192).
  `--name` in train.py and quantize.py: the new model is weights/fer3_aug_float.npz and
  weights/fer3_aug_int8.npz; the fer3 files are untouched.
  `python sw/python/train.py --augment --epochs 200 --name fer3_aug`, then
  `python sw/python/quantize.py --name fer3_aug`.
- New script sw/python/robustness.py: the shift / zoom / brightness / contrast /
  no-face tests of the two entries above, for any number of models side by side
  (validation set only). `python sw/python/robustness.py fer3 fer3_aug`
- Checks: train.py without --augment still gives weights/fer3_float.npz exactly (all
  arrays equal). robustness.py reproduces every fer3 number in the two entries above.
  The final fer3_aug equals the trial run of the same setting.
- Settings tried (int8, validation only; quantized with quantize() directly, so the test
  set was not looked at while choosing):

  | Setting | aligned | shift 2 | shift 4 | shift 6 | shift 8 (mean of 4 directions) |
  |---|---|---|---|---|---|
  | fer3 (no augmentation) | 0.676 | 0.615 | 0.520 | 0.455 | 0.406 |
  | ±4 px, zoom ±10 %, ±30, 60 epochs | 0.696 | 0.675 | 0.634 | 0.546 | 0.441 |
  | same, 120 epochs | 0.697 | 0.689 | 0.650 | 0.565 | 0.459 |
  | same, 200 epochs | 0.714 | 0.695 | 0.651 | 0.564 | 0.459 |
  | ±6 px, zoom ±10 %, ±30, 120 epochs | 0.676 | 0.671 | 0.655 | 0.604 | 0.500 |
  | ±6 px, zoom ±15 %, ±40, 200 epochs (chosen) | 0.688 | 0.674 | 0.656 | 0.605 | 0.523 |

  Chosen for the camera: the wider setting gives up 2.6 points on perfectly aligned faces
  against ±4 px / 200 epochs, but holds up much better 6–8 pixels off (0.605 / 0.523 vs
  0.564 / 0.459) and keeps surprised at 0.27 of the outputs 8 pixels down (0.16 with
  ±4 px, 0.13 for fer3). The camera never lines a face up as exactly as FER-2013.
- Results, fer3 → fer3_aug (int8, robustness.py; output shares smil / neut / surp):
  - Aligned 0.676 → 0.688. Confusion fer3_aug (rows true): smiling 265 / 95 / 55,
    neutral 73 / 270 / 72, surprised 30 / 63 / 322.
  - Shift, mean of 4 directions: 2 px 0.615 → 0.674, 4 px 0.520 → 0.656, 6 px
    0.455 → 0.605, 8 px 0.406 → 0.523. Per direction at 4 px: 0.638–0.668 (fer3
    0.498–0.545).
  - The neutral fallback is gone: shifted faces keep about a third per class (4 px
    down 0.29 / 0.36 / 0.36, fer3 0.24 / 0.49 / 0.27; 8 px down 0.42 / 0.31 / 0.27,
    fer3 0.34 / 0.53 / 0.13).
  - Zoom 0.8 / 0.9 / 1.1 / 1.25: 0.586 / 0.643 / 0.667 / 0.619 (fer3 0.541 / 0.617 /
    0.647 / 0.595).
  - Brightness −50 / −25 / +25 / +50: 0.648 / 0.681 / 0.671 / 0.657 (fer3 0.637 /
    0.663 / 0.673 / 0.650). Still leans neutral when dark (0.47 at −50).
  - Worse at low contrast, which was not augmented: × 0.7 / 0.5 / 0.3 → 0.680 / 0.663 /
    0.620 (fer3 0.671 / 0.676 / 0.656); at × 0.3 neutral 0.41.
  - No face: still arbitrary, differently: flat grey 0–80 → neutral, 128 → smiling,
    170–255 → surprised; noise 0.73 / 0.18 / 0.09; blobs (blur 8) 0.31 / 0.56 / 0.13;
    gradients 0.20 / 0.68 / 0.12.
- Overfitting: fer3's kept epoch (13) has train 0.895 / val 0.675 (0.93 train by epoch
  19); fer3_aug's kept epoch (192) has train 0.690 (clean images) / val 0.687, so the
  gap is gone. With 64 hidden neurons the network may now be limited by its size.
- Test set (quantize.py, run once on the final model): fer3_aug int8 0.6915 (float
  0.6955); fer3 int8 0.6859 (float 0.6851). Int vs float agreement 0.989 (val).
- Quantization of fer3_aug (DATA_WIDTH 8): requantize (acc1 × 21048) >> 27 (fer3:
  30446, 28); b1_q [−44,844, 19,982], b2_q [−477, 357]; worst-case accumulator layer 1
  54,231,040 (27 bits), layer 2 17,809,472 (26 bits), within ACC_WIDTH 32. sha256 (int
  data) 5b6397a35f135fde0f91cff2e9447b764efe5d0af641912e8589ef5da631d62d.
- Hardware: unchanged so far. Running fer3_aug on the board means new
  test_vectors/{w1,b1,w2,b2}.hex and quant_params.svh (M1, S1) from gen_vectors.py,
  re-running the testbenches and recompiling; same network, so the same latency and
  resources.
- Caveats: the setting was chosen on the validation set from 5 tries; differences of
  1–2 points between them are within noise (1,245 images, standard error about 1.3
  points), and keeping the best of 200 epochs makes the validation numbers slightly
  optimistic. The test numbers are the unbiased ones. Software only; not run on the
  board yet.

## 2026-12-03 — Contrast added to the augmentation; fer3_aug retrained (replaces the earlier fer3_aug; the board still runs fer3)
- Why: fer3_aug (entry above) lost 3.6 points at contrast × 0.3 (0.656 → 0.620) and
  leaned neutral there (0.41 of outputs): contrast was not one of its random changes.
- Change: augment() in train.py now also sets each copy's contrast, × c about the
  image's own mean with c uniform 0.4–1.2, after the shift / zoom / mirror and before
  the brightness change. Everything else as before (±6 px, zoom ±15 %, mirror, ±40,
  200 epochs, seed 0). `python sw/python/train.py --augment --epochs 200 --name
  fer3_aug` now gives this model; it replaces the earlier fer3_aug (sha256 5b6397a3…,
  never committed).
- Contrast ranges tried (int8, validation, seed 0):

  | Contrast range | aligned | × 0.7 | × 0.5 | × 0.3 | shift 4 / 8 (mean) |
  |---|---|---|---|---|---|
  | fer3 (no augmentation) | 0.676 | 0.671 | 0.676 | 0.656 | 0.520 / 0.406 |
  | none (earlier fer3_aug) | 0.688 | 0.680 | 0.663 | 0.620 | 0.656 / 0.523 |
  | 0.6–1.2 | 0.695 | 0.692 | 0.674 | 0.644 | 0.660 / 0.507 |
  | 0.4–1.2 (chosen) | 0.686 | 0.679 | 0.672 | 0.651 | 0.648 / 0.515 |
  | 0.3–1.3 | 0.671 | 0.679 | 0.665 | 0.639 | 0.655 / 0.509 |

- Seed check (is the contrast gain real?): both settings trained with seeds 0, 1, 2
  (seed changed in a scratch copy of train.py only; the repo script stays at 0):

  | Mean of 3 seeds (each seed) | no contrast | contrast 0.4–1.2 | change |
  |---|---|---|---|
  | contrast × 0.3 | 0.608 (0.620, 0.611, 0.594) | 0.648 (0.651, 0.636, 0.656) | +4.0 |
  | neutral share at × 0.3 | 0.41, 0.42, 0.50 | 0.29, 0.37, 0.31 | |
  | contrast × 0.5 | 0.661 | 0.671 | +1.0 |
  | brightness −50 | 0.647 | 0.662 | +1.5 |
  | aligned | 0.687 | 0.681 | −0.6 |
  | shift 4 / 8 px (mean) | 0.657 / 0.516 | 0.649 / 0.506 | −0.8 / −1.0 |
  | zoom × 0.8 | 0.574 | 0.555 | −1.9 |

  - Every contrast-trained run beats every run without it at × 0.3, so the gain is
    real; the cost is about 1 point on the other tests.
  - Run-to-run spread from the seed alone: aligned up to 0.8 points, shift 8 px up to
    2.2, zoom × 0.8 and contrast × 0.3 up to 2.6. Differences of 1–2 points between
    single training runs (including the settings tables in this entry and the one
    above) are not meaningful.
- Final fer3_aug (kept epoch 176: train 0.687 on clean images, val 0.681), fer3 →
  fer3_aug, int8, robustness.py:
  - Aligned 0.676 → 0.686. Shift, mean of 4 directions: 2 px 0.615 → 0.671, 4 px
    0.520 → 0.648, 6 px 0.455 → 0.605, 8 px 0.406 → 0.515.
  - Zoom 0.8 / 0.9 / 1.1 / 1.25: 0.541 / 0.617 / 0.647 / 0.595 → 0.572 / 0.643 /
    0.667 / 0.627.
  - Brightness −50 / −25 / +25 / +50: 0.637 / 0.663 / 0.673 / 0.650 → 0.660 / 0.676 /
    0.668 / 0.637.
  - Contrast × 0.7 / 0.5 / 0.3: 0.671 / 0.676 / 0.656 → 0.679 / 0.672 / 0.651.
  - No neutral fallback: neutral is 0.23–0.37 of the outputs on shifted faces (fer3 up
    to 0.56) and 0.29 at contrast × 0.3. The model leans toward smiling instead:
    aligned output shares 0.37 / 0.29 / 0.34 (smil / neut / surp). Confusion (rows
    true): smiling 302 / 65 / 48, neutral 107 / 240 / 68, surprised 46 / 57 / 312.
    Recall smiling 0.73 (fer3 0.65), neutral 0.58 (0.64), surprised 0.75 (0.74).
  - No face: still arbitrary: flat grey 0–80 → neutral, 128–255 → smiling; noise
    0.73 / 0.12 / 0.15; gradients 0.36 / 0.53 / 0.11.
- Test set (quantize.py, once on this model): int8 0.6955 (float 0.6931); fer3 int8
  0.6859; the earlier fer3_aug 0.6915.
- Quantization (DATA_WIDTH 8): requantize (acc1 × 16570) >> 27; b1_q [−43,313, 6,388],
  b2_q [−100, 157]; worst-case accumulators as before (27 and 26 bits, ACC_WIDTH 32);
  int/float agreement 0.990 (val). sha256 (int data)
  1ccffa898373284a9eb263cfae6a2588a8402247d05b984e97a9805880e1e329.
- Hardware: unchanged so far (see the entry above for what switching involves).
- Caveats: the contrast test uses the same change as the training (about each image's
  mean), so it measures what the training aimed at; whether the camera's picture is
  low in contrast has not been measured. The range was chosen on validation; test run
  once. Software only; not run on the board yet.

## 2026-12-03 — Neutral-score offset, and the MLP vs small CNN front ends (software, float; design exploration)
- Why: fer3_aug recognises neutral only 58 % of the time (smiling 73 %, surprised 75 %).
- 1. Offset on the neutral score (int8, validation; added to acc2 of class 1, which in
  hardware is a change to b2 only):

  | Model, neutral offset | overall | recall smil / neut / surp |
  |---|---|---|
  | fer3_aug, 0 | 0.686 | 0.728 / 0.578 / 0.752 |
  | fer3_aug, +250 | 0.676 | 0.682 / 0.610 / 0.737 |
  | fer3_aug, +500 | 0.670 | 0.643 / 0.639 / 0.728 |
  | fer3_aug, +750 | 0.671 | 0.607 / 0.696 / 0.708 |
  | fer3_aug, +1000 | 0.666 | 0.576 / 0.742 / 0.680 |
  | fer3_aug, +1500 | 0.655 | 0.518 / 0.812 / 0.636 |
  | fer3, 0 / +500 / +1000 | 0.676 / 0.676 / 0.667 | 0.646 / 0.643 / 0.740; 0.631 / 0.675 / 0.723; 0.605 / 0.696 / 0.701 |

  The offset moves recall from smiling to neutral; it does not add accuracy (balanced at
  about +500, overall 0.670). The MLP's overall 0.67–0.69 is the limit.
- 2. Network comparison. All trained the same way: the train.py augmentation (±6 px,
  zoom ±15 %, mirror, contrast 0.4–1.2, brightness ±40), Adam lr 0.001, batch 64, 200
  epochs, seed 0, best epoch on clean validation. Float, validation set only (test not
  used). 3 × 3 convolutions with zero padding (= pixel 128) and ReLU, max-pooling.
  - mlp64: 2304 → 64 → 3 (the current network; this row reproduces the fer3_aug float
    model exactly: val 0.6811, epoch 176)
  - mlp128: 2304 → 128 → 3
  - cnnA: conv 8 filters → pool 4 × 4 → 8 × 12 × 12 = 1152 → 64 → 3
  - cnnB: conv 8 → pool 2 → conv 16 → pool 2 → 16 × 12 × 12 = 2304 → 64 → 3
  - cnnC: conv 8 → pool 2 → conv 16 → pool 2 → conv 32 → pool 2 → 32 × 6 × 6 = 1152 →
    64 → 3

  | | mlp64 | mlp128 | cnnA | cnnB | cnnC |
  |---|---|---|---|---|---|
  | validation accuracy | 0.681 | 0.683 | 0.782 | 0.829 | 0.853 |
  | train (clean images) | 0.687 | 0.694 | 0.802 | 0.874 | 0.891 |
  | recall smiling | 0.718 | 0.694 | 0.759 | 0.822 | 0.851 |
  | recall neutral | 0.571 | 0.619 | 0.754 | 0.824 | 0.836 |
  | recall surprised | 0.754 | 0.735 | 0.831 | 0.841 | 0.872 |
  | shift 4 px (mean of 4) | 0.649 | 0.656 | 0.752 | 0.812 | 0.836 |
  | shift 8 px (mean of 4) | 0.514 | 0.502 | 0.642 | 0.751 | 0.793 |
  | zoom × 0.8 | 0.572 | 0.553 | 0.681 | 0.699 | 0.780 |
  | contrast × 0.3 | 0.655 | 0.667 | 0.730 | 0.794 | 0.835 |
  | brightness −50 | 0.665 | 0.667 | 0.760 | 0.806 | 0.833 |
  | MACs per image | 147,648 | 295,296 | 239,808 | 977,088 | 1,566,912 |
  | weights (int8: × 8 bits) | 147,648 | 295,296 | 73,992 | 148,872 | 79,752 |
  | best epoch / training time | 176 / 61 s | 150 / 76 s | 178 / 168 s | 171 / 255 s | 154 / 322 s |

- Hardware estimate (not built). Time per image at 50 MHz, one MAC per cycle per unit,
  ideal (the current network measures 147,850 cycles for 147,648 MACs):

  | | mlp64 | mlp128 | cnnA | cnnB | cnnC |
  |---|---|---|---|---|---|
  | NUM_MACS = 1 | 2.96 ms (measured) | 5.9 ms | 4.8 ms | 19.5 ms | 31.3 ms |
  | NUM_MACS = 4 | 0.74 ms | 1.5 ms | 1.2 ms | 4.9 ms | 7.8 ms |

  - Budget: one result per field, 16.7 ms (NTSC) or 20 ms (PAL). cnnA fits at
    NUM_MACS = 1; cnnB needs 2 (NTSC); cnnC needs 2 (both).
  - The first layer reads the tile RAM, which the next field starts rewriting 4.4 ms
    (NTSC) / 7.7 ms (PAL) after the tile is finished (2026-12-02 design note). The first
    conv of every CNN here is 165,888 MACs (3.3 ms at NUM_MACS = 1), inside that window;
    double-buffering the tile (2 × 2,304 bytes) would remove the limit.
  - Weight memory: cnnA and cnnC need about half of today's 1.18 Mbit, cnnB the same;
    mlp128 doubles it (2.36 Mbit; the design uses 1.83 Mbit of 4.07 Mbit today).
    Feature maps are small (cnnC: 4,608 + 2,304 + 1,152 bytes).
  - New RTL for a conv front end: a conv_layer (3 × 3 window over a channel-major
    feature RAM, zero padding, C_in × 9 MACs per output, bias, ReLU, requantize) and
    max-pooling. Requantize and ReLU never change which value is largest, so pooling can
    take the max of the raw sums and requantize once per pooled output, with no buffer
    for the conv outputs. The Python golden model (infer_int, quantize.py) and the
    arithmetic contract need the same layers. One conv_layer with C_in / C_out / pool
    parameters covers all three CNNs; the dense part stays, with N_IN 1152 or 2304.
- Findings:
  - A wider dense layer does not help (mlp128 +0.2 points): the limit is how the
    network looks at the image, not its size.
  - A conv front end adds 10 (cnnA), 15 (cnnB) and 17 (cnnC) points, against a
    run-to-run training noise of up to 2.6 points. Neutral recall rises from 0.57 to
    0.75 / 0.82 / 0.84 with smiling and surprised also up, so all three classes end up
    balanced.
  - The CNNs are much less sensitive to position, size, contrast and brightness: cnnC
    keeps 0.79 at an 8-pixel shift, where the MLP has 0.51.
  - cnnC is the most accurate and has fewer weights than cnnB, but the most MACs; it is
    the case where NUM_MACS > 1 is needed for real time.
- Caveats: float models, one seed each, best epoch chosen on the validation set that is
  reported. Int8 quantization of the conv layers is not checked yet. Run from a scratch
  script (not in the repo). A CNN front end changes the proposal's fixed 2304 → 64 → 3
  network: decision pending.

## 2026-12-03 — CNN-C trained and quantized to int8: golden model for the CNN demo (software, phase 1)
- Goal (decided): put CNN-C on the board next to the current network, with a switch to
  flip between them for a demo. This entry is the software half: training, int8
  quantization and the bit-exact integer model the hardware will be checked against.
- Training: `python sw/python/train.py --arch cnnC --augment --epochs 200 --name
  fer3_cnnc` (new --arch option; the default MLP run still gives weights/fer3_float.npz
  exactly, checked again). Same augmentation and settings as fer3_aug. Kept epoch 154:
  train 0.891 (clean images), val 0.853 — identical to the cnnC run of the comparison
  entry above (all weights equal).
- Quantization: new sw/python/quantize_cnn.py (`--name fer3_cnnc`) →
  weights/fer3_cnnc_int8.npz. Same rules as the MLP (arithmetic_contract.md, DATA_WIDTH
  8): per-tensor symmetric int8 weights, 32-bit biases in the accumulator scale, each
  layer's output scale from the largest post-ReLU value on the training set, requantize
  (acc × M) >> S then clip to 0..127. Pipeline: a0 = pixel − 128; three times conv 3 × 3
  (zero padding) → 2 × 2 max-pool of the raw sums → requantize; fc1 (1152 → 64, input
  channel-major c·36 + y·6 + x) → requantize; fc2 (64 → 3) → argmax, ties to the lowest
  index.

  | Layer | weights | requantize | bias range | worst-case accumulator |
  |---|---|---|---|---|
  | conv1 1 → 8 | 72 | (acc × 16406) >> 23 | −8,034 … 1,983 | 26 bits |
  | conv2 8 → 16 | 1,152 | (acc × 29943) >> 23 | −1,159 … 1,287 | 26 bits |
  | conv3 16 → 32 | 4,608 | (acc × 24101) >> 22 | −581 … 1,125 | 26 bits |
  | fc1 1152 → 64 | 73,728 | (acc × 22756) >> 23 | −193 … 987 | 27 bits |
  | fc2 64 → 3 | 192 | – | −369 … 174 | 26 bits |

  79,752 weights in all (fer3: 147,648). All within ACC_WIDTH 32. sha256 (int data)
  b3d39b8ea14d86aed846f09c9c6ea31fff0f2b78a26e02b198b092f16e209efe.
- Checks of the golden model (infer_int_cnn), on all 1,245 validation images:
  - An independent integer implementation (torch conv2d / max_pool2d on float64
    tensors holding integers, written separately) gives exactly the same pooled sums
    and outputs at every conv layer, the same fc1 sums, h and class scores.
  - Max-pooling the raw sums then requantizing gives exactly the same outputs as
    requantizing every conv output then pooling (the shortcut the hardware will use).
  - The numpy float model agrees with the torch model on every image (val 0.8530 both).
- Float vs int8: val 0.8530 → 0.8490, test 0.8646 → 0.8670; float and int8 agree on
  0.990 (val) / 0.992 (test) of images. Largest sums seen are far below the bounds
  (val: conv1 62,633 after pooling, fc1 48,446, class scores 19,917).
- Robustness, int8 (robustness.py fer3 fer3_aug fer3_cnnc; fer3 → fer3_aug → fer3_cnnc):
  - Aligned 0.676 → 0.686 → 0.849. Recall smiling / neutral / surprised: 0.65 / 0.64 /
    0.74 → 0.73 / 0.58 / 0.75 → 0.85 / 0.83 / 0.87. Confusion fer3_cnnc (rows true):
    smiling 353 / 44 / 18, neutral 46 / 345 / 24, surprised 24 / 32 / 359.
  - Shift, mean of 4 directions: 2 px 0.615 → 0.671 → 0.842; 4 px 0.520 → 0.648 →
    0.834; 6 px 0.455 → 0.605 → 0.819; 8 px 0.406 → 0.515 → 0.792. Output shares stay
    about a third per class at every shift.
  - Zoom 0.8 / 0.9 / 1.1 / 1.25: fer3_cnnc 0.775 / 0.836 / 0.849 / 0.816.
  - Brightness −50 / −25 / +25 / +50: 0.833 / 0.843 / 0.847 / 0.847. Contrast × 0.7 /
    0.5 / 0.3: 0.852 / 0.845 / 0.831.
  - No face: still arbitrary (no "no face" class): uniform noise → neutral 0.95, smooth
    blobs (blur 3) → smiling 0.93, flat grey 0–80 and 255 → smiling, 128–210 →
    surprised.
  - Test set: fer3 int8 0.6859, fer3_aug 0.6955, fer3_cnnc 0.8670.
- Not done yet (phase 2): test vectors and weight files for the hardware
  (gen_vectors), the arithmetic contract section for conv / pool, the conv_layer RTL,
  the CNN top level, the switch in video_vga, simulation, Quartus, board.
- Caveats: validation picked the best epoch; the test set was run once per model.
  Software only.

## 2026-12-03 — Phase 2 prep: CNN-C test vectors and contract section; both networks fit on the FPGA; the board's MLP switched to fer3_aug
- Decisions for phase 2 (CNN-C next to the MLP, SW6 flips between them for a demo):
  - The user writes conv_layer.sv and cnn.sv; Claude reviews them and prepares
    vectors, contract and test support.
  - The "no CNN" side is fer3_aug (trained like the CNN, so the demo differs only by
    the conv layers), provided both networks fit on the FPGA at the same time.
- Test vectors:
  - gen_vectors.py --name <name>: other weights for the dense network get their own
    folder, test_vectors/<name>/, with the same file names. The default run still
    writes test_vectors/ unchanged (regenerated: no difference).
  - test_vectors/fer3_aug/: M1 16570, S1 27, sha256 (int data) 1ccffa89….
  - gen_vectors_cnn.py (new) writes test_vectors/fer3_cnnc/. The file header lists
    every file. Contents:
    - each layer's weights and biases, and cnn_params.svh (C1_M … FC1_S);
    - for 4 validation images: every conv layer's pooled sums and outputs, the fc1
      sums, h, the class sums and the class;
    - for image 0: the conv sums before pooling.
  - Plain-Python spot checks of infer_int_cnn pass. Each conv layer is checked at a
    corner (padding), at its largest output and at the last position; also one fc1
    neuron, all fc2 sums and the argmax.
  - CNN-C classifies the 4 images 1 1 2 0, which are their labels.
- arithmetic_contract.md v3: section 10 defines CNN-C.
  - It covers the topology, the file layouts and the conv / pool / requantize
    arithmetic.
  - Pooling the raw sums then requantizing once is allowed and exact.
  - Accumulator bounds are 26 bits for the conv layers and fc2, and 27 for fc1, so
    ACC_WIDTH stays 32.
  - Sections 1–9 are unchanged, so nothing keyed to v2 is invalidated.
- Room for both networks: a Quartus fit with stand-in memories. A throwaway project
  (not the CNN) contained:
  - video_vga with fer3_aug;
  - every memory CNN-C needs with 1 MAC: the weights from the real hex files, the
    biases, a third dual-clock tile copy, the CNN's own input copy, the c1 / c2 / c3
    outputs and h;
  - read through running counters so that none could be optimised away.

  Results:
  - 326 / 397 M10K measured. The CNN's memories in M10K: tile copy 4, input copy 4,
    c1 output (4608 × 8) 8, c2 weights 2, c3 weights (4608 × 8) 8, fc1 weights 72.
  - Quartus built some RAMs from flip-flops without any message: the stand-in c2
    output (2304), c3 output (1152), h (64) and fc2 weights (192), and in this build
    also the MLP's h RAM and layer-2 weights (M10K in the real video_vga). At the
    fitter's packing they add 4 + 2 + 1 + 1 + 1 + 1, so with everything in M10K: about
    336 / 397 (85 %), about 60 blocks spare.
  - Depths round up to the block modes: 4608 × 8 takes 8 blocks (not 5), 2304 × 8
    takes 4, 1152 × 8 takes 2.
  - ALMs 15,857 (49 %), inflated by about 28,000 flip-flops in those RAMs. Timing met
    (CLOCK_50 setup slack 6.98 ns).
  - For cnn.sv: check the Fitter RAM Summary. If registers jump to tens of thousands,
    a RAM went to flip-flops; (* ramstyle = "M10K" *) on the memory fixes it.
- The board's MLP switched to fer3_aug. Changed: the weight paths in video_vga.sv, the
  include search path in video_vga.qsf (for quant_params.svh), tb_video_classify.sv
  and check_classify.py.
  - Simulation, tb_video_classify (PAL image 0, NTSC image 2): every check passes.
  - check_classify: every run's class and all three class sums match infer_int
    exactly. PAL [98, 2275, 3931], then [1254, 1007, 5091] on the aligned fields; NTSC
    [3015, 2558, −259].
  - Negative control: the same PAL output checked against fer3's weights fails all 3
    runs. Runs 1–2 even give the same class (2), but different sums.
  - Quartus: 1,275 ALMs, 230 / 397 M10K, 5 DSP. Setup slack CLOCK_50 6.577 ns,
    TD_CLK27 21.119 ns; hold 0.310 / 0.240 ns. Reports in
    results/2026-12-03_video_vga_fer3_aug/.
  - Board (programmed over JTAG): "works pretty nicely" (user, first impression, not
    counted). What remains: the face has to be close to the camera and placed
    precisely (next entry).
- Not done: the camera's PAL / NTSC field rate is still not read.

## 2026-12-03 — fer3_far: trained on smaller faces too (further from the camera); shift tolerance vs accuracy (MLP)
- Why: with fer3_aug on the board the face has to be close to the camera and placed
  precisely. fer3_aug (int8, validation):
  - a face 0.7× as big: 0.488; 0.6× as big: 0.416;
  - 10 px off-centre: 0.438;
  - 0.7× as big and 6 px off-centre: 0.422.
- Idea: the same augmentation, with wider limits. Smaller faces (down to 0.6×, as if
  1.7× as far from the camera) and / or bigger shifts. New weights only; no hardware
  change.
- Changes:
  - train.py: --shift S (largest move, default 6) and --zoom-out Z (smallest face
    size; without it, sizes stay 0.85–1.15×).
    - With neither, --augment reproduces fer3_aug bit for bit (checked by retraining:
      identical arrays).
    - Training fills the gaps of a smaller face by repeating the border pixels.
  - robustness.py: new rows for zoom 0.6 and 0.7, shift 10 and 12, and "far and
    off-centre" (zoom 0.8 or 0.7, then shift 6 px in each of 4 directions).
    - Existing rows are unchanged; fer3_aug's shift means reproduce 0.671 / 0.648 /
      0.605 / 0.515.
    - The test pads a smaller face with the image's mean, a different fill from the
      training's.
- Variants: int8, validation, seed 0, 200 epochs, otherwise as fer3_aug.

  | Training | aligned | zoom 0.7 | zoom 0.6 | shift 8 px | shift 10 px | zoom 0.7 + 6 px | recall smil / neut / surp |
  |---|---|---|---|---|---|---|---|
  | fer3_aug (±6 px, 0.85–1.15×) | 0.686 | 0.488 | 0.416 | 0.515 | 0.438 | 0.422 | 0.73 / 0.58 / 0.75 |
  | zoom-out 0.6 (fer3_far) | 0.671 | 0.586 | 0.509 | 0.487 | 0.425 | 0.447 | 0.64 / 0.63 / 0.75 |
  | ±10 px | 0.629 | 0.457 | 0.398 | 0.556 | 0.507 | 0.424 | 0.64 / 0.49 / 0.75 |
  | ±10 px, zoom-out 0.6 | 0.618 | 0.524 | 0.455 | 0.551 | 0.483 | 0.494 | 0.58 / 0.53 / 0.73 |
  | ±12 px, zoom-out 0.5 | 0.566 | 0.492 | 0.479 | 0.520 | 0.495 | 0.472 | 0.45 / 0.52 / 0.73 |

  (Shift columns: mean of the 4 directions.)
- Reading:
  - Distance tolerance is nearly free: +10 points at 0.7× and 0.6×, −1.5 aligned.
    That cost is within the seed spread of up to 2.6 points.
  - Position tolerance is not. ±10 px gains 7 points at 10 px off but costs 5.7
    aligned (6.8 together with the zoom-out).
  - Why: the dense layer sees each position of a face as a different input, and 64
    neurons cannot cover many positions without losing the centred case. A wider
    layer does not help (mlp128 in the float sweep above).
  - Position is the CNN's job: CNN-C holds 0.79 at 8 px off, trained only with
    fer3_aug's augmentation.
- Chosen: zoom-out 0.6, saved as fer3_far.
  - Command: `python sw/python/train.py --augment --zoom-out 0.6 --epochs 200 --name
    fer3_far`. Kept epoch 181 (train 0.677 on clean images, val 0.671).
  - vs fer3_aug:
    - Zoom 0.8 / 0.9 / 1.1 / 1.25: 0.627 / 0.649 / 0.647 / 0.594 (fer3_aug 0.572 /
      0.643 / 0.667 / 0.627).
    - Shift, mean of 4 directions, 2 / 4 / 6 / 8 px: 0.655 / 0.645 / 0.586 / 0.487.
    - Brightness −50 / −25 / +25 / +50: 0.643 / 0.661 / 0.661 / 0.648.
    - Contrast × 0.7 / 0.5 / 0.3: 0.669 / 0.667 / 0.633.
  - Aligned output shares 0.31 / 0.34 / 0.35. Confusion (rows true): smiling 264 / 94
    / 57, neutral 88 / 261 / 66, surprised 33 / 72 / 310. Neutral recall 0.58 → 0.63;
    smiling 0.73 → 0.64.
  - No face: still arbitrary. Noise 0.70 / 0.12 / 0.17, gradients 0.38 / 0.60 / 0.01;
    flat grey 0–80 → neutral, 128–255 → smiling.
  - Test set (quantize.py, once on this model): int8 0.6803 (float 0.6819); fer3_aug
    0.6955.
  - Quantization: requantize (acc1 × 22431) >> 27; b1_q [−31,604, 12,893], b2_q [−185,
    310]; int / float agreement 0.986 (val). sha256 (int data)
    4682cb6b1e60c98b88e121298b2321092e265adef0fc93e8a32de761c4c05588.
- Hardware: video_vga now loads fer3_far (test_vectors/fer3_far/, from `gen_vectors.py
  --name fer3_far`; M1 22431, S1 27).
  - Simulation, tb_video_classify (PAL image 0, NTSC image 2): every check passes.
  - check_classify: every run matches infer_int exactly. PAL [−532, −222, 1368], then
    [−1522, −1573, 1251]; NTSC [−2462, −908, −1563].
  - Quartus: 1,277 ALMs, 230 / 397 M10K. Setup slack CLOCK_50 6.719 ns, TD_CLK27
    21.241 ns; hold 0.294 / 0.226 ns. Reports in results/2026-12-03_video_vga_fer3_far/.
  - Programmed over JTAG; not yet tried live.
  - Standing further back, keep the face centred in the box: the guides mark a face
    that fills the box.
- fer3_aug stays available on git branch fer3_aug, the commit where the board ran it.
- Next for the CNN: retrain CNN-C with the same smaller-face training, and probably
  wider shifts, which a CNN should absorb. Then both sides of the SW6 demo are trained
  alike. Only the weight files and cnn_params.svh change, not the RTL.
- Caveats:
  - One training run (seed 0) per variant; the seed spread is up to 2.6 points.
  - Chosen on validation; the test set was run once.
  - The smaller-face test pads with a flat mean, while a real background is busier.
  - Software and simulation only; not yet evaluated on the board.

## 2026-12-03 — CNN-C retrained on smaller and shifted faces: fer3_cnnc_far10 (software)
- Why: fer3_cnnc was trained with fer3_aug's augmentation only (±6 px, 0.85–1.15×). For
  the MLP, smaller faces were nearly free (fer3_far). A CNN should also absorb wider
  shifts, which cost the MLP 6–7 points.
- Variants: int8, validation, seed 0, 200 epochs, `train.py --arch cnnC --augment` plus
  the flags below. Shift columns: mean of the 4 directions.

  | Training | aligned | shift 8 px | shift 10 px | shift 12 px | zoom 0.7 | zoom 0.6 | zoom 0.7 + 6 px | recall smil / neut / surp |
  |---|---|---|---|---|---|---|---|---|
  | fer3_cnnc (as before) | 0.849 | 0.792 | 0.751 | 0.684 | 0.722 | 0.609 | 0.676 | 0.85 / 0.83 / 0.87 |
  | --zoom-out 0.6 (fer3_cnnc_far) | 0.841 | 0.784 | 0.721 | 0.655 | 0.715 | 0.690 | 0.738 | 0.81 / 0.85 / 0.86 |
  | --zoom-out 0.6 --shift 10 (fer3_cnnc_far10) | 0.855 | 0.822 | 0.804 | 0.770 | 0.760 | 0.670 | 0.769 | 0.84 / 0.82 / 0.90 |

- Reading: unlike the MLP, the CNN loses nothing aligned with wider shifts and gains
  5–9 points at 10–12 px off. Only zoom 0.6 is better without the wider shifts.
- Chosen: fer3_cnnc_far10. `python sw/python/train.py --arch cnnC --augment --epochs 200
  --name fer3_cnnc_far10 --zoom-out 0.6 --shift 10`; kept epoch 199 (float val 0.8562).
  - Int8 (quantize_cnn.py): val 0.8554, test 0.8542 (float 0.8566); int / float
    agreement 0.9815 val, 0.9872 test.
  - Requantize: c1 (acc × 31875) >> 24, c2 × 32052 >> 22, c3 × 18131 >> 21, fc1 × 27994
    >> 23. Worst-case accumulators 26–27 bits (ACC_WIDTH 32). sha256 (int data)
    220a6bf85881060f0954c91af275f9014878daac482ebb0654d67b1d52e05afd.
  - Confusion, aligned (rows true): smiling 350 / 48 / 17, neutral 47 / 341 / 27,
    surprised 22 / 19 / 374.
  - No face: uniform noise → neutral 0.79; flat grey 40–255 → neutral, 0 → surprised.
  - Vectors: test_vectors/fer3_cnnc_far10/ (`gen_vectors_cnn.py --name fer3_cnnc_far10`).
- Caveats: one seed per variant; chosen on validation; test run once.

## 2026-12-03 — CNN-C in RTL: conv_layer.sv and cnn.sv, bit-exact (SIMULATED)
- conv_layer.sv: 3×3 convolution (zero padding) and 2×2 max-pool with one MAC.
  Per output: 4 × (9 × C_IN + 3) + 1 cycles (bias, products, last product lands, compare
  into the max; then 1 to output). The raw sums are pooled before requantizing (exact,
  contract 10.3).
- cnn.sv: network.sv's ports. Copies the 48×48 image into its own RAM (2,304 cycles),
  then c1 → c2 → c3 → fc1 → fc2 → argmax, each with its requant and RAM (in 2,304, a1
  4,608, a2 2,304, a3 1,152, h 64 words). N_CLASSES parameter (default 3).
- Cycles, 3 classes:

  | Block | Cycles | MACs |
  |---|---|---|
  | copy image | 2,304 | 0 |
  | c1 (1 → 8, 48×48) | 225,792 | 165,888 |
  | c2 (8 → 16, 24×24) | 693,504 | 663,552 |
  | c3 (16 → 32, 12×12) | 678,528 | 663,552 |
  | fc1 (1152 → 64) | 73,920 | 73,728 |
  | fc2 (64 → 3) + hand-offs | 208 | 192 |
  | **Total** | **1,674,256 (33.49 ms at 50 MHz)** | **1,566,912 (93.6% of cycles)** |

  Each class adds 67 cycles (4 classes: 1,674,323).
- tb_conv_layer: layers 1–3 × images 0–3 against the golden values, for fer3_cnnc and
  fer3_cnnc_far10: every value matches (24 runs).
- tb_cnn (fer3_cnnc_far10): 4 images, classes and all sums match infer_int_cnn, 1,674,256
  cycles each; a second start mid-run is ignored. Sums: img0 [−3058, 4154, −4540] → 1,
  img1 [−1751, 3330, −2460] → 1, img2 [−3543, −1696, 3842] → 2, img3 [9261, −2597,
  −11206] → 0.

## 2026-12-03 — MLP and CNN-C side by side on the board, SW6 (ON HARDWARE)
- Config: video_vga keeps the MLP (fer3_far) on every tile. CNN-C (fer3_cnnc_far10)
  reads its own tile copy (tile_cnn). When idle, it starts on the next finished tile and
  copies it in the first 2,304 cycles (46 µs). The run takes 33.5 ms, so a CNN result
  comes every 2nd field on PAL (20 ms) and every 3rd on NTSC (16.7 ms).
  - Input: pixel − 128 by flipping the pixel's top bit.
  - SW6 down shows the MLP, up the CNN (box colour, HEX0; HEX5 shows "C").
- Simulation, tb_video_classify (PAL and NTSC): every check passes, including no tile
  write during the CNN's copy. check_classify.py: every MLP and CNN run matches the
  golden models exactly. CNN, PAL: [−1478, 726, −156] then [−3332, 4499, −4643].
- Quartus, first fit: the CNN's 1,152-word a3 RAM was built from flip-flops (6,795 ALMs,
  11,334 registers, 322 M10K), with no warning that mattered.
  - Fix: `(* ramstyle = "M10K" *)` in ram.sv. Refit: 2,968 ALMs, 2,334 registers,
    324 / 397 M10K, 18 / 87 DSP.
  - Setup slack CLOCK_50 6.779 ns (75.78 MHz), TD_CLK27 21.578 ns; hold ≥ 0.129 ns.
  - tb_cnn re-run with the fix: passes.
- Programmed over JTAG. Live, the user: the CNN "works and it is sooooo good". No live
  accuracy was measured.

## 2026-12-03 — Expression icon in the top right, SW5 (ON HARDWARE)
- vga_out draws a 96×96 face at (528, 16), mirroring the tile thumbnail at the top left:
  smiling (arc), neutral (two eyes and a flat line), surprised (open "O"). Filled with
  the face box's colour (blue until the first result); black features. SW5 up hides it.
- Geometry in doubled coordinates (X = 2x − 95), so every shape is symmetric; circles
  and ellipses from squares. Output registered.
- Simulation, tb_video_vga (PAL and NTSC): frames pixel-exact against a real-number
  model, each class and icon off; frames inspected visually.
- Quartus (3 classes + icon): 3,053 ALMs, 324 M10K, 27 DSP (+9, for the squares). Setup
  slack CLOCK_50 4.773 ns (66.23 MHz): the icon's arithmetic became the critical path.
- Programmed; works live.

## 2026-12-03 — Fourth class, angry: fer4 (software, simulation, ON HARDWARE)
- Data: `prepare_data.py --classes 4` builds fer4.npz: fer3.npz's exact images plus
  FER-2013's angry faces (label 0), split by their own generator (EXTRA_SEED 5000):
  3,171 / 415 / 416. sha256 01a5c5fa4dcd176573112adde208dfd569be586bc99059f67869091afadeb83f.
  - FER-2013 CSV: the Hugging Face mirror torchvision uses (JimmyUnleashed/FER-2013,
    fer2013.tar.gz, md5 ca95d94fe42f6ce65aaae694d18c628a). Proven genuine: it rebuilds
    fer3.npz with every array identical.
- Code: N_CLASSES parameter in network.sv and cnn.sv (default 3; video_vga 4). The Python
  scripts read the dataset from a "data" entry in the weights file; the fer3 pipeline
  regenerates identical files.
- Models (int8, validation unless stated):

  | Model | Flags (`train.py --augment --epochs 200 --data fer4 ...`) | Epoch | val float / int8 | test int8 | recall smil / neut / surp / angry |
  |---|---|---|---|---|---|
  | fer4_far (MLP) | --zoom-out 0.6 --name fer4_far | 161 | 0.550 / 0.551 | 0.566 | 0.61 / 0.49 / 0.72 / 0.39 |
  | fer4_cnnc_far10 (CNN) | --arch cnnC --zoom-out 0.6 --shift 10 --name fer4_cnnc_far10 | 190 | 0.754 / 0.748 | 0.770 | 0.80 / 0.67 / 0.86 / 0.66 |

  - CNN confusion (rows true; smil / neut / surp / angry): smiling 333 / 39 / 21 / 22,
    neutral 43 / 279 / 34 / 59, surprised 14 / 23 / 357 / 21, angry 21 / 90 / 32 / 272.
  - Quantization: MLP (acc1 × 21689) >> 27, sha256 dd3834f4a0eacc103566ee1cb7f27417a2a1107d88fcdd2b4bdf677b9db38d7e.
    CNN c1 × 17041 >> 23, c2 × 19139 >> 22, c3 × 17523 >> 21, fc1 × 26961 >> 23,
    sha256 9c8510ae24cf17aaa113906d68b30f40cc82c30e6997e8b50149606a32507f5f.
- Hardware: video_vga loads test_vectors/fer4_far/ and fer4_cnnc_far10/. Cycles: MLP
  147,917, CNN 1,674,323 (+67 per class). Angry: red box; icon with slanted brows and a
  frown.
- Simulation:
  - tb_video_classify (PAL and NTSC): every check passes. check_classify: every run
    matches. PAL MLP [−2217, −569, −1745, −1439] then [386, 562, 553, 657]; CNN [−1313,
    −404, 1856, −2166] then [−7392, 3124, 1004, −875].
  - The first runs failed only because the testbench's 7-segment table had no "3";
    fixed in the testbench.
  - tb_video_vga: all 4 icons pixel-exact.
  - 3-class regression (tb_network, tb_cnn, quantize, gen_vectors): unchanged.
- Quartus: 3,139 ALMs, 2,346 registers, 324 / 397 M10K, 28 / 87 DSP. Worst setup slack
  CLOCK_50 5.199 ns (68.09 MHz at slow 85C), TD_CLK27 20.368 ns; hold ≥ 0.132 ns.
  Reports in results/2026-12-03_video_vga_cnn_fer4/.
- Programmed; works live. Angry is weaker than the other three (next entry).

## 2026-12-03 — Angry weaker live: analysis (software; no change made)
- Recall by class, int8 CNN (fer4_cnnc_far10), validation:

  | Case | smiling | neutral | surprised | angry |
  |---|---|---|---|---|
  | aligned | 0.802 | 0.672 | 0.860 | 0.655 |
  | zoom 0.8 | 0.682 | 0.583 | 0.754 | 0.682 |
  | zoom 0.7 | 0.740 | 0.547 | 0.752 | 0.622 |
  | zoom 0.6 | 0.624 | 0.578 | 0.590 | 0.513 |
  | shift 6 px right | 0.771 | 0.723 | 0.872 | 0.617 |
  | shift 6 px down | 0.776 | 0.619 | 0.863 | 0.607 |
  | zoom 0.7 + 6 px right | 0.778 | 0.696 | 0.670 | 0.547 |

- Offset D added to the angry score (fc2_b[3] + D), validation:

  | D | accuracy | angry recall | neutral recall | neutral → angry |
  |---|---|---|---|---|
  | 0 | 0.748 | 0.655 | 0.672 | 0.142 |
  | 250 | 0.748 | 0.687 | 0.655 | 0.161 |
  | 500 | 0.742 | 0.711 | 0.619 | 0.205 |
  | 750 | 0.740 | 0.757 | 0.576 | 0.248 |
  | 1000 | 0.726 | 0.771 | 0.525 | 0.308 |
  | 1500 | 0.716 | 0.827 | 0.451 | 0.402 |
  | 2000 | 0.702 | 0.867 | 0.395 | 0.477 |
  | 3000 | 0.652 | 0.913 | 0.260 | 0.639 |

- Reading: distance is not specially bad for angry until 0.6×. The weakness is angry vs
  neutral (90 of 415 angry faces → neutral). An offset trades neutral for angry without
  making the network better.
- Decision (user): fine as it is; no change. If revisited: D ≈ 750, retrain variants, or
  train on the user's own face.

## 2026-12-03 — Speed: the FPGA vs Python on the PC; where the resources and the slack go
- Benchmark: `python sw/python/bench_cpu.py`; one image, median of many runs. PC: Intel
  Core i7-14700, PyTorch 2.8.0 (CPU), numpy 2.0.2. FPGA: measured cycles at 50 MHz.
  Checked first: the PyTorch models match the float reference, and the plain-Python
  versions give the golden model's classes.

  | How it runs | MLP (fer4_far) | CNN (fer4_cnnc_far10) |
  |---|---|---|
  | **FPGA, 1 MAC per layer, 50 MHz** | **2.958 ms** | **33.49 ms** |
  | PyTorch float, 1 thread | 0.0158 ms (PC 187× faster) | 0.255 ms (132×) |
  | PyTorch float, 20 threads | 0.058 ms (51×) | 0.499 ms (67×) |
  | PyTorch, batch 1000, per image | 0.0006 ms | 0.045 ms |
  | numpy int8 golden model | 0.445 ms (6.7×) | 0.538 ms (62×) |
  | plain Python loops, int8 | 5.28 ms (**FPGA 1.8× faster**) | 161 ms (**FPGA 4.8× faster**) |

- Reading: the design is compute-bound, not memory-bound. Weights are on chip and read
  in step with the multiply; 99.8% (MLP) and 93.6% (CNN) of cycles are multiplies. One
  multiply per clock at 50 MHz cannot match a ~5 GHz core with vector units.
- Resources (fer4 build) by use:

  | | DSP blocks | M10K |
  |---|---|---|
  | MACs (MLP 2, CNN 5; 1 DSP each) | 7 | 0 |
  | requantize (32 × 16-bit; 2 DSP each, 5 of them) | 10 | 0 |
  | icon drawing (vga_out) | 10 | 0 |
  | tile_builder | 1 | 0 |
  | MLP layer-1 weights | 0 | 144 |
  | CNN fc1 weights | 0 | 72 |
  | frame buffer | 0 | 76 |
  | tiles, feature maps, h | 0 | 32 |
  | **Total** | **28 / 87** | **324 / 397** |

  - M10K: 82% of blocks but 62% of bits (8-bit words in 10-bit-wide blocks, depth
    rounding). MLAB (LUTRAM): 0 bits. The conv weights became logic ROMs (c3: 720 ALMs).
- Timing, worst corner (slow 0C), CLOCK_50 (20 ns). Paths from
  `quartus_sta -t critical_paths.tcl` in hw/quartus; reports in
  results/2026-12-03_video_vga_cnn_fer4/video_vga.paths_*.txt.

  | Scope | Setup slack | Slowest path | Max clock |
  |---|---|---|---|
  | whole chip | 5.199 ns | vga_out v → icon_rgb (the icon's maths) | 67.6 MHz |
  | CNN | 7.086 ns | fc1 MAC acc → requant rq4 | 77.4 MHz |
  | MLP | 7.222 ns | layer-1 MAC acc → requant | 78.3 MHz |

- Estimate (not built), CNN per image, ideal scaling over output channels:

  | | 1 MAC per layer | 8 MACs per layer |
  |---|---|---|
  | 50 MHz | 33.5 ms | ~4.2 ms |
  | 68 MHz | 24.6 ms | ~3.1 ms |
  | 100 MHz | 16.7 ms | ~2.1 ms |
  | 150 MHz | 11.2 ms | ~1.4 ms |

## 2026-12-03 — Direction: latency-first inference for HFT-style signals; baseline
- From the user: the goal of the project is a trading signal for high-frequency trading.
  The video demo above is the class version (commit bc986c2 and this log); from here the
  work is making inference as fast as possible.
- Baseline to beat (fer4 build, 50 MHz, one MAC per layer):
  - MLP: 147,917 cycles = 2.958 ms. CNN: 1,674,323 cycles = 33.49 ms.
  - Fmax 67.6 MHz (whole chip, limited by the icon); networks alone ~77–78 MHz.
  - 3,139 ALMs (10%), 28 / 87 DSP, 324 / 397 M10K.
  - Best CPU single-image time on the PC: MLP 15.8 µs, CNN 255 µs (PyTorch, 1 thread).
- Plan (in order): latency measurement in hardware, then parallel MACs (NUM_MACS), then
  a separate fast clock for the networks with pipelining, then architecture (streaming
  input, overlapped layers, adder trees, constant weights), then precision and model
  size. Each step must stay bit-exact against the golden model.
