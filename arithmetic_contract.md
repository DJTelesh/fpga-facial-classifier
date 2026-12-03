# Arithmetic Contract

This document defines the exact integer arithmetic of the inference accelerator. The
Python golden model (`sw/python/quantize.py`, `infer_int()`), the ARM Cortex-A9
software baseline, and the RTL must all implement **this** arithmetic and produce
**bit-identical** results. When two implementations disagree, whichever one departs
from this document is wrong.

Changing anything in this document changes the contract. Invalidate and regenerate
every file keyed to it (weights, test vectors, measured results), and record the change
in section 9.

**Status:** v3. Sections 1–9 define the dense network (2304 → 64 → 3), parameterized by
`DATA_WIDTH` (written `b` below). Its hardware configurations are **b = 8** (baseline)
and **b = 16**. Widths 2–7 and 12 exist only in the golden model, for the accuracy
curve. `quantize.py --bits b` builds any of them. Section 10 defines a second network,
**CNN-C** (three 3x3 convolution layers in front of the dense layers), at b = 8 only.

---

## 1. Dataset

Source: FER-2013 (`fer2013.csv`), 48x48 grayscale, pixel values `uint8` in [0, 255].
Built by `sw/python/prepare_data.py`, which writes `fer3.npz`.

| Project index | Name      | FER-2013 label |
|---------------|-----------|----------------|
| 0             | smiling   | 3 (happy)      |
| 1             | neutral   | 6 (neutral)    |
| 2             | surprised | 5 (surprise)   |

| Split | FER-2013 `Usage` | Per class | Total |
|-------|------------------|-----------|-------|
| train | Training         | 3171      | 9513  |
| val   | PublicTest       | 415       | 1245  |
| test  | PrivateTest      | 416       | 1248  |

- Classes are balanced by randomly subsampling each class down to the smallest one,
  then each split is shuffled. RNG seed is `4999`.
- Chance accuracy is exactly 1/3.
- Images are flattened row-major: pixel `(r, c)` is input index `i = 48*r + c`.
- `fer3.npz` sha256: `1112e5950e94fc85376f96a0f73993c0a0bcb6a52e4c2276aab75434de4eded4`
- The test split is used only to report final numbers. Nothing (training, epoch
  selection, calibration) may be tuned on it.

## 2. Network topology

```
2304 inputs  ->  Dense(64) + ReLU  ->  Dense(3)  ->  argmax
```

| Layer | Shape of W   | Weights | Biases | MACs    |
|-------|--------------|---------|--------|---------|
| 1     | 64 x 2304    | 147,456 | 64     | 147,456 |
| 2     | 3 x 64       | 192     | 3      | 192     |
|       | **total**    | 147,648 | 67     | 147,648 |

`W[n][i]` is the weight from input `i` to neuron `n`. That index order is the *logical*
layout used by the weight and test-vector files. How the RTL partitions weights across
M10K blocks is a design choice and is not part of this contract.

## 3. Input encoding

Pixels are always 8 bits, because that is what the camera and dataset provide.

```
x_q[i] = (pixel[i] - 128) >> in_shift        in_shift = max(0, 8 - b)
s_x    = 2^in_shift / 128
```

- **b >= 8:** `in_shift = 0`, so `x_q = pixel - 128` in [-128, 127], sign-extended to
  b bits. `x_q * s_x` equals the float input `(pixel - 128) / 128` used in training
  **exactly**, with no rounding. A wider input would add no information.
- **b < 8:** the arithmetic shift keeps the top b bits of the pixel. This is
  **truncation**, a deliberate exception to the rounding rule in section 4: it is free
  in hardware (just wiring), whereas rounding would need saturation (255 would round up
  out of range).
- In hardware, `pixel - 128` is the same as inverting the pixel's MSB and reading the
  byte as two's complement. No subtractor is needed.
- The input is the only value that can reach `-2^(m-1)` (with `m = min(b, 8)`). Every
  other value in the datapath is limited to `+/-W_MAX`.

## 4. Number formats and rounding

All integers are two's complement. Everything below is derived from `b`:

```
W_MAX     = 2^(b-1) - 1                  (127 at b = 8, 32767 at b = 16)
ACC_WIDTH = 32 if b <= 8, 48 if 9 <= b <= 16
```

