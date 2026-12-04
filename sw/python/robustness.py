#!/usr/bin/env python3
"""
robustness.py -- how the int8 network copes with faces that are not lined up like
FER-2013's, and with no face at all. Software only: runs the golden model (infer_int,
bit-exact with the hardware) on changed copies of the VALIDATION images. Never test.

    python sw/python/robustness.py                  # the hardware's model, fer3
    python sw/python/robustness.py fer3 fer3_aug    # several models side by side

Each name reads weights/<name>_int8.npz (quantize.py --name <name> writes it; for a
CNN, quantize_cnn.py --name <name>).

Tests (one row each; accuracy, then the share of outputs per class smil / neut / surp):
  - aligned: the validation images as they are, plus the confusion matrix
  - shifted 2, 4, 6, 8, 10, 12 pixels down / up / right / left; the edge row or column
    is repeated into the gap (8 pixels = 17% of the tile, 64 screen pixels on the VGA box)
  - zoomed 0.6 / 0.7 / 0.8 / 0.9 / 1.1 / 1.25 about the centre (bilinear; cropped back to
    48 x 48 when larger, padded with the image's mean when smaller). 0.7 = the face
    0.7x as big, as if 1.4x as far from the camera
  - far and off-centre: zoomed 0.8 or 0.7, then shifted 6 pixels in each direction
  - brightness -50 / -25 / +25 / +50 levels; contrast x0.7 / 0.5 / 0.3 about each
    image's mean (clipped to 0..255)
  - no face (2,000 generated tiles each, seed 0): uniform noise; smooth blobs (noise,
    Gaussian blur 3 or 8, random spread 10-60 and level 60-200); brightness gradients
    (linear ramp, random angle, 0.5-4 levels per pixel, level 60-200); flat grey tiles.
    There is no right answer for these: the network has no "no face" class.
"""
import argparse
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageFilter

sys.path.insert(0, str(Path(__file__).resolve().parent))
from quantize import dataset_name, infer_int, int_weights_path, load_dataset   # noqa: E402  (golden model)
from quantize_cnn import infer_int_cnn              # noqa: E402  (golden model, CNN)

ROOT = Path(__file__).resolve().parents[2]
N_FAKE = 2000                      # generated no-face tiles per kind
SHIFTS = (2, 4, 6, 8, 10, 12)


def DIRS(s):
    return (("down", s, 0), ("up", -s, 0), ("right", 0, s), ("left", 0, -s))
FLAT_LEVELS = (0, 40, 80, 128, 170, 210, 255)


def shift(img, dy, dx):
    """Move every image dy pixels down and dx right; repeat the edge into the gap."""
    out = np.roll(np.roll(img, dy, axis=1), dx, axis=2)
    if dy > 0: out[:, :dy, :] = out[:, dy:dy + 1, :]
    if dy < 0: out[:, dy:, :] = out[:, dy - 1:dy, :]
    if dx > 0: out[:, :, :dx] = out[:, :, dx:dx + 1]
    if dx < 0: out[:, :, dx:] = out[:, :, dx - 1:dx]
    return out


def zoom(img, f):
    """Scale each image by f about its centre, back to 48 x 48."""
    out = []
    for im in img:
        n = int(round(48 * f))
        big = np.array(Image.fromarray(im).resize((n, n), Image.BILINEAR))
        if n >= 48:
            o = (n - 48) // 2
            out.append(big[o:o + 48, o:o + 48])
        else:
            canvas = np.full((48, 48), int(im.mean()), np.uint8)
            o = (48 - n) // 2
            canvas[o:o + n, o:o + n] = big
            out.append(canvas)
    return np.stack(out)


def no_face_sets():
    """Generated tiles with no face. Same generator order and seed every run."""
    rng = np.random.default_rng(0)
    sets = {"no face: uniform noise": rng.uniform(0, 255, (N_FAKE, 2304))}
    for r in (3, 8):
        tiles = []
        for _ in range(N_FAKE):
            im = Image.fromarray(rng.uniform(0, 255, (48, 48)).astype(np.uint8))
            a = np.asarray(im.filter(ImageFilter.GaussianBlur(r)), np.float64)
            a = (a - a.mean()) / (a.std() + 1e-6) * rng.uniform(10, 60) + rng.uniform(60, 200)
            tiles.append(a.ravel())
        sets[f"no face: smooth blobs, blur {r}"] = np.array(tiles)
    yy, xx = np.mgrid[0:48, 0:48]
    angle, slope, level = (rng.uniform(0, 6.28, N_FAKE), rng.uniform(0.5, 4, N_FAKE),
                           rng.uniform(60, 200, N_FAKE))
    sets["no face: brightness gradients"] = np.array(
        [(np.cos(a) * (xx - 24) + np.sin(a) * (yy - 24)) * s + m
         for a, s, m in zip(angle, slope, level)]).reshape(N_FAKE, -1)
    return sets


