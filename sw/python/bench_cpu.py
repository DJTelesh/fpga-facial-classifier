#!/usr/bin/env python3
"""
bench_cpu.py -- time one-image inference on this PC (PyTorch float, the numpy int8
golden models, and plain-Python loops with the same int8 arithmetic as the FPGA) and
compare with the FPGA's measured cycle counts at 50 MHz.

    python sw/python/bench_cpu.py

Uses the 4-class board models (fer4_far MLP, fer4_cnnc_far10 CNN). Checks first that
the PyTorch models agree with the float reference and that the plain-Python versions
give the golden model's classes. About a minute.
"""
import os, sys, time, statistics
import numpy as np
import torch
from torch import nn

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(REPO, "sw", "python"))
from quantize import infer_int                      # noqa: E402
from quantize_cnn import infer_int_cnn              # noqa: E402

d = np.load(REPO + "/fer4.npz")
x = d["x_val"].reshape(len(d["x_val"]), -1).astype(np.uint8)
mf = dict(np.load(REPO + "/weights/fer4_far_float.npz"))
mq = dict(np.load(REPO + "/weights/fer4_far_int8.npz"))
cf = dict(np.load(REPO + "/weights/fer4_cnnc_far10_float.npz"))
cq = dict(np.load(REPO + "/weights/fer4_cnnc_far10_int8.npz"))

FPGA = {"MLP": 147_917 / 50e6, "CNN": 1_674_323 / 50e6}


def timeit(fn, n, warm=5):
    for _ in range(warm):
        fn()
    t = []
    for _ in range(n):
        t0 = time.perf_counter(); fn(); t.append(time.perf_counter() - t0)
    return statistics.median(t)


# ---- PyTorch float models (the architectures in train.py)
mlp = nn.Sequential(nn.Linear(2304, 64), nn.ReLU(), nn.Linear(64, 4)).eval()
with torch.no_grad():
    mlp[0].weight.copy_(torch.tensor(mf["w1"])); mlp[0].bias.copy_(torch.tensor(mf["b1"]))
    mlp[2].weight.copy_(torch.tensor(mf["w2"])); mlp[2].bias.copy_(torch.tensor(mf["b2"]))
cnn = nn.Sequential(
    nn.Conv2d(1, 8, 3, padding=1), nn.ReLU(), nn.MaxPool2d(2),
    nn.Conv2d(8, 16, 3, padding=1), nn.ReLU(), nn.MaxPool2d(2),
    nn.Conv2d(16, 32, 3, padding=1), nn.ReLU(), nn.MaxPool2d(2),
    nn.Flatten(), nn.Linear(32 * 6 * 6, 64), nn.ReLU(), nn.Linear(64, 4)).eval()
with torch.no_grad():
    for i, n in ((0, "c1"), (3, "c2"), (6, "c3"), (10, "fc1"), (12, "fc2")):
        cnn[i].weight.copy_(torch.tensor(cf[n + "_w"])); cnn[i].bias.copy_(torch.tensor(cf[n + "_b"]))

xt = (torch.tensor(x[:1], dtype=torch.float32) - 128) / 128
xt4 = xt.reshape(1, 1, 48, 48)

# sanity: torch matches the numpy float reference on 200 images
from quantize import infer_float                    # noqa: E402
from quantize_cnn import infer_float as infer_float_cnn  # noqa: E402
xb = (torch.tensor(x[:200], dtype=torch.float32) - 128) / 128
with torch.inference_mode():
    assert (mlp(xb).argmax(1).numpy() == infer_float(x[:200], mf)).mean() > 0.99
    assert (cnn(xb.reshape(-1, 1, 48, 48)).argmax(1).numpy() == infer_float_cnn(x[:200], cf)).mean() > 0.99


# ---- plain Python (lists and loops, no numpy), int8, same arithmetic as the FPGA
def py_mlp(img, W1, B1, W2, B2, m1, s1):
    xq = [p - 128 for p in img]
    h = []
    for w, b in zip(W1, B1):
        acc = b
        for a, ww in zip(xq, w):
            acc += a * ww
        h.append(min(max((acc * m1 + (1 << (s1 - 1))) >> s1, 0), 127))
    out = []
    for w, b in zip(W2, B2):
        acc = b
        for a, ww in zip(h, w):
            acc += a * ww
        out.append(acc)
    return out.index(max(out))