| Quantity                   | Type           | Range                          | b = 8         | b = 16            |
|----------------------------|----------------|--------------------------------|---------------|-------------------|
| Input `x_q`                | int b          | section 3                      | [-128, 127]   | [-128, 127]       |
| Weights `W1_q`, `W2_q`     | int b          | [-W_MAX, W_MAX] (clamped)      | +/-127        | +/-32767          |
| Biases `b1_q`, `b2_q`      | int ACC_WIDTH  | abs(b) < 2^(ACC_WIDTH-8)       | < 2^24        | < 2^40            |
| Accumulators `acc1`, `acc2`| int ACC_WIDTH  | see section 5                  | int32         | int48             |
| Hidden activations `h_q`   | int b          | [0, W_MAX]                     | [0, 127]      | [0, 32767]        |
| Requantize multiplier `M1` | uint15         | [2^14, 2^15)                   |               |                   |
| Requantize shift `S1`      | uint6          | [1, 40]                        |               |                   |

**Rounding.** Every float-to-integer conversion, and every requantization, uses
round-half-up:

```
round(v) = floor(v + 0.5)
```

Do **not** use round-half-to-even (`np.round`, C `rint`, IEEE default). The two differ
on exact .5 cases and would make the golden model disagree with the RTL.

**Weight quantization** is symmetric, per tensor (one scale per layer):

```
s_w  = max(abs(W)) / W_MAX
W_q  = clamp(round(W / s_w), -W_MAX, +W_MAX)
```

Weights clamp to `+/-W_MAX`, not `-2^(b-1)`, so the range is symmetric and `-W_q` never
overflows.

**Bias quantization.** A bias is added directly into the accumulator, so it uses the
accumulator's scale:

```
b1_q = round(b1 / (s_x  * s_w1))
b2_q = round(b2 / (s_h  * s_w2))
```

The quantizer must reject any bias with abs(b_q) >= 2^(ACC_WIDTH-8). Section 5 depends
on that limit.

## 5. Accumulator bound

A dense layer with `N` inputs has worst case

```
abs(acc) <= N * max(abs(x)) * max(abs(w)) + max(abs(b))
```

| b  | Layer | N    | max abs(x) | max abs(w) | Product term   | + bias limit | Total bound            | Bits (signed) | ACC_WIDTH |
|----|-------|------|------------|------------|----------------|--------------|------------------------|---------------|-----------|
| 8  | 1     | 2304 | 128        | 127        | 37,453,824     | 2^24         | ≤ 54,231,040           | 27            | 32        |
| 8  | 2     | 64   | 127        | 127        | 1,032,256      | 2^24         | ≤ 17,809,472           | 26            | 32        |
| 16 | 1     | 2304 | 128        | 32767      | 9,663,381,504  | 2^40         | ≤ 1,109,175,009,280    | 42            | 48        |
| 16 | 2     | 64   | 32767      | 32767      | 68,715,282,496 | 2^40         | ≤ 1,168,226,910,272    | 42            | 48        |

At b = 8 the worst case needs 27 bits signed, so int32 has a margin of about 40x. At
b = 16 it needs 42 bits, so int48 has a margin of about 120x. **int32 is not enough at
b = 16, and this is not just theoretical:** on real validation images, layer 2 reaches
about 2.5 x 10^9, past int32's 2.1 x 10^9.

Consequences:

- **Overflow is structurally impossible.** Accumulators need no saturation logic and no
  overflow detection.
- **Addition order is irrelevant.** Two's complement addition that never overflows is
  associative, so any MAC-array width, tree shape, or partial-sum order gives the same
  answer bit for bit. The parallelism sweep may split the sum across any number of
  lanes.
- The golden model asserts that no real accumulator exceeds ACC_WIDTH, and the
  quantizer refuses any width whose worst case does not fit. On the current weights the
  largest observed values are about 1.4M (layer 1) and 38K (layer 2) at b = 8, and
  about 358M and 2.5G at b = 16.

`quantize.py --bits b` prints this table for any width. If the topology or input width
ever changes, recompute it before touching anything else. (`model_budget.py`'s
accumulator section still assumes b = 8.)

## 6. Hidden-layer requantization (ReLU + rescale)

`acc1` has scale `s_x * s_w1`. Layer 2 needs `h_q` in [0, W_MAX] with scale `s_h`, so
each hidden value is multiplied by `s_x * s_w1 / s_h`. That real factor is approximated
as a fixed-point multiplier and shift:

```
M1 / 2^S1  ~=  s_x * s_w1 / s_h        M1 in [2^14, 2^15), S1 as large as that allows

h_q[n] = clamp( (acc1[n] * M1 + 2^(S1-1)) >> S1 , 0, W_MAX )
```

