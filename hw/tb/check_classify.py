#!/usr/bin/env python3
"""
check_classify.py -- second half of tb_video_classify: runs the Python golden models
on every tile the hardware networks read, and checks the hardware class and all the
final sums match exactly. Comparing the sums, not only the class, catches input errors
that happen to give the same class.

    venv/Scripts/python.exe hw/tb/check_classify.py <outdir of tb_video_classify>

Dense network (quantize.infer_int): <outdir>/runs.txt (run, hardware pred, layer-2 sums
acc2, one per class) and <outdir>/tile_run<k>.hex (2304 raw pixels, the tile RAM at the end of
run k).
CNN (quantize_cnn.infer_int_cnn): <outdir>/cnn_runs.txt (run, hardware pred, fc2 sums
acc5, one per class) and <outdir>/cnn_run<k>.hex (2304 words, the CNN's in RAM = its copy of the
tile, pixel - 128).
Also checks that the weight files the hardware loads (test_vectors/fer4_far/*.hex and
test_vectors/fer4_cnnc_far10/*.hex) hold the weights the golden models use.
"""
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
NAME = "fer4_far"                       # the dense network's weights in video_vga
CNN_NAME = "fer4_cnnc_far10"            # the CNN's
VEC = ROOT / "test_vectors" / NAME
CNN_VEC = ROOT / "test_vectors" / CNN_NAME
sys.path.insert(0, str(ROOT / "sw" / "python"))
from quantize import infer_int, int_weights_path   # noqa: E402  (golden models)
from quantize_cnn import LAYERS, infer_int_cnn     # noqa: E402


def read_hex(path):
    """One hex value per word; '//' comments ($writememh address lines) are skipped."""
    words = []
    for line in path.read_text().splitlines():
        words += line.split("//")[0].split()
    return np.array([int(w, 16) for w in words], dtype=np.int64)


def check_files(vec, q, files):
    """The hardware ROMs are loaded from these files; they must match the npz."""
    for name, key, bits in files:
        hw = read_hex(vec / f"{name}.hex")
        ref = q[key].ravel().astype(np.int64) & ((1 << bits) - 1)
        assert np.array_equal(hw, ref), f"{vec.relative_to(ROOT)}/{name}.hex does not match {key}"


def check_runs(out, runs_file, tile_file, model, sums, as_pixels):
    """Golden model on each dumped tile; returns the number of mismatching runs."""
    fails = 0
    runs = [line.split() for line in (out / runs_file).read_text().splitlines() if line]
    for k, hw_pred, *hw_sums in runs:
        tile = as_pixels(read_hex(out / tile_file.format(k)))
        assert tile.size == 2304 and tile.min() >= 0 and tile.max() <= 255
        pred, mid = model(tile.astype(np.uint8)[None, :])
        pred, ref = int(pred[0]), [int(a) for a in mid[sums][0]]
        hw_sums = [int(a) for a in hw_sums]
        ok = pred == int(hw_pred) and ref == hw_sums
        fails += not ok
        print(f"{'PASS' if ok else 'FAIL'} run {k}: hardware class {hw_pred} {sums} {hw_sums}, "
              f"golden model class {pred} {sums} {ref} (tile mean {tile.mean():.1f})")
    return fails, len(runs)


def main():
    out = Path(sys.argv[1])

    q = dict(np.load(int_weights_path(8, NAME)))
    check_files(VEC, q, (("w1", "w1_q", 8), ("b1", "b1_q", 32),
                         ("w2", "w2_q", 8), ("b2", "b2_q", 32)))
    qc = dict(np.load(int_weights_path(8, CNN_NAME)))
    check_files(CNN_VEC, qc, [(f"{n}_{k}", f"{n}_{k}", 8 if k == "w" else 32)
                              for n in LAYERS + ("fc2",) for k in ("w", "b")])

    print(f"Dense network ({NAME}):")
    fails, n = check_runs(out, "runs.txt", "tile_run{}.hex",
                          lambda x: infer_int(x, q, return_intermediates=True), "acc2",
                          lambda raw: raw)
    print(f"CNN ({CNN_NAME}):")
    cfails, cn = check_runs(out, "cnn_runs.txt", "cnn_run{}.hex",
                            lambda x: infer_int_cnn(x, qc, return_intermediates=True), "acc5",
                            lambda xq: xq ^ 0x80)              # pixel - 128 -> pixel
    print(f"(the 4 validation images' own classes: dense "
          f"{[int(g) for g in read_hex(VEC / 'imgs_pred.hex')]}, CNN "
          f"{[int(g) for g in read_hex(CNN_VEC / 'imgs_pred.hex')]})")
    ok = fails == 0 and cfails == 0 and n > 0 and cn > 0
    print("ALL RUNS MATCH" if ok else f"*** {fails + cfails} MISMATCH(ES), {n} + {cn} runs ***")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
