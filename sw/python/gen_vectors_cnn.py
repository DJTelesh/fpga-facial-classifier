#!/usr/bin/env python3
"""
gen_vectors_cnn.py -- dump CNN-C golden-model values as hex files for the testbenches.

Reads weights/<name>_int8.npz (written by quantize_cnn.py) and runs infer_int_cnn() on
the first 4 VALIDATION images. Never test.
    python sw/python/gen_vectors_cnn.py                    # fer3_cnnc -> test_vectors/fer3_cnnc/
    python sw/python/gen_vectors_cnn.py --name <name>      #           -> test_vectors/<name>/

Arithmetic and layouts: arithmetic_contract.md section 10. One value per line, two's
complement, fixed width: 8-bit values as 2 hex digits, biases and sums as 8.

Shared by every test (C_in = input channels, the 3 x 3 window is ky, kx):
    c1_w.hex   8 x  1 x 3 x 3     line ((co*C_in + ci)*3 + ky)*3 + kx
    c2_w.hex  16 x  8 x 3 x 3     (same order)
    c3_w.hex  32 x 16 x 3 x 3     (same order)
    fc1_w.hex 64 x 1152           line n*1152 + i, input i = c*36 + y*6 + x
    fc2_w.hex  3 x 64             line k*64 + j
    c1_b.hex .. fc2_b.hex         one 32-bit bias per output channel / neuron
    cnn_params.svh                M and S of c1, c2, c3, fc1, for `include

Per validation image k = 0..3 (a feature map is channel-major: line c*H*W + y*W + x):
    img{k}_x.hex         1 x 48 x 48   input, pixel - 128, signed
    img{k}_c1_pool.hex   8 x 24 x 24   largest of the 4 conv sums of each 2 x 2 block (32-bit)
    img{k}_c1.hex        8 x 24 x 24   requantized, 0..127 = input of c2
    img{k}_c2_pool.hex, img{k}_c2.hex  16 x 12 x 12
    img{k}_c3_pool.hex, img{k}_c3.hex  32 x  6 x  6   (c3 = the 1152 inputs of fc1)
    img{k}_fc1_acc.hex   64            fc1 sums (32-bit)
    img{k}_h.hex         64            fc1 requantized, 0..127
    img{k}_acc5.hex      3             class sums (32-bit)
    img{k}_pred.hex      1             class 0..2
Image 0 only, the conv sums at every position BEFORE pooling (32-bit), to tell a conv
error from a pooling error:
    img0_c1_conv.hex  8 x 48 x 48,  img0_c2_conv.hex  16 x 24 x 24,  img0_c3_conv.hex  32 x 12 x 12
All images in one file: imgs_x.hex (image k from line k*2304) and imgs_pred.hex.
"""
import argparse
import hashlib
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from gen_vectors import write_hex                                          # noqa: E402
from quantize import dataset_name, int_weights_path, load_dataset          # noqa: E402
from quantize_cnn import CONV, LAYERS, FMT, conv3x3, infer_int_cnn, int_weights_sha256  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
N_IMAGES = 4
BITS, ACC = FMT.bits, FMT.acc_width


def conv_sum_by_hand(a, w, b, co, y, x):
    """One conv sum with plain Python ints: a (C_in, H, W), w (C_out, C_in, 3, 3)."""
    c_in, h, wd = a.shape
    s = int(b[co])
    for ci in range(c_in):
        for ky in range(3):
            for kx in range(3):
                yy, xx = y + ky - 1, x + kx - 1
                if 0 <= yy < h and 0 <= xx < wd:        # zero padding: outside adds nothing
                    s += int(w[co, ci, ky, kx]) * int(a[ci, yy, xx])
    return s