- `>>` is an **arithmetic** right shift, which is floor division by `2^S1`. Adding
  `2^(S1-1)` first makes the whole step exactly `floor(v + 0.5)` from section 4. The
  datapath contains no divider.
- The lower clamp at 0 is the ReLU. The upper clamp at W_MAX saturates rare values
  above the calibration maximum.
- **Hardware shortcut (allowed):** if `acc1[n] <= 0`, then `h_q[n] = 0`, and the
  multiply can be skipped. This gives identical results. A non-positive `acc1` can
  never round up to a positive value, because `acc1*M1 + 2^(S1-1) < 2^S1` whenever
  `acc1 <= 0`.
- **Product width:** the product plus the rounding constant needs 15 more bits than
  the positive part of `acc1`. At b = 8, `0 < acc1 < 2^26`, so the intermediate must be
  **at least 42 bits unsigned** (43 signed). At b = 16, `0 < acc1 < 2^41`, so it must be
  **at least 57 bits unsigned**. Either way it is only 64 multiplies per inference, done
  by one wide multiplier, not an 18x18 DSP.
- **Calibration:** `s_h = max(float ReLU output over the train split) / W_MAX`. It uses
  the train split only.

Layer 2 has no requantization. `acc2` is used directly in section 7.

## 7. Output

```
pred = argmax(acc2[0], acc2[1], acc2[2])
```

The comparison is signed. **Ties go to the lowest index.** A strictly-greater-than
comparison scanning from index 0 upward implements this. `pred` is a 2-bit value in
{0, 1, 2}, with meanings as in section 1.

## 8. Verification

- **Golden model:** `infer_int()` in `sw/python/quantize.py` is the reference
  implementation of sections 3–7. It uses only integer arithmetic.
- **Criterion:** bit-exact. For every test vector, the RTL and the ARM baseline must
  match the golden model on `pred`. The testbench should also compare `acc1`, `h_q`
  and `acc2`, so a mismatch is located to a layer. There is no tolerance: an
  off-by-one in any value is a failure.
- **Keying:** every test-vector set records the sha256 of `fer3.npz` (section 1) and
  of the integer weight data printed by `quantize.py`. Vectors generated from different
  weights are not valid against this build.
- **Float agreement is informational only.** The integer model is expected to track the
  float model closely, but it is not required to match it. Report the agreement
  rate; do not tune the contract to it.
- **Each width has its own weights and vectors.** int8: `weights/fer3_int8.npz` and
  `test_vectors/`. int16: `weights/fer3_int16.npz` and `test_vectors/int16/`. Each
  `manifest.txt` records `DATA_WIDTH` and `ACC_WIDTH`.

Current build (regenerated by `train.py` + `quantize.py`, not frozen by this document):

| Item                          | b = 8 | b = 16 |
|-------------------------------|-------|--------|
| `M1`, `S1`                    | 30446, 28 | 30446, 28 |
| int weight data sha256        | `f1c6b8841e66e8dcac6067a555d03d4c64da9caec6737564c05c4f52ca21c9b2` | `5e3b3d0c47b7b4e66af3a81c6fca21173a49ba7f5fce6868b3a95fb5172d12fc` |
| val acc, float / int (agree)  | 67.47% / 67.63% (99.20%) | 67.47% / 67.47% (100%) |
| test acc, float / int (agree) | 68.51% / 68.59% (99.28%) | 68.51% / 68.51% (100%) |

## 9. Open items and change log

Open:

- **Only b = 8 and b = 16 are hardware configurations.** The other widths are defined
  so the golden model can measure accuracy, but no RTL or test vectors target them.
- **Per-channel weight scales** (one scale per neuron) would likely improve accuracy
  but would need one `M1` per neuron. This is not adopted.

Change log:

| Version | Change |
|---------|--------|
| v1      | Initial contract: int8 weights/activations, int32 accumulate, single-multiplier requantize, lowest-index tie-break. |
| v2      | Parameterized by `DATA_WIDTH` b (2–16): `W_MAX`, `ACC_WIDTH` (32 / 48), bias limit and input shift derived from b; int16 added as a hardware configuration. **b = 8 is bit-identical to v1** (same weight hash, same vectors), so nothing keyed to v1 is invalidated. |
| v3      | Section 10 added: the CNN-C network (int8). Sections 1–9 are unchanged, so nothing keyed to v2 is invalidated. The dense network can also be loaded with other weights trained for the same topology (section 10.7). |

## 10. CNN-C (int8)

