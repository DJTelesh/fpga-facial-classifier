import argparse
from pathlib import Path

import torch
import numpy as np
import torch.nn as nn
import torch.nn.functional as F

# python sw/python/train.py                                    -> weights/fer3_float.npz
# python sw/python/train.py --augment --epochs 200 --name fer3_aug -> weights/fer3_aug_float.npz
# python sw/python/train.py --augment --zoom-out 0.6 --epochs 200 --name fer3_far
#                                                          -> weights/fer3_far_float.npz
# python sw/python/train.py --arch cnnC --augment --epochs 200 --name fer3_cnnc
#                                                          -> weights/fer3_cnnc_float.npz
# --data fer4 trains on fer4.npz (fer3 + angry, 4 classes; prepare_data.py --classes 4).
# --shift / --zoom-out widen the augmentation (faces further from the centre / further
# from the camera). Without them --augment is bit-for-bit the fer3_aug training, and
# without --augment / --arch the result is bit-for-bit the original model.
ap = argparse.ArgumentParser()
ap.add_argument("--augment", action="store_true",
                help="train on a new random shifted / zoomed / mirrored / contrast- and "
                     "brightness-changed copy of every image each epoch")
ap.add_argument("--epochs", type=int, default=20)
ap.add_argument("--arch", choices=["mlp", "cnnC"], default="mlp",
                help="mlp: 2304 -> 64 -> 3 (default); cnnC: three 3x3 conv layers in front")
ap.add_argument("--name", default="fer3", help="writes weights/<name>_float.npz")
ap.add_argument("--data", default="fer3",
                help="dataset <data>.npz in the repo root: fer3 (default) or fer4 (+ angry)")
ap.add_argument("--shift", type=int, default=6,
                help="augmentation: largest move, pixels in each direction (default 6)")
ap.add_argument("--zoom-out", type=float, default=None,
                help="augmentation: smallest face size, e.g. 0.6 = a face 0.6x as big "
                     "(further from the camera); default: 0.85 to 1.15 about 1")
args = ap.parse_args()

# paths are relative to the repo root so the script runs from any folder
ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / "weights" / f"{args.name}_float.npz"

torch.manual_seed(0) #same seed -> same weights every run

d = np.load(ROOT / f"{args.data}.npz")
N_CLASSES = len(d["class_names"])                  # 3 for fer3, 4 for fer4

# (x - 128) / 128 puts pixels in [-1, 1). On the FPGA this is just x - 128 as an int8.
x_train = torch.from_numpy((d["x_train"].astype(np.float32) - 128) / 128)
y_train = torch.from_numpy(d["y_train"])
x_val = torch.from_numpy((d["x_val"].astype(np.float32) - 128) / 128)
y_val = torch.from_numpy(d["y_val"])

if args.arch == "mlp":
    model = nn.Sequential(
        #hidden layer: 2304 pixels -> 64 neurons
        nn.Linear(2304, 64),
        nn.ReLU(),

        #output layer: 64 neurons -> one score per class
        nn.Linear(64, N_CLASSES),
    )
else:
    # CNN-C: three 3x3 convolutions (8, 16, 32 filters, zero padding), each followed by
    # ReLU and a 2x2 max-pool (48 -> 24 -> 12 -> 6), then the same two dense layers on
    # the 32 x 6 x 6 = 1152 features. Each filter is used at every position of the image,
    # so a moved face gives moved features instead of a different input.
    model = nn.Sequential(
        nn.Unflatten(1, (1, 48, 48)),
        nn.Conv2d(1, 8, 3, padding=1), nn.ReLU(), nn.MaxPool2d(2),
        nn.Conv2d(8, 16, 3, padding=1), nn.ReLU(), nn.MaxPool2d(2),
        nn.Conv2d(16, 32, 3, padding=1), nn.ReLU(), nn.MaxPool2d(2),
        nn.Flatten(),                                   # channel-major: c*36 + y*6 + x
        nn.Linear(32 * 6 * 6, 64), nn.ReLU(),
        nn.Linear(64, N_CLASSES),
    )
criterion = nn.CrossEntropyLoss()
optimizer = torch.optim.Adam(model.parameters(), lr = 0.001)

# Augmentation. The first layer gives every pixel position its own weights, so a face
# a few pixels off-centre looks like a different input; the camera never lines a face
# up as exactly as FER-2013 does. Training on randomly moved copies of the same images
# teaches the network that a moved face is the same expression. Hardware is unchanged.
SHIFT = args.shift   # up to +/- SHIFT pixels left/right and up/down (6 = 12% of the tile)
ZOOM = 0.15    # face 0.85x to 1.15x as big; with --zoom-out Z: Z to 1.15x
BRIGHT = 40    # up to +/- 40 brightness levels (of 255)
CONTRAST = (0.4, 1.2)   # contrast 0.4x (flatter) to 1.2x, about the image's own mean

