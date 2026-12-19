#!/usr/bin/env python3
"""Bit-exact integer model of cnnAccel, read from the same .mem files the FPGA uses.

  image  : 784 normalized int8 pixels, real = value/32 (host side: (p/255-0.1307)/0.3081*32, round, clamp)
  conv1  : acc = (bias<<5) + sum(w*x)  (zero padding), requantUsign shift 7 -> 0..255, channel mask, 2x2 max pool
  conv2  : acc = (bias<<5) + sum(w*x)  (unsigned input), requantUsign shift 8 -> 0..255, channel mask, 2x2 max pool
  FC     : score = (bias<<4) + sum(w*x), int32; prediction = first index of the maximum score
Masks: bit c = 1 keeps channel c (deterministic mode uses all ones).

Usage:
  golden.py [--params DIR] --mnist DIR [--count N]   accuracy on the MNIST test set (idx files, .gz allowed)
"""
import argparse
import gzip
from pathlib import Path

import numpy as np

defaultParams = Path(__file__).resolve().parents[1] / "data/mcdc_int8_fixed"
MEAN, STD, SCALE = 0.1307, 0.3081, 32


#########################################
##             Parameters              ##
#########################################
def readLanes(path, tile):
    rows = []
    for line in Path(path).read_text().split():
        value = int(line, 16)
        lanes = [(value >> (8 * l)) & 0xFF for l in range(tile)]
        rows.append([v - 256 if v > 127 else v for v in lanes])
    return np.array(rows, dtype=np.int64)


def tiledWeights(path, outs, terms, tile):
    """Lines (tile, term) -> weight[out][term]."""
    lines = readLanes(path, tile)[:(outs // tile) * terms]
    return lines.reshape(outs // tile, terms, tile).transpose(0, 2, 1).reshape(outs, terms)


def loadParams(paramDir=defaultParams):
    d = Path(paramDir)
    return {
        "w1": tiledWeights(d / "conv1_w.mem", 8, 9, 8).reshape(8, 1, 3, 3),
        "b1": readLanes(d / "conv1_b.mem", 8).reshape(-1)[:8],
        "w2": tiledWeights(d / "conv2_w.mem", 16, 72, 8).reshape(16, 8, 3, 3),
        "b2": readLanes(d / "conv2_b.mem", 8).reshape(-1)[:16],
        "wf": tiledWeights(d / "classifier_w.mem", 10, 784, 5),
        "bf": readLanes(d / "classifier_b.mem", 5).reshape(-1)[:10],
    }


#########################################
##               Model                 ##
#########################################
def normalize(pixels):
    """uint8 pixels (0..255) -> normalized int8 (real = value/32)."""
    x = (np.asarray(pixels, dtype=np.float64) / 255.0 - MEAN) / STD * SCALE
    return np.clip(np.round(x), -128, 127).astype(np.int64)


def conv3x3(x, w, b, biasShift):
    """x[N,C,H,W], w[O,C,3,3] -> acc[N,O,H,W] with zero padding."""
    n, c, h, wd = x.shape
    padded = np.zeros((n, c, h + 2, wd + 2), dtype=np.int64)
    padded[:, :, 1:-1, 1:-1] = x
    acc = np.broadcast_to((b << biasShift)[None, :, None, None], (n, w.shape[0], h, wd)).copy()
    for kr in range(3):
        for kc in range(3):
            acc += np.einsum("nchw,oc->nohw", padded[:, :, kr:kr + h, kc:kc + wd], w[:, :, kr, kc])
    return acc


def requantUsign(acc, shift):
    shifted = (acc + (1 << (shift - 1))) >> shift
    return np.where(acc <= 0, 0, np.minimum(shifted, 255))


def maxPool(x):
    n, c, h, w = x.shape
    return x.reshape(n, c, h // 2, 2, w // 2, 2).max(axis=(3, 5))


def maskBits(mask, channels):
    return np.array([(mask >> c) & 1 for c in range(channels)], dtype=np.int64)


def infer(params, images, mask1=0xFF, mask2=0xFFFF):
    """images[N,784] normalized int8 -> (scores[N,10] int64, prediction[N])."""
    x = np.asarray(images, dtype=np.int64).reshape(-1, 1, 28, 28)
    a1 = requantUsign(conv3x3(x, params["w1"], params["b1"], 5), 7) * maskBits(mask1, 8)[None, :, None, None]
    p1 = maxPool(a1)
    a2 = requantUsign(conv3x3(p1, params["w2"], params["b2"], 5), 8) * maskBits(mask2, 16)[None, :, None, None]
    p2 = maxPool(a2)
    scores = (params["bf"] << 4)[None, :] + p2.reshape(len(x), -1) @ params["wf"].T
    scores = ((scores + (1 << 31)) % (1 << 32)) - (1 << 31)  #int32 wrap, like the 32-bit accumulator
    return scores, np.argmax(scores, axis=1)


#########################################
##               MNIST                 ##
#########################################
def readIdx(path):
    path = Path(path)
    data = gzip.open(path).read() if path.suffix == ".gz" else path.read_bytes()
    dims = data[3]
    shape = [int.from_bytes(data[4 + 4 * i:8 + 4 * i], "big") for i in range(dims)]
    return np.frombuffer(data, dtype=np.uint8, offset=4 + 4 * dims).reshape(shape)


def findIdx(folder, stem):
    for candidate in sorted(Path(folder).rglob(stem + "*")):
        if candidate.is_file() and candidate.suffix in ("", ".gz", ".idx3-ubyte", ".idx1-ubyte"):
            return candidate
    raise FileNotFoundError(f"{stem}* not found under {folder}")


def loadMnistTest(folder):
    images = readIdx(findIdx(folder, "t10k-images"))
    labels = readIdx(findIdx(folder, "t10k-labels"))
    return images.reshape(-1, 784), labels


def main():
    parser = argparse.ArgumentParser(description="Integer model of cnnAccel")
    parser.add_argument("--params", type=Path, default=defaultParams)
    parser.add_argument("--mnist", type=Path, required=True, help="Folder with t10k-images/labels idx files")
    parser.add_argument("--count", type=int, default=10000)
    args = parser.parse_args()
    params = loadParams(args.params)
    images, labels = loadMnistTest(args.mnist)
    images, labels = images[:args.count], labels[:args.count]
    correct = 0
    for start in range(0, len(images), 500):
        _, pred = infer(params, normalize(images[start:start + 500]))
        correct += int(np.sum(pred == labels[start:start + 500]))
    print(f"deterministic accuracy: {correct}/{len(images)} = {100.0 * correct / len(images):.2f}%")


if __name__ == "__main__":
    main()