def py_conv_pool(a, C, H, W, B, m, s):
    out = []
    for co in range(len(W)):
        wc, plane = W[co], []
        for Y in range(H // 2):
            row = []
            for X in range(H // 2):
                best = None
                for i in (0, 1):
                    for j in (0, 1):
                        acc = B[co]
                        for ci in range(C):
                            ac, wk = a[ci], wc[ci]
                            for ky in range(3):
                                yy = 2 * Y + i + ky - 1
                                if 0 <= yy < H:
                                    r, wr = ac[yy], wk[ky]
                                    for kx in range(3):
                                        xx = 2 * X + j + kx - 1
                                        if 0 <= xx < H:
                                            acc += r[xx] * wr[kx]
                        best = acc if best is None or acc > best else best
                row.append(min(max((best * m + (1 << (s - 1))) >> s, 0), 127))
            plane.append(row)
        out.append(plane)
    return out


def py_cnn(img, q):
    a = [[[img[y * 48 + xx] - 128 for xx in range(48)] for y in range(48)]]
    C, H = 1, 48
    for n in ("c1", "c2", "c3"):
        W = q[n + "_w"].tolist()
        a = py_conv_pool(a, C, H, W, q[n + "_b"].tolist(), int(q[n + "_m"]), int(q[n + "_s"]))
        C, H = len(W), H // 2
    flat = [v for plane in a for row in plane for v in row]
    m, s = int(q["fc1_m"]), int(q["fc1_s"])
    h = []
    for w, b in zip(q["fc1_w"].tolist(), q["fc1_b"].tolist()):
        acc = b
        for u, ww in zip(flat, w):
            acc += u * ww
        h.append(min(max((acc * m + (1 << (s - 1))) >> s, 0), 127))
    out = []
    for w, b in zip(q["fc2_w"].tolist(), q["fc2_b"].tolist()):
        acc = b
        for u, ww in zip(h, w):
            acc += u * ww
        out.append(acc)
    return out.index(max(out))


img = x[0].tolist()
mlp_args = (mq["w1_q"].tolist(), mq["b1_q"].tolist(), mq["w2_q"].tolist(), mq["b2_q"].tolist(),
            int(mq["m1"]), int(mq["shift1"]))
# plain Python must agree with the golden model (and so with the FPGA)
for k in range(4):
    assert py_mlp(x[k].tolist(), *mlp_args) == infer_int(x[k:k + 1], mq)[0]
assert py_cnn(img, cq) == infer_int_cnn(x[:1], cq)[0]

res = {}
with torch.inference_mode():
    res[("MLP", "PyTorch float, 1 image")] = timeit(lambda: mlp(xt), 2000)
    res[("CNN", "PyTorch float, 1 image")] = timeit(lambda: cnn(xt4), 500)
    torch.set_num_threads(1)
    res[("MLP", "PyTorch float, 1 image, 1 thread")] = timeit(lambda: mlp(xt), 2000)
    res[("CNN", "PyTorch float, 1 image, 1 thread")] = timeit(lambda: cnn(xt4), 500)
    torch.set_num_threads(20)
    xbig = (torch.tensor(x[:1000], dtype=torch.float32) - 128) / 128
    res[("MLP", "PyTorch float, batch of 1000 (per image)")] = timeit(lambda: mlp(xbig), 50) / 1000
    res[("CNN", "PyTorch float, batch of 1000 (per image)")] = timeit(lambda: cnn(xbig.reshape(-1, 1, 48, 48)), 10) / 1000
res[("MLP", "numpy int8 golden model, 1 image")] = timeit(lambda: infer_int(x[:1], mq), 1000)
res[("CNN", "numpy int8 golden model, 1 image")] = timeit(lambda: infer_int_cnn(x[:1], cq), 200)
res[("MLP", "plain Python int8, 1 image")] = timeit(lambda: py_mlp(img, *mlp_args), 10, warm=1)
res[("CNN", "plain Python int8, 1 image")] = timeit(lambda: py_cnn(img, cq), 3, warm=1)

print(f"torch {torch.__version__}, threads {torch.get_num_threads()}")
for net in ("MLP", "CNN"):
    print(f"\n{net}: FPGA {FPGA[net]*1e3:.3f} ms per image")
    for (n, what), t in res.items():
        if n == net:
            r = t / FPGA[net]
            rel = f"FPGA {r:.1f}x faster" if r >= 1 else f"PC {1/r:.1f}x faster"
            print(f"  {what:45s} {t*1e3:10.4f} ms   {rel}")