def augment(xb):
    """A random new copy of each image: shifted, zoomed, mirrored half the time, flatter
    or stronger contrast, brighter or darker. Gaps at the edges are filled by repeating
    the border pixels."""
    n = len(xb)
    img = xb.view(n, 1, 48, 48)
    if args.zoom_out is None:
        zoom = 1 + (torch.rand(n) * 2 - 1) * ZOOM
    else:       # uniform from zoom_out (small, far away) to 1 + ZOOM
        zoom = args.zoom_out + torch.rand(n) * (1 + ZOOM - args.zoom_out)
    mirror = torch.where(torch.rand(n) < 0.5, -1.0, 1.0)
    # affine_grid: output pixel (x, y) is read from input (a*x + dx, b*y + dy), with the
    # tile running from -1 to 1, so one pixel is 2/48
    theta = torch.zeros(n, 2, 3)
    theta[:, 0, 0] = mirror / zoom
    theta[:, 1, 1] = 1 / zoom
    theta[:, 0, 2] = (torch.rand(n) * 2 - 1) * SHIFT * 2 / 48
    theta[:, 1, 2] = (torch.rand(n) * 2 - 1) * SHIFT * 2 / 48
    grid = F.affine_grid(theta, list(img.shape), align_corners=False)
    img = F.grid_sample(img, grid, padding_mode="border", align_corners=False)
    mean = img.mean(dim=(2, 3), keepdim=True)
    contrast = CONTRAST[0] + torch.rand(n, 1, 1, 1) * (CONTRAST[1] - CONTRAST[0])
    img = mean + (img - mean) * contrast
    img = img + (torch.rand(n, 1, 1, 1) * 2 - 1) * BRIGHT / 128
    return img.clamp(-1, 127 / 128).view(n, 2304)    # pixels stay 0..255

best_val_acc = 0.0
best_state = None

for epoch in range(args.epochs):
    #reshuffle every epoch so batches are different each time
    order = torch.randperm(len(x_train))
    total_loss = 0.0
    for i in range(0, len(x_train), 64):
        idx = order[i:i+64]
        xb = x_train[idx]
        if args.augment:
            xb = augment(xb)
        yb = y_train[idx]
        optimizer.zero_grad()
        loss = criterion(model(xb), yb)
        loss.backward()
        optimizer.step()
        total_loss += loss.item() * len(idx)

    with torch.no_grad():
        if args.arch == "mlp":
            train_acc = (model(x_train).argmax(1) == y_train).float().mean().item()
        else:   # in pieces: the first conv alone is 8 x 48 x 48 values per image
            train_acc = sum((model(x_train[k:k+2048]).argmax(1) == y_train[k:k+2048]).sum().item()
                            for k in range(0, len(x_train), 2048)) / len(x_train)
        val_acc = (model(x_val).argmax(1) == y_val).float().mean().item()

    #keep the weights from the epoch that did best on validation, not the last one
    marker = ""
    if val_acc > best_val_acc:
        best_val_acc = val_acc
        best_state = {k: v.clone() for k, v in model.state_dict().items()}
        marker = "  <- best"
    print(f"{epoch:2d}  loss {total_loss / len(x_train):.4f}  "
          f"train {train_acc:.4f}  val {val_acc:.4f}{marker}")

# the test set is deliberately not touched here -- quantize.py reports it once at the end

# save as plain numpy arrays so quantize.py doesn't need torch. A model trained on another
# dataset records its name, so quantize / gen_vectors / robustness use the same data.
extra = {} if args.data == "fer3" else {"data": np.str_(args.data)}
if args.arch == "mlp":
    np.savez(
        OUT,
        w1=best_state["0.weight"].numpy(),   # (64, 2304)
        b1=best_state["0.bias"].numpy(),     # (64,)
        w2=best_state["2.weight"].numpy(),   # (N_CLASSES, 64)
        b2=best_state["2.bias"].numpy(),     # (N_CLASSES,)
        best_val_acc=best_val_acc,
        **extra,
    )
else:   # read by quantize_cnn.py
    s = {k: v.numpy() for k, v in best_state.items()}
    np.savez(
        OUT,
        arch="cnnC",
        c1_w=s["1.weight"], c1_b=s["1.bias"],      # (8, 1, 3, 3)
        c2_w=s["4.weight"], c2_b=s["4.bias"],      # (16, 8, 3, 3)
        c3_w=s["7.weight"], c3_b=s["7.bias"],      # (32, 16, 3, 3)
        fc1_w=s["11.weight"], fc1_b=s["11.bias"],  # (64, 1152)
        fc2_w=s["13.weight"], fc2_b=s["13.bias"],  # (N_CLASSES, 64)
        best_val_acc=best_val_acc,
        **extra,
    )
print(f"best val acc {best_val_acc:.4f}, saved to {OUT.relative_to(ROOT)}")
