#!/usr/bin/env python3
"""
check_classify.py -- second half of tb_video_classify: runs the Python golden model
(quantize.infer_int) on every tile the hardware network read, and checks the hardware
class and the three layer-2 sums (acc2) match exactly. Comparing acc2, not only the
class, catches input errors that happen to give the same class.

    venv/Scripts/python.exe hw/tb/check_classify.py <outdir of tb_video_classify>

Reads <outdir>/runs.txt (run, hardware pred, acc2[0..2]) and <outdir>/tile_run<k>.hex
(2304 raw pixels, the tile RAM at the end of run k). Also checks that the weight files
the hardware loads (test_vectors/fer3_far/*.hex) hold the weights infer_int uses.
"""
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
NAME = "fer3_far"                       # the weights video_vga loads
VEC = ROOT / "test_vectors" / NAME
sys.path.insert(0, str(ROOT / "sw" / "python"))
from quantize import infer_int, int_weights_path   # noqa: E402  (golden model)


def read_hex(path):
    """One hex value per word; '//' comments ($writememh address lines) are skipped."""
    words = []
    for line in path.read_text().splitlines():
        words += line.split("//")[0].split()
    return np.array([int(w, 16) for w in words], dtype=np.int64)


def main():
    out = Path(sys.argv[1])
    q = dict(np.load(int_weights_path(8, NAME)))

    # The hardware ROMs are loaded from these files; they must match the npz.
    for name, key, bits in (("w1", "w1_q", 8), ("b1", "b1_q", 32),
                            ("w2", "w2_q", 8), ("b2", "b2_q", 32)):
        hw = read_hex(VEC / f"{name}.hex")
        ref = q[key].ravel().astype(np.int64) & ((1 << bits) - 1)
        assert np.array_equal(hw, ref), f"{VEC.relative_to(ROOT)}/{name}.hex does not match {key}"

    golden = read_hex(VEC / "imgs_pred.hex")
    fails = 0
    runs = [line.split() for line in (out / "runs.txt").read_text().splitlines() if line]
    for k, hw_pred, *hw_acc2 in runs:
        tile = read_hex(out / f"tile_run{k}.hex")
        assert tile.size == 2304 and tile.min() >= 0 and tile.max() <= 255
        pred, mid = infer_int(tile.astype(np.uint8)[None, :], q, return_intermediates=True)
        pred, acc2 = int(pred[0]), [int(a) for a in mid["acc2"][0]]
        hw_acc2 = [int(a) for a in hw_acc2]
        ok = pred == int(hw_pred) and acc2 == hw_acc2
        fails += not ok
        print(f"{'PASS' if ok else 'FAIL'} run {k}: hardware class {hw_pred} acc2 {hw_acc2}, "
              f"golden model class {pred} acc2 {acc2} (tile mean {tile.mean():.1f})")
    print(f"(the 4 validation images' own classes, imgs_pred.hex: {[int(g) for g in golden]})")
    print("ALL RUNS MATCH" if fails == 0 and runs else f"*** {fails} MISMATCH(ES) ***")
    sys.exit(1 if fails or not runs else 0)


if __name__ == "__main__":
    main()