A second network for the same task, sharing sections 1, 3, 4, 6 and 7 at b = 8. A
3x3 filter is applied at every position of the image, so a face that moves gives moved
features instead of a different input. That is why CNN-C is much less sensitive to
where the face sits in the box than the dense network (results log, 2026-12-03).

### 10.1 Topology

```
1 x 48 x 48  ->  conv1 3x3, 8 filters,  ReLU, 2x2 max-pool  ->   8 x 24 x 24
             ->  conv2 3x3, 16 filters, ReLU, 2x2 max-pool  ->  16 x 12 x 12
             ->  conv3 3x3, 32 filters, ReLU, 2x2 max-pool  ->  32 x  6 x  6  (1152 values)
             ->  fc1 Dense(64) + ReLU  ->  fc2 Dense(3)  ->  argmax
```

| Layer | Input        | Weights          | Count  | Biases | Conv sums | MACs      |
|-------|--------------|------------------|--------|--------|-----------|-----------|
| c1    | 1 x 48 x 48  | 8 x 1 x 3 x 3    | 72     | 8      | 8 x 48 x 48 = 18,432 | 165,888 |
| c2    | 8 x 24 x 24  | 16 x 8 x 3 x 3   | 1,152  | 16     | 16 x 24 x 24 = 9,216 | 663,552 |
| c3    | 16 x 12 x 12 | 32 x 16 x 3 x 3  | 4,608  | 32     | 32 x 12 x 12 = 4,608 | 663,552 |
| fc1   | 1152         | 64 x 1152        | 73,728 | 64     |           | 73,728    |
| fc2   | 64           | 3 x 64           | 192    | 3      |           | 192       |
|       |              | **total**        | 79,752 | 123    |           | 1,566,912 |

Stride 1 and zero padding of 1 on every side, so a conv layer's sums have the same
height and width as its input. Each 2x2 max-pool (stride 2) then halves them.

### 10.2 Layouts

These are the *logical* orders used by the weight and test-vector files. How the RTL
spreads them over memories is a design choice, as in section 2.

- **Feature maps** are channel-major: element `(c, y, x)` of a `C x H x W` map has index
  `c*H*W + y*W + x`. The input is `1 x 48 x 48`, so its index is section 1's `48*r + c`.
- **Conv weights:** `W[co][ci][ky][kx]` has index `((co*C_in + ci)*3 + ky)*3 + kx`.
  `ky, kx = 0, 1, 2` mean input row `y-1, y, y+1` and column `x-1, x, x+1`.
- **fc1 weights:** `W4[n][i]` has index `n*1152 + i`, where `i` is the index of the c3
  output map. fc1 therefore reads the c3 output in the order it is stored.
- **fc2 weights:** `W5[k][j]` has index `k*64 + j`.
- **Biases:** one per output channel or neuron, int32.

### 10.3 Conv layer arithmetic

For conv layer k (input map `a`, `C_in` channels, weights `W`, biases `B`):

```
acc[co, y, x] = B[co] + sum over ci, ky, kx of  W[co, ci, ky, kx] * a[ci, y+ky-1, x+kx-1]
                        (a term whose input position is outside the map is 0)
p[co, Y, X]   = max( acc[co, 2Y, 2X],   acc[co, 2Y, 2X+1],
                     acc[co, 2Y+1, 2X], acc[co, 2Y+1, 2X+1] )
out[co, Y, X] = clamp( (p * Mk + 2^(Sk-1)) >> Sk , 0, 127 )
```

- **Input of c1** is `x_q = pixel - 128` (section 3). Zero padding there therefore
  means a mid-grey border (pixel 128), not black. For c2 and c3 the inputs are the
  previous layer's outputs (0..127), and padding is activation 0.
- **Padding in hardware:** skipping the out-of-map terms and multiplying them by an
  input of 0 give the same sum. Either is allowed.
- **Pool before requantizing (allowed, and exact).** `clamp((v*M + 2^(S-1)) >> S, 0, 127)`
  never decreases when `v` increases (M > 0, the shift is floor division, and clamp is
  monotonic). Requantizing the largest of the four sums therefore gives the same value
  as the largest of the four requantized sums. The hardware needs one requantize per
  pooled output and no memory for the conv sums.
- **Requantize** follows section 6 exactly, with each layer's own `Mk` and `Sk`, including
  the `acc <= 0 -> 0` shortcut. ReLU is the lower clamp.
