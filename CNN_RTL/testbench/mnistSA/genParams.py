#!/usr/bin/env python3
"""Random int8 parameter files in the paramMEM layout used by mnistBRAMTOP.

Shapes: conv1 1->8 (3x3), conv2 8->16 (3x3), classifier 784->10, conv tile 8, FC tile 5.
Lane 0 is the LSB of each word, so the last lane is written first on a hex line.
Usage: genParams.py <outDir> [seed]
"""
import os
import random
import sys


def word(values):
    """Pack signed int8 lanes into one hex line, lane 0 in the low byte."""
    return "".join(f"{v & 0xFF:02X}" for v in reversed(values))


def tiled(outChannels, kernelTerms, tile, rng, low, high):
    lines = []
    for t in range(outChannels // tile):
        for _ in range(kernelTerms):
            lines.append(word([rng.randint(low, high) for _ in range(tile)]))
    return lines


def bias(outChannels, tile, rng):
    lines = [word([rng.randint(-128, 127) for _ in range(tile)]) for _ in range((outChannels + tile - 1) // tile)]
    while len(lines) < 2:  # XPM memories need at least two words
        lines.append(word([0] * tile))
    return lines


def main():
    outDir = sys.argv[1]
    rng = random.Random(int(sys.argv[2]) if len(sys.argv) > 2 else 1)
    os.makedirs(outDir, exist_ok=True)
    files = {
        "conv1_w.mem": tiled(8, 1 * 9, 8, rng, -64, 63),
        "conv1_b.mem": bias(8, 8, rng),
        "conv2_w.mem": tiled(16, 8 * 9, 8, rng, -24, 23),
        "conv2_b.mem": bias(16, 8, rng),
        "classifier_w.mem": tiled(10, 784, 5, rng, -16, 15),
        "classifier_b.mem": bias(10, 5, rng),
    }
    for name, lines in files.items():
        with open(os.path.join(outDir, name), "w") as f:
            f.write("\n".join(lines) + "\n")


if __name__ == "__main__":
    main()
