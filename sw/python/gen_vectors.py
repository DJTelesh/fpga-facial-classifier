#!/usr/bin/env python3
"""
gen_vectors.py -- dump golden-model values as hex files for the SystemVerilog testbenches.

Reads the integer weights and runs infer_int() on a few VALIDATION images. Never test.
    python sw/python/gen_vectors.py                   # fer3 int8  -> test_vectors/
    python sw/python/gen_vectors.py --bits 16         # fer3 int16 -> test_vectors/int16/
    python sw/python/gen_vectors.py --name fer3_aug   # fer3_aug int8 -> test_vectors/fer3_aug/
Run quantize.py with the same --bits and --name first. (CNN-C: gen_vectors_cnn.py.)
"""
import argparse
import hashlib
from pathlib import Path

import numpy as np

from quantize import (Fmt, dataset_name, infer_int, int_weights_path,  # golden model
                      int_weights_sha256, load_dataset)

ROOT = Path(__file__).resolve().parents[2]
N_IMAGES = 4                            # how many validation images to dump


def write_hex(path, values, bits):
    """One value per line, two's complement, fixed width: -1 -> 'ff' at 8 bits."""
    mask = (1 << bits) - 1
    digits = -(-bits // 4)              # ceil(bits / 4)
    with open(path, "w") as f:
        for v in np.asarray(values).ravel():
            f.write(f"{int(v) & mask:0{digits}x}\n")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bits", type=int, default=8, help="DATA_WIDTH (default 8)")
    ap.add_argument("--name", default="fer3", help="weights/<name>_int<bits>.npz (default fer3)")
    args = ap.parse_args()

    fmt = Fmt(args.bits)
    wpath = int_weights_path(fmt.bits, args.name)
    q = dict(np.load(wpath))
    data = dataset_name(q)                  # fer3, or fer4 for a 4-class model
    d = load_dataset(data)
    assert "arch" not in q, f"{wpath.name} is a CNN: use gen_vectors_cnn.py"
    assert int(q["bits"]) == fmt.bits, f"{wpath.name} was not quantized to {fmt.bits} bits"

    # fer3 int8 stays at the top level so existing testbench paths keep working;
    # other models get their own folder, with the same file names inside.
    out = ROOT / "test_vectors"
    if args.name != "fer3":
        out = out / args.name
    if fmt.bits != 8:
        out = out / f"int{fmt.bits}"
    out.mkdir(parents=True, exist_ok=True)

    # Shared by every test. Row-major: W1[n][i] is on line n*2304 + i.
    write_hex(out / "w1.hex", q["w1_q"], fmt.bits)
    write_hex(out / "b1.hex", q["b1_q"], fmt.acc_width)
    # Row-major like W1: W2[k][j] is on line k*64 + j.
    write_hex(out / "w2.hex", q["w2_q"], fmt.bits)
    write_hex(out / "b2.hex", q["b2_q"], fmt.acc_width)

    # Run the golden model on the first few validation images.
    x = d["x_val"][:N_IMAGES]
    pred, mid = infer_int(x, q, return_intermediates=True)

    for k in range(N_IMAGES):
        write_hex(out / f"img{k}_x.hex",    mid["x_q"][k],  fmt.bits)        # 2304 inputs
        write_hex(out / f"img{k}_acc1.hex", mid["acc1"][k], fmt.acc_width)   # 64 sums
        write_hex(out / f"img{k}_h.hex",    mid["h_q"][k],  fmt.bits)        # 64 activations
        write_hex(out / f"img{k}_acc2.hex", mid["acc2"][k], fmt.acc_width)   # 3 sums
        write_hex(out / f"img{k}_pred.hex", pred[k],        8)               # class 0..2

    # All images in one file, for a single image ROM on the board: image k starts
    # on line k*2304. And the golden class of each image, one per line.
    write_hex(out / "imgs_x.hex",    mid["x_q"], fmt.bits)
    write_hex(out / "imgs_pred.hex", pred,       8)

    # Sanity check one neuron by hand, independently of infer_int's internals.
    n = 0
    by_hand = int(q["b1_q"][n]) + int(np.dot(q["w1_q"][n].astype(np.int64),
                                             mid["x_q"][0].astype(np.int64)))
    assert by_hand == mid["acc1"][0, n], "hand-computed acc1 disagrees with infer_int"

    # Same for one h_q (section 6), with plain Python ints. Use the largest h_q of
    # image 0, so the check covers the multiply and rounding, not just the ReLU.
    m1, s1 = int(q["m1"]), int(q["shift1"])
    n = int(np.argmax(mid["h_q"][0]))
    h_by_hand = (int(mid["acc1"][0, n]) * m1 + (1 << (s1 - 1))) >> s1
    h_by_hand = max(0, min(fmt.h_max, h_by_hand))
    assert h_by_hand == mid["h_q"][0, n], "hand-computed h_q disagrees with infer_int"

    # And one acc2 (layer 2, no requantization): the predicted class of image 0.
    c = int(pred[0])
    acc2_by_hand = int(q["b2_q"][c]) + sum(int(w) * int(h)
                                           for w, h in zip(q["w2_q"][c], mid["h_q"][0]))
    assert acc2_by_hand == mid["acc2"][0, c], "hand-computed acc2 disagrees with infer_int"

    # Record which data and weights these vectors belong to (contract section 8).
    # Same fingerprints quantize.py prints and the contract records.
    data_sha = hashlib.sha256((ROOT / f"{data}.npz").read_bytes()).hexdigest()
    (out / "manifest.txt").write_text(
        f"dataset             : {data}.npz\n"
        f"dataset sha256      : {data_sha}\n"
        f"weights             : weights/{wpath.name}\n"
        f"int weight sha256   : {int_weights_sha256(q)}\n"
        f"DATA_WIDTH          : {fmt.bits}\n"
        f"ACC_WIDTH           : {fmt.acc_width}\n"
        f"images              : x_val[0:{N_IMAGES}]\n"
        f"M1                  : {m1}\n"
        f"S1                  : {s1}\n"
    )

    # The same M1 and S1 as SystemVerilog constants, for `include in a module body,
    # so the RTL and testbenches use the values that belong to these weights.
    (out / "quant_params.svh").write_text(
        f"// Generated by sw/python/gen_vectors.py from weights/{wpath.name} -- do not edit.\n"
        f"// Requantize constants, arithmetic_contract.md section 6.\n"
        f"localparam int M1 = {m1};\n"
        f"localparam int S1 = {s1};\n"
    )
    print(f"wrote vectors for {N_IMAGES} images to {out.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