- **Summation order** over `ci, ky, kx` is free (section 5's argument).

### 10.4 Dense layers

```
h[n]    = clamp( ((B4[n] + sum over i of W4[n, i] * a3[i]) * M4 + 2^(S4-1)) >> S4 , 0, 127 )
acc5[k] = B5[k] + sum over j of W5[k, j] * h[j]
pred    = argmax(acc5)            (section 7: signed, ties go to the lowest index)
```

`a3` is the c3 output (1152 values, 10.2). fc1 is section 6 with its own `M4`, `S4`.
fc2 has no requantization, like the dense network's layer 2.

### 10.5 Accumulator bound

Worst case `terms * max|input| * 127 + 2^24` (section 5's formula, bias limit included):

| Layer | Terms | max abs(input) | Product term | + bias limit | Total bound   | Bits (signed) |
|-------|-------|----------------|--------------|--------------|---------------|---------------|
| c1    | 9     | 128            | 146,304      | 2^24         | ≤ 16,923,520  | 26            |
| c2    | 72    | 127            | 1,161,288    | 2^24         | ≤ 17,938,504  | 26            |
| c3    | 144   | 127            | 2,322,576    | 2^24         | ≤ 19,099,792  | 26            |
| fc1   | 1152  | 127            | 18,580,608   | 2^24         | ≤ 35,357,824  | 27            |
| fc2   | 64    | 127            | 1,032,256    | 2^24         | ≤ 17,809,472  | 26            |

ACC_WIDTH stays 32, so overflow is structurally impossible and section 5's conclusions
hold. The largest sums observed on the validation set are 62,633 (c1, after pooling),
34,074 (c2), 39,116 (c3), 48,446 (fc1) and 19,917 (fc2). Requantize products are at most
2^26 x 2^15 plus the rounding constant, so section 6's 42-bit intermediate suffices.

### 10.6 Quantization

Same rules as section 4. Weights are symmetric per tensor (one scale per layer). Each
bias uses its layer's accumulator scale `s_in * s_w`. Each layer's output scale is
`s_out = max(float output after ReLU and pooling, over the train split) / 127`, and
`Mk / 2^Sk ~= s_in * s_w / s_out` with `Mk` in [2^14, 2^15). `s_in` of c1 is section
3's `s_x`; every later layer's `s_in` is the previous layer's `s_out`.

### 10.7 Verification and current build

- **Golden model:** `infer_int_cnn()` in `sw/python/quantize_cnn.py`. It matches an
  independent integer model written with PyTorch at every layer, on all 1,245
  validation images. `gen_vectors_cnn.py` also checks it with plain Python ints:
  - each conv layer at a corner (padding), at its largest output and at the last
    position;
  - one fc1 neuron;
  - all fc2 sums and the argmax.
- **Vectors:** `python sw/python/gen_vectors_cnn.py` writes `test_vectors/fer3_cnnc/`:
  - weights, biases, and `cnn_params.svh` (each layer's `M`, `S`);
  - for 4 validation images: the pooled sums and outputs of every layer;
  - for image 0 only: the conv sums before pooling;
  - `manifest.txt` with the fingerprints.

  The file header lists every file.
- **Criterion:** bit-exact, as in section 8. Comparing the pooled sums and outputs of
  each layer locates a mismatch to one layer.
- **Other dense-network weights.** `fer3_aug` is the same 2304 → 64 → 3 network, trained
  with augmentation. It follows sections 1–9 unchanged.
  `python sw/python/gen_vectors.py --name fer3_aug` writes `test_vectors/fer3_aug/`
  (same file names as `test_vectors/`, `M1` = 16570, `S1` = 27). `fer3_far` is the same
  again, also trained on faces down to 0.6x as big (`train.py --zoom-out 0.6`):
  `test_vectors/fer3_far/`, `M1` = 22431, `S1` = 27, int weight data sha256
  `4682cb6b1e60c98b88e121298b2321092e265adef0fc93e8a32de761c4c05588`, val / test int
  67.07% / 68.03%.

Current build:

| Item                          | CNN-C (`fer3_cnnc`) | dense, `fer3_aug` |
|-------------------------------|---------------------|-------------------|
| `M`, `S`                      | c1 16406, 23; c2 29943, 23; c3 24101, 22; fc1 22756, 23 | 16570, 27 |
| int weight data sha256        | `b3d39b8ea14d86aed846f09c9c6ea31fff0f2b78a26e02b198b092f16e209efe` | `1ccffa898373284a9eb263cfae6a2588a8402247d05b984e97a9805880e1e329` |
| val acc, float / int (agree)  | 85.30% / 84.90% (99.04%) | 68.11% / 68.59% (99.04%) |
| test acc, float / int (agree) | 86.46% / 86.70% (99.20%) | 69.31% / 69.55% (99.60%) |
