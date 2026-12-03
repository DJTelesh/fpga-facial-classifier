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
