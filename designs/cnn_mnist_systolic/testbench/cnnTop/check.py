#!/usr/bin/env python3
"""Request frames for tb_cnnTop and the check of its replies, using tools/host.py and tools/golden.py.

  check.py make  <request.hex>                 write frames, print the frame count
  check.py check <request.hex> <reply.hex>     decode replies, compare with the integer model
Frames: the repository sample digit plus synthetic images (deterministic), then the sample in MC mode.
"""
import sys
from pathlib import Path

import numpy as np

toolsDir = Path(__file__).resolve().parents[2] / "tools"
sys.path.insert(0, str(toolsDir))
import golden  # noqa: E402
import host  # noqa: E402

FRAME = 789


def images():
    sample = golden.normalize(host.loadSample()[0])[0]
    rng = np.random.default_rng(7)
    blobs = []
    for _ in range(3):  #random strokes on a dark background, like a handwritten digit
        canvas = np.zeros((28, 28))
        for _ in range(4):
            r, c = rng.integers(6, 22, size=2)
            canvas[r - 3:r + 3, c - 1:c + 2] = 255
        blobs.append(golden.normalize(canvas.reshape(-1)))
    extreme = np.where(np.arange(784) % 2 == 0, 127, -128)  #largest possible inputs
    return [sample] + blobs + [extreme]


def frames():
    det = [(image, False) for image in images()]
    return det + [(det[0][0], True)]


def make(path):
    data = b"".join(host.buildRequest(image, mc) for image, mc in frames())
    Path(path).write_text("\n".join(f"{b:02x}" for b in data) + "\n")
    print(len(frames()))


def check(requestPath, replyPath):
    params = golden.loadParams()
    reply = bytes(int(line, 16) for line in Path(replyPath).read_text().split())
    offset, errors = 0, 0
    for index, (image, mc) in enumerate(frames()):
        size = host.MC_REPLY if mc else host.DET_REPLY
        count = host.MC_ITERATIONS if mc else 1
        parsed = []
        for _ in range(count):
            parsed.append(host.parseReply(reply[offset:offset + size], mc))
            offset += size
        bad = [r["iteration"] for r in parsed if host.checkReply(params, image, r)]
        for r in parsed:
            for problem in host.checkReply(params, image, r):
                print(f"frame {index} iteration {r['iteration']}: {problem}")
        errors += len(bad)
        first = parsed[0]
        if mc:
            votes = np.bincount([r["prediction"] for r in parsed], minlength=10)
            print(f"frame {index} MC : 50 replies, votes={votes.tolist()}, "
                  f"distinct masks={len({(r['mask1'], r['mask2']) for r in parsed})}, "
                  f"{'match' if not bad else 'MISMATCH'}")
        else:
            print(f"frame {index} det: prediction={first['prediction']} scores={first['scores'][:4]}... "
                  f"{'match' if not bad else 'MISMATCH'}")
    if offset != len(reply):
        print(f"extra reply bytes: {len(reply) - offset}")
        errors += 1
    print("PASS: cnnTop replies match golden.py" if errors == 0 else f"FAIL: {errors} mismatches")
    sys.exit(0 if errors == 0 else 1)


if __name__ == "__main__":
    if sys.argv[1] == "make":
        make(sys.argv[2])
    else:
        check(sys.argv[2], sys.argv[3])
