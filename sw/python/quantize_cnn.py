#!/usr/bin/env python3
"""
quantize_cnn.py -- CNN-C: float weights -> int8 weights + bit-exact integer reference model.

Reads weights/<name>_float.npz (written by train.py --arch cnnC), quantizes it to 8 bits
and writes weights/<name>_int8.npz. Then runs the integer model on the val and test sets
and compares it against the float model.
    python sw/python/quantize_cnn.py                    # name fer3_cnnc
    python sw/python/quantize_cnn.py --name <name>

infer_int_cnn() is the golden reference for the CNN hardware, as infer_int() in
quantize.py is for the MLP. It uses only integer operations the hardware does: 8-bit x
8-bit multiplies, 32-bit accumulate, one multiply + arithmetic right shift to
requantize, compares for max-pooling and argmax. Same rules as arithmetic_contract.md,
DATA_WIDTH 8 only.

Network, 48 x 48 input:
    conv1   1 ->  8 filters, 3x3, zero padding, ReLU, 2x2 max-pool  ->  8 x 24 x 24
    conv2   8 -> 16 filters, 3x3, zero padding, ReLU, 2x2 max-pool  -> 16 x 12 x 12
    conv3  16 -> 32 filters, 3x3, zero padding, ReLU, 2x2 max-pool  -> 32 x  6 x  6
    fc1  1152 -> 64, ReLU   (input in channel-major order: c*36 + y*6 + x)
    fc2    64 -> 3, argmax

Integer pipeline, per image:
    a0 = pixel - 128                                       1 x 48 x 48, -128..127
    conv layer k = 1, 2, 3 (input a, weights Wk[co][ci][ky][kx], biases Bk):
      acc[co,y,x] = Bk[co] + sum over ci, ky, kx of Wk[co,ci,ky,kx] * a[ci, y+ky-1, x+kx-1]
                    (a = 0 outside the image)
      p[co,Y,X]   = max of acc[co, 2Y+i, 2X+j], i, j = 0..1
      ak[co,Y,X]  = clip((p * Mk + 2^(Sk-1)) >> Sk, 0, 127)
    h    = clip(((W4 @ a3 + B4) * M4 + 2^(S4-1)) >> S4, 0, 127)    a3 flattened, channel-major
    acc5 = W5 @ h + B5;   pred = argmax(acc5), ties go to the LOWEST index

Max-pooling the raw sums is exact: requantize-and-clip never decreases when its input
increases, so it cannot change which of the four is largest. The hardware needs one
requantize per pooled output and no buffer for the conv outputs.
"""
import argparse
import hashlib
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from quantize import (Fmt, M_BITS, dataset_name, float_weights_path, int_weights_path,   # noqa: E402
                      load_dataset, multiplier_and_shift, print_confusion, quantize_weights,
                      round_half_up, save_if_changed)

ROOT = Path(__file__).resolve().parents[2]
FMT = Fmt(8)
CONV = (("c1", 1, 8), ("c2", 8, 16), ("c3", 16, 32))     # name, C_in, C_out (3x3 each)
LAYERS = ("c1", "c2", "c3", "fc1")                       # the layers that requantize
N_FC1 = 32 * 6 * 6
BATCH = 256                                              # images per numpy pass


def conv3x3(a, w):
    """3x3 convolution with zero padding 1: a (N, C, H, W), w (CO, C, 3, 3) -> (N, CO, H, W).
    Done in float64 for speed (BLAS). For the integer model every product and partial
    sum is an integer far below 2^53, so the result is exact in any summation order."""
    n, c, h, wd = a.shape
    p = np.zeros((n, c, h + 2, wd + 2))
    p[:, :, 1:-1, 1:-1] = a
    cols = np.stack([p[:, :, ky:ky + h, kx:kx + wd] for ky in range(3) for kx in range(3)],
                    axis=2)                                        # (N, C, 9, H, W)
    out = np.tensordot(cols, w.reshape(len(w), c, 9).astype(np.float64), axes=([1, 2], [1, 2]))
    return out.transpose(0, 3, 1, 2)