def tests(d):
    """(label, images 0..255 as [N, 2304], labels or None) for every test."""
    x = d["x_val"]
    y = d["y_val"]
    img = x.reshape(-1, 48, 48)
    xf = x.astype(np.float64)
    out = [("aligned", x, y)]
    for s in SHIFTS:
        for name, dy, dx in DIRS(s):
            out.append((f"shift {s} px {name}", shift(img, dy, dx).reshape(len(x), -1), y))
    for f in (0.6, 0.7, 0.8, 0.9, 1.1, 1.25):
        out.append((f"zoom x{f}", zoom(img, f).reshape(len(x), -1), y))
    for f in (0.8, 0.7):
        small = zoom(img, f)
        for name, dy, dx in DIRS(6):
            out.append((f"far: zoom x{f} + 6 px {name}", shift(small, dy, dx).reshape(len(x), -1), y))
    for b in (-50, -25, 25, 50):
        out.append((f"brightness {b:+d}", xf + b, y))
    m = xf.mean(1, keepdims=True)
    for c in (0.7, 0.5, 0.3):
        out.append((f"contrast x{c}", m + (xf - m) * c, y))
    for label, tiles in no_face_sets().items():
        out.append((label, tiles, None))
    for lv in FLAT_LEVELS:
        out.append((f"no face: flat grey {lv}", np.full((1, 2304), lv, np.float64), None))
    return out


def predict(q, imgs):
    infer = infer_int_cnn if "arch" in q else infer_int
    return infer(np.clip(np.round(imgs), 0, 255).astype(np.uint8).reshape(len(imgs), -1), q)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("names", nargs="*", default=["fer3"],
                    help="models: weights/<name>_int8.npz (default fer3)")
    args = ap.parse_args()

    models = {n: dict(np.load(int_weights_path(8, n))) for n in args.names}
    datas = {dataset_name(q) for q in models.values()}
    assert len(datas) == 1, f"models trained on different datasets {datas}: compare one at a time"
    d = load_dataset(datas.pop())
    names = [str(n)[:4] for n in d["class_names"]]
    k = len(names)                          # 3 (fer3) or 4 (fer4)

    col = 28
    print(f"{'validation images (1,245) / generated tiles':<34}"
          + "".join(f"{n:>{col}}" for n in models))
    print(f"{'':<34}" + "".join(f"{'acc   ' + ' / '.join(names):>{col}}" for _ in models))
    shift_acc = {n: {} for n in models}
    far_acc = {n: {} for n in models}
    confusion = {}
    for label, imgs, y in tests(d):
        row = f"{label:<34}"
        for n, q in models.items():
            p = predict(q, imgs)
            share = np.bincount(p, minlength=k) / len(p)
            acc = f"{(p == y).mean():.3f}" if y is not None else "  -  "
            if len(p) == 1:         # one flat tile: just the class
                row += f"{names[int(p[0])]:>{col}}"
            else:
                row += f"{acc + '  ' + ' / '.join(f'{v:.2f}' for v in share):>{col}}"
            if label.startswith("shift"):
                shift_acc[n].setdefault(int(label.split()[1]), []).append((p == y).mean())
            if label.startswith("far"):
                far_acc[n].setdefault(label.split()[2], []).append((p == y).mean())
            if label == "aligned":
                confusion[n] = np.zeros((k, k), int)
                np.add.at(confusion[n], (y, p), 1)
        print(row)

    print("\nshift, mean of the 4 directions")
    for s in SHIFTS:
        print(f"  {s} px{'':<{29 - len(str(s))}}" + "".join(f"{np.mean(shift_acc[n][s]):>{col}.3f}" for n in models))
    print("far and off-centre (zoomed, then shifted 6 px), mean of the 4 directions")
    for f in ("x0.8", "x0.7"):
        print(f"  zoom {f}{'':<23}" + "".join(f"{np.mean(far_acc[n][f]):>{col}.3f}" for n in models))
    print("\nconfusion, aligned (rows true, columns predicted: " + " / ".join(names) + ")")
    for n in models:
        print(f"  {n}: " + "   ".join(f"{names[i]} {confusion[n][i]}" for i in range(k)))
    print(f"chance = {1 / k:.3f}")


if __name__ == "__main__":
    main()
