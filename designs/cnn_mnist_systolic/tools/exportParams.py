#!/usr/bin/env python3
"""Export the trained MCDC int8 CNN (.pt) to the paramMEM .mem files used by cnnAccel.

Model: conv1 1->8 (3x3), conv2 8->16 (3x3), classifier 784->10 (designs/cnn_mnist/models/mcdc_int8_fixed).
Weights and biases are quantized to int8 Q1.7 (round, clamp -128..127), as in models/dropChannel/export_Parameter.py.

Output files (names fixed by cnnAccel.sv):
  conv1_w.mem, conv2_w.mem : line = output tile (8 channels), term = inChannel*9 + kernelRow*3 + kernelCol
  classifier_w.mem         : line = output tile (5 outputs), term = input index (torch flatten order c*49+h*7+w)
  *_b.mem                  : line = output tile; at least two lines (XPM minimum depth)
  Lane 0 is the LSB of each word, so the last lane is written first on a hex line.

PyTorch is not required: the .pt zip archive is read with pickle + numpy.
Usage: exportParams.py [--model PATH] [--out-dir DIR]
"""
import argparse
import pickle
import zipfile
from pathlib import Path

import numpy as np

repoRoot = Path(__file__).resolve().parents[3]
defaultModel = repoRoot / "designs/cnn_mnist/models/mcdc_int8_fixed/MCDC_int8_Fixed.pt"
defaultOut = Path(__file__).resolve().parents[1] / "data/mcdc_int8_fixed"

weightFrac = 7
shapes = {
    "conv1.weight": (8, 1, 3, 3), "conv1.bias": (8,),
    "conv2.weight": (16, 8, 3, 3), "conv2.bias": (16,),
    "classifier.weight": (10, 784), "classifier.bias": (10,),
}
convTile, fcTile = 8, 5

#########################################
##        .pt reader (no torch)        ##
#########################################
storageTypes = {"FloatStorage": np.float32, "DoubleStorage": np.float64, "HalfStorage": np.float16,
                "LongStorage": np.int64, "IntStorage": np.int32, "ShortStorage": np.int16,
                "CharStorage": np.int8, "ByteStorage": np.uint8, "BoolStorage": np.bool_}


class _Storage:
    def __init__(self, dtype, key):
        self.dtype, self.key = dtype, key


def _rebuildTensor(storage, offset, size, stride, *unused):
    data = storage.array
    itemStride = tuple(s * data.itemsize for s in stride)
    view = np.lib.stride_tricks.as_strided(data[offset:], shape=tuple(size), strides=itemStride)
    return np.array(view)


class _Unpickler(pickle.Unpickler):
    def __init__(self, file, archive, prefix):
        super().__init__(file)
        self.archive, self.prefix = archive, prefix

    def find_class(self, module, name):
        if module == "torch._utils" and name == "_rebuild_tensor_v2":
            return _rebuildTensor
        if module == "torch" and name in storageTypes:
            return storageTypes[name]
        if module == "collections" and name == "OrderedDict":
            import collections
            return collections.OrderedDict
        if module == "torch" and name == "device":
            return str
        return super().find_class(module, name)

    def persistent_load(self, pid):
        #('storage', storage_type, key, location, numel)
        _, dtype, key, _, _ = pid
        storage = _Storage(dtype, key)
        raw = self.archive.read(f"{self.prefix}/data/{key}")
        storage.array = np.frombuffer(raw, dtype=np.dtype(dtype).newbyteorder("<"))
        return storage


def loadCheckpoint(path):
    with zipfile.ZipFile(path) as archive:
        pklName = next(n for n in archive.namelist() if n.endswith("data.pkl"))
        prefix = pklName[:-len("/data.pkl")]
        with archive.open(pklName) as f:
            checkpoint = _Unpickler(f, archive, prefix).load()
    if isinstance(checkpoint, dict):
        for key in ("model_state_dict", "state_dict"):
            if key in checkpoint:
                checkpoint = checkpoint[key]
                break
    return {k[len("module."):] if k.startswith("module.") else k: v for k, v in checkpoint.items()}


#########################################
##         Quantize and  pack          ##
#########################################
def quantize(x):
    return np.clip(np.round(x * (1 << weightFrac)), -128, 127).astype(np.int64)


def word(values):
    """Pack signed int8 lanes into one hex line, lane 0 in the low byte."""
    return "".join(f"{int(v) & 0xFF:02X}" for v in reversed(list(values)))


def weightLines(weight2d, tile):
    """weight2d[out][term] -> one line per (tile, term)."""
    outs, terms = weight2d.shape
    return [word(weight2d[t:t + tile, term]) for t in range(0, outs, tile) for term in range(terms)]


def biasLines(bias, tile):
    lines = [word(bias[t:t + tile]) for t in range(0, len(bias), tile)]
    while len(lines) < 2:
        lines.append(word([0] * tile))
    return lines


def export(modelPath, outDir):
    state = loadCheckpoint(modelPath)
    q = {}
    for name, shape in shapes.items():
        if name not in state:
            raise KeyError(f"{modelPath} has no '{name}' (keys: {list(state)})")
        if tuple(state[name].shape) != shape:
            raise ValueError(f"{name} shape {tuple(state[name].shape)}, expected {shape}")
        q[name] = quantize(state[name].astype(np.float64))
    files = {
        "conv1_w.mem": weightLines(q["conv1.weight"].reshape(8, -1), convTile),
        "conv1_b.mem": biasLines(q["conv1.bias"], convTile),
        "conv2_w.mem": weightLines(q["conv2.weight"].reshape(16, -1), convTile),
        "conv2_b.mem": biasLines(q["conv2.bias"], convTile),
        "classifier_w.mem": weightLines(q["classifier.weight"], fcTile),
        "classifier_b.mem": biasLines(q["classifier.bias"], fcTile),
    }
    outDir.mkdir(parents=True, exist_ok=True)
    for name, lines in files.items():
        (outDir / name).write_text("\n".join(lines) + "\n")
        print(f"{name:18s} {len(lines):5d} lines")
    for name in shapes:
        clipped = int(np.sum(np.abs(state[name] * (1 << weightFrac)) > 127.5))
        print(f"{name:18s} int8 range {q[name].min():4d}..{q[name].max():4d}, clipped {clipped}")
    print(f"written to {outDir}")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--model", type=Path, default=defaultModel)
    parser.add_argument("--out-dir", type=Path, default=defaultOut)
    args = parser.parse_args()
    export(args.model, args.out_dir)


if __name__ == "__main__":
    main()