def pool2(a):
    """2x2 max-pool, stride 2."""
    n, c, h, w = a.shape
    return a.reshape(n, c, h // 2, 2, w // 2, 2).max(axis=(3, 5))


def batched(fn, x, *args):
    """Run fn on BATCH images at a time; concatenate array results (or dicts of arrays)."""
    parts = [fn(x[k:k + BATCH], *args) for k in range(0, len(x), BATCH)]
    if isinstance(parts[0], tuple):
        return tuple(_join([p[i] for p in parts]) for i in range(len(parts[0])))
    return _join(parts)


def _join(parts):
    if isinstance(parts[0], dict):
        return {k: np.concatenate([p[k] for p in parts]) for k in parts[0]}
    if isinstance(parts[0], list):
        return [np.concatenate([p[i] for p in parts]) for i in range(len(parts[0]))]
    return np.concatenate(parts)


# ---------------------------------------------------------------- float reference model
def _float_layers(x_uint8, f):
    a = ((x_uint8.astype(np.float64) - 128) / 128).reshape(-1, 1, 48, 48)
    acts = []
    for name, _, _ in CONV:
        a = pool2(np.maximum(0, conv3x3(a, f[f"{name}_w"]) + f[f"{name}_b"][None, :, None, None]))
        acts.append(a)
    h = np.maximum(0, a.reshape(len(a), -1) @ f["fc1_w"].T.astype(np.float64) + f["fc1_b"])
    acts.append(h)
    return acts, h @ f["fc2_w"].T.astype(np.float64) + f["fc2_b"]


def float_layers(x_uint8, f):
    """Post-ReLU activations of c1, c2, c3, fc1, and the class scores."""
    return batched(_float_layers, x_uint8, f)


def infer_float(x_uint8, f):
    return float_layers(x_uint8, f)[1].argmax(1)


# ---------------------------------------------------------------- quantization
def acc_bounds():
    """Worst-case |acc| per layer: terms x max|input| x max|w| + bias limit."""
    w, h, b = FMT.w_max, FMT.h_max, FMT.b_limit
    return {"c1": 9 * FMT.x_max * w + b, "c2": 8 * 9 * h * w + b, "c3": 16 * 9 * h * w + b,
            "fc1": N_FC1 * h * w + b, "fc2": 64 * h * w + b}


def quantize_cnn(f, x_calib):
    # Activation scales: the largest post-ReLU value seen on the training set maps to
    # 127, as for the MLP's hidden layer. Train only, so val/test stay unseen.
    a_max = np.zeros(len(LAYERS))
    for k in range(0, len(x_calib), BATCH):
        acts, _ = _float_layers(x_calib[k:k + BATCH], f)
        a_max = np.maximum(a_max, [a.max() for a in acts])
    q = {"arch": np.str_("cnnC"), "bits": np.int32(8), "acc_width": np.int32(32)}
    s_in = FMT.s_x
    for name, amax in zip(LAYERS, a_max):
        w_q, s_w = quantize_weights(f[f"{name}_w"], FMT)
        s_out = amax / FMT.h_max
        b_q = round_half_up(f[f"{name}_b"] / (s_in * s_w)).astype(np.int64)
        m, sh = multiplier_and_shift(s_in * s_w / s_out)
        assert np.abs(b_q).max() < FMT.b_limit, f"{name} bias breaks the bias limit"
        assert 2 ** (M_BITS - 1) <= m < 2 ** M_BITS and 1 <= sh <= 40, f"{name}: M={m} S={sh}"
        q.update({f"{name}_w": w_q, f"{name}_b": b_q.astype(np.int32),
                  f"{name}_m": np.int32(m), f"{name}_s": np.int32(sh),
                  f"s_{name}_w": s_w, f"s_{name}_out": s_out})   # scales: documentation only
        s_in = s_out
    w_q, s_w = quantize_weights(f["fc2_w"], FMT)
    b_q = round_half_up(f["fc2_b"] / (s_in * s_w)).astype(np.int64)
    assert np.abs(b_q).max() < FMT.b_limit, "fc2 bias breaks the bias limit"
    q.update({"fc2_w": w_q, "fc2_b": b_q.astype(np.int32), "s_fc2_w": s_w})
    for layer, bound in acc_bounds().items():
        assert bound.bit_length() + 1 <= FMT.acc_width, f"{layer} can overflow ACC_WIDTH"
    return q


def requant(acc, q, name):
    m, s = int(q[f"{name}_m"]), int(q[f"{name}_s"])
    return np.clip((acc * m + (1 << (s - 1))) >> s, 0, FMT.h_max)


# ---------------------------------------------------------------- integer model (golden)
def _infer_int(x_uint8, q):
    acc_max = 2 ** (FMT.acc_width - 1) - 1
    a = (x_uint8.astype(np.int64) - 128).reshape(-1, 1, 48, 48)
    mid = {"a0": a}
    for name, _, _ in CONV:
        acc = conv3x3(a, q[f"{name}_w"])
        acc = acc.astype(np.int64) + q[f"{name}_b"].astype(np.int64)[None, :, None, None]
        assert np.abs(acc).max() <= acc_max, f"{name} accumulator overflowed"
        p = pool2(acc)
        a = requant(p, q, name)
        mid[f"{name}_pool"], mid[f"{name}_out"] = p, a
    a3 = a.reshape(len(a), -1)                                   # channel-major
    acc4 = a3 @ q["fc1_w"].astype(np.int64).T + q["fc1_b"].astype(np.int64)
    h = requant(acc4, q, "fc1")
    acc5 = h @ q["fc2_w"].astype(np.int64).T + q["fc2_b"].astype(np.int64)
    assert max(np.abs(acc4).max(), np.abs(acc5).max()) <= acc_max, "fc accumulator overflowed"
    mid.update(fc1_acc=acc4, h=h, acc5=acc5)
    return acc5.argmax(1), mid          # numpy argmax returns the lowest index on ties


def infer_int_cnn(x_uint8, q, return_intermediates=False):
    """Bit-exact integer CNN-C. x_uint8 is (N, 2304) raw pixels."""
    assert str(q["arch"]) == "cnnC" and int(q["bits"]) == 8
    pred, mid = batched(_infer_int, np.asarray(x_uint8), q)
    return (pred, mid) if return_intermediates else pred


def int_weights_sha256(q):
    """Fingerprint of the integer arrays the hardware uses."""
    digest = hashlib.sha256()
    for name in LAYERS:
        for k in ("w", "b", "m", "s"):
            digest.update(np.ascontiguousarray(q[f"{name}_{k}"]).tobytes())
    for k in ("fc2_w", "fc2_b"):
        digest.update(np.ascontiguousarray(q[k]).tobytes())
    return digest.hexdigest()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--name", default="fer3_cnnc",
                    help="reads weights/<name>_float.npz, writes weights/<name>_int8.npz")
    args = ap.parse_args()

    f = dict(np.load(float_weights_path(args.name)))
    data = dataset_name(f)
    d = load_dataset(data)
    assert str(f.get("arch", "")) == "cnnC", "not a CNN-C weight file (train.py --arch cnnC)"
    q = quantize_cnn(f, d["x_train"])
    if data != "fer3":
        q["data"] = np.str_(data)          # gen_vectors_cnn / robustness read it
    path = int_weights_path(8, args.name)
    written = save_if_changed(path, q)

    print("=" * 72)
    print("CNN-C quantization, DATA_WIDTH 8, ACC_WIDTH 32")
    print("=" * 72)
    for name in LAYERS:
        m, s = int(q[f"{name}_m"]), int(q[f"{name}_s"])
        print(f"  {name:<4} weights {str(q[f'{name}_w'].shape):<16} s_w {q[f's_{name}_w']:.6g}"
              f"   out scale {q[f's_{name}_out']:.6g}   requantize (acc * {m}) >> {s}"
              f"   bias [{q[f'{name}_b'].min()}, {q[f'{name}_b'].max()}]")
    print(f"  fc2  weights {str(q['fc2_w'].shape):<16} s_w {q['s_fc2_w']:.6g}"
          f"   bias [{q['fc2_b'].min()}, {q['fc2_b'].max()}]")
    n_w = sum(q[f"{n}_w"].size for n in LAYERS) + q["fc2_w"].size
    print(f"  weights {n_w:,} (int8)   saved {path.relative_to(ROOT)}"
          f"{'' if written else '  (unchanged, not rewritten)'}")
    print(f"  sha256 (int data) : {int_weights_sha256(q)}")
    print("  worst-case accumulators: " + ", ".join(
        f"{k} {v.bit_length() + 1} bits" for k, v in acc_bounds().items()) + " (ACC_WIDTH 32)")
    print()
    print(f"  {'split':<6} {'float acc':>10} {'int acc':>10} {'agree':>8}   largest |sum| (conv: after pooling)")
    for split in ("val", "test"):
        x, y = d[f"x_{split}"], d[f"y_{split}"]
        p_float = infer_float(x, f)
        p_int, mid = infer_int_cnn(x, q, return_intermediates=True)
        big = "  ".join(f"{k.split('_')[0]} {np.abs(mid[k]).max():,}"
                        for k in ("c1_pool", "c2_pool", "c3_pool", "fc1_acc", "acc5"))
        print(f"  {split:<6} {(p_float == y).mean():>10.4f} {(p_int == y).mean():>10.4f}"
              f" {(p_float == p_int).mean():>8.4f}   {big}")
    print()
    print_confusion(d["y_val"], infer_int_cnn(d["x_val"], q), d["class_names"], f"{data} val, integer model")


if __name__ == "__main__":
    main()