def requant_by_hand(acc, m, s):
    return max(0, min(FMT.h_max, (acc * m + (1 << (s - 1))) >> s))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--name", default="fer3_cnnc", help="weights/<name>_int8.npz")
    args = ap.parse_args()

    wpath = int_weights_path(8, args.name)
    q = dict(np.load(wpath))
    data = dataset_name(q)                  # fer3, or fer4 for a 4-class model
    d = load_dataset(data)
    assert str(q.get("arch", "")) == "cnnC", f"{wpath.name} is not a CNN-C weight file"
    out = ROOT / "test_vectors" / args.name
    out.mkdir(parents=True, exist_ok=True)

    for name in LAYERS + ("fc2",):
        write_hex(out / f"{name}_w.hex", q[f"{name}_w"], BITS)    # C order = the line order above
        write_hex(out / f"{name}_b.hex", q[f"{name}_b"], ACC)

    x = d["x_val"][:N_IMAGES]
    pred, mid = infer_int_cnn(x, q, return_intermediates=True)

    for k in range(N_IMAGES):
        write_hex(out / f"img{k}_x.hex", mid["a0"][k], BITS)
        for name, _, _ in CONV:
            write_hex(out / f"img{k}_{name}_pool.hex", mid[f"{name}_pool"][k], ACC)
            write_hex(out / f"img{k}_{name}.hex",      mid[f"{name}_out"][k],  BITS)
        write_hex(out / f"img{k}_fc1_acc.hex", mid["fc1_acc"][k], ACC)
        write_hex(out / f"img{k}_h.hex",       mid["h"][k],       BITS)
        write_hex(out / f"img{k}_acc5.hex",    mid["acc5"][k],    ACC)
        write_hex(out / f"img{k}_pred.hex",    pred[k],           8)
    write_hex(out / "imgs_x.hex",    mid["a0"], BITS)
    write_hex(out / "imgs_pred.hex", pred,      8)

    # Image 0: conv sums before pooling. Pooling them must give the golden pooled sums.
    layer_in = {"c1": mid["a0"][:1], "c2": mid["c1_out"][:1], "c3": mid["c2_out"][:1]}
    for name, _, _ in CONV:
        conv = conv3x3(layer_in[name], q[f"{name}_w"]).astype(np.int64)
        conv += q[f"{name}_b"].astype(np.int64)[None, :, None, None]
        n, c, h, w = conv.shape
        pooled = conv.reshape(n, c, h // 2, 2, w // 2, 2).max(axis=(3, 5))
        assert np.array_equal(pooled[0], mid[f"{name}_pool"][0]), f"{name}: pooled conv sums disagree"
        write_hex(out / f"img0_{name}_conv.hex", conv[0], ACC)

    # Independent checks of infer_int_cnn with plain Python ints (image 0):
    # for each conv layer, the busiest output channel at a corner (uses the zero padding)
    # and at the pooled maximum, through conv -> max of 4 -> requantize.
    for name, _, _ in CONV:
        a = layer_in[name][0]
        w, b = q[f"{name}_w"], q[f"{name}_b"]
        m, s = int(q[f"{name}_m"]), int(q[f"{name}_s"])
        act = mid[f"{name}_out"][0]
        co = int(np.argmax(act.sum(axis=(1, 2))))
        Y, X = np.unravel_index(int(np.argmax(act[co])), act[co].shape)
        for (Y, X) in ((0, 0), (int(Y), int(X)), (act.shape[1] - 1, act.shape[2] - 1)):
            p = max(conv_sum_by_hand(a, w, b, co, 2 * Y + i, 2 * X + j)
                    for i in range(2) for j in range(2))
            assert p == mid[f"{name}_pool"][0, co, Y, X], f"{name} pooled sum by hand disagrees"
            assert requant_by_hand(p, m, s) == act[co, Y, X], f"{name} requant by hand disagrees"
    # fc1: the largest h of image 0, from the c3 output flattened channel-major
    a3 = [int(v) for v in mid["c3_out"][0].ravel()]
    n = int(np.argmax(mid["h"][0]))
    acc4 = int(q["fc1_b"][n]) + sum(int(wv) * av for wv, av in zip(q["fc1_w"][n], a3))
    assert acc4 == mid["fc1_acc"][0, n], "fc1 sum by hand disagrees"
    assert requant_by_hand(acc4, int(q["fc1_m"]), int(q["fc1_s"])) == mid["h"][0, n]
    # fc2 and argmax: every class sum, ties to the lowest index
    acc5 = [int(q["fc2_b"][c]) + sum(int(wv) * int(hv) for wv, hv in zip(q["fc2_w"][c], mid["h"][0]))
            for c in range(len(q["fc2_b"]))]
    assert acc5 == [int(v) for v in mid["acc5"][0]], "fc2 sums by hand disagree"
    assert acc5.index(max(acc5)) == pred[0], "argmax by hand disagrees"

    data_sha = hashlib.sha256((ROOT / f"{data}.npz").read_bytes()).hexdigest()
    ms = "".join(f"{n.upper() + '_M':<20}: {int(q[f'{n}_m'])}\n{n.upper() + '_S':<20}: {int(q[f'{n}_s'])}\n"
                 for n in LAYERS)
    (out / "manifest.txt").write_text(
        f"dataset             : {data}.npz\n"
        f"dataset sha256      : {data_sha}\n"
        f"weights             : weights/{wpath.name}\n"
        f"int weight sha256   : {int_weights_sha256(q)}\n"
        f"network             : CNN-C (arithmetic_contract.md section 10)\n"
        f"DATA_WIDTH          : {BITS}\n"
        f"ACC_WIDTH           : {ACC}\n"
        f"images              : x_val[0:{N_IMAGES}]\n"
        f"predicted classes   : {' '.join(str(int(p)) for p in pred)}\n"
        f"true classes        : {' '.join(str(int(v)) for v in d['y_val'][:N_IMAGES])}\n" + ms)

    # The requantize constants as SystemVerilog constants, for `include in a module body.
    # Different file name from the MLP's quant_params.svh, so both can be on one search path.
    (out / "cnn_params.svh").write_text(
        f"// Generated by sw/python/gen_vectors_cnn.py from weights/{wpath.name} -- do not edit.\n"
        f"// Requantize constants, arithmetic_contract.md section 10:\n"
        f"//   a = clip((acc * M + 2^(S-1)) >> S, 0, 127)\n"
        + "".join(f"localparam int {n.upper()}_M = {int(q[f'{n}_m'])};\n"
                  f"localparam int {n.upper()}_S = {int(q[f'{n}_s'])};\n" for n in LAYERS))
    print(f"wrote CNN-C vectors for {N_IMAGES} images to {out.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
