#!/usr/bin/env python3
"""PC side of the Nexys A7 test: send MNIST images over USB-UART and check the board's answers.

Protocol (cnnTop.sv):
  request : A5 5A cmd, 784 normalized int8 pixels, sum16(cmd + pixels) little endian
            cmd 03 = one deterministic inference, cmd 04 = 50 MC-dropout inferences
  reply 03: 5A A5 status prediction scores[10](int32 LE) sum16(status..scores) LE            (46 bytes)
  reply 04: 5A A6 status iteration prediction mask1 mask2(LE) scores[10] sum16(status..scores) (50 bytes) x 50
  status  : 00 ok, E1 checksum/image error, E2 UART framing error, E3 timeout, E4 bad command

Every reply is compared bit-exactly with golden.py (same .mem files), and the prediction with the label.
MC replies are checked with the masks the board reports.

Usage (needs pyserial: pip install pyserial):
  host.py --port COM5 --mnist DIR [--count 100] [--mc 5]
  host.py --port COM5 --sample          one built-in image, no dataset needed
"""
import argparse
import struct
import sys
import time
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import golden  # noqa: E402

BAUD = 8_000_000
DET_REPLY, MC_REPLY, MC_ITERATIONS = 46, 50, 50
STATUS_TEXT = {0x00: "ok", 0xE1: "checksum/image error", 0xE2: "UART framing error",
               0xE3: "timeout", 0xE4: "bad command"}
sampleFile = Path(__file__).resolve().parents[3] / "boards/nexysA7/testbench/mnistBRAM/mnist_sample.mem"


#########################################
##              Protocol               ##
#########################################
def buildRequest(image, mc=False):
    """image: 784 normalized int8 values -> request bytes."""
    command = 4 if mc else 3
    payload = bytes(int(v) & 0xFF for v in image)
    if len(payload) != 784:
        raise ValueError("image must have 784 pixels")
    checksum = (command + sum(payload)) & 0xFFFF
    return bytes([0xA5, 0x5A, command]) + payload + struct.pack("<H", checksum)


def parseReply(frame, mc=False):
    """One reply frame -> dict(status, iteration, prediction, mask1, mask2, scores). Raises on a bad frame."""
    if mc:
        if len(frame) != MC_REPLY or frame[0:2] != b"\x5a\xa6":
            raise ValueError(f"bad MC reply header/length: {frame[:4].hex()} ({len(frame)} bytes)")
        status, iteration, prediction, mask1 = frame[2], frame[3], frame[4], frame[5]
        mask2 = frame[6] | (frame[7] << 8)
        body, scoreBytes = frame[2:48], frame[8:48]
    else:
        if len(frame) != DET_REPLY or frame[0:2] != b"\x5a\xa5":
            raise ValueError(f"bad reply header/length: {frame[:4].hex()} ({len(frame)} bytes)")
        status, iteration, prediction, mask1, mask2 = frame[2], 0, frame[3], 0xFF, 0xFFFF
        body, scoreBytes = frame[2:44], frame[4:44]
    checksum = struct.unpack("<H", frame[-2:])[0]
    if checksum != sum(body) & 0xFFFF:
        raise ValueError(f"reply checksum mismatch: got {checksum:04x}, expected {sum(body) & 0xFFFF:04x}")
    return {"status": status, "iteration": iteration, "prediction": prediction,
            "mask1": mask1, "mask2": mask2, "scores": list(struct.unpack("<10i", scoreBytes))}


def checkReply(params, image, reply):
    """Compare one parsed reply with the integer model. Returns a list of problems (empty = exact match)."""
    if reply["status"] != 0:
        return [f"status {reply['status']:02X} ({STATUS_TEXT.get(reply['status'], '?')})"]
    scores, pred = golden.infer(params, [image], reply["mask1"], reply["mask2"])
    problems = []
    if list(scores[0]) != reply["scores"]:
        problems.append(f"scores board={reply['scores']} model={list(scores[0])}")
    if int(pred[0]) != reply["prediction"]:
        problems.append(f"prediction board={reply['prediction']} model={int(pred[0])}")
    return problems


#########################################
##            Serial  link             ##
#########################################
def findPort():
    """Pick the Nexys A7 USB-UART (FTDI/Digilent) when exactly one candidate is present."""
    from serial.tools import list_ports
    ports = list(list_ports.comports())
    for p in ports:
        print(f"  found {p.device}: {p.description} ({p.manufacturer}, {p.hwid})")
    candidates = [p.device for p in ports if "0403:" in (p.hwid or "").upper()
                  or "FTDI" in f"{p.manufacturer} {p.description}".upper()
                  or "DIGILENT" in f"{p.manufacturer} {p.description}".upper()]
    if len(candidates) != 1:
        raise SystemExit(f"--port auto: expected one FTDI/Digilent port, found {candidates or 'none'}; pass --port COMx")
    print(f"  using {candidates[0]}")
    return candidates[0]


class Board:
    def __init__(self, port, timeout=2.0):
        import serial  # pyserial
        if port == "auto":
            port = findPort()
        self.link = serial.Serial(port, BAUD, timeout=timeout)
        time.sleep(0.1)
        self.link.reset_input_buffer()

    def readExact(self, count):
        data = self.link.read(count)
        if len(data) != count:
            raise TimeoutError(f"expected {count} bytes, got {len(data)}: {data.hex()}")
        return data

    def infer(self, image, mc=False):
        self.link.reset_input_buffer()
        self.link.write(buildRequest(image, mc))
        if not mc:
            return [parseReply(self.readExact(DET_REPLY))]
        first = self.readExact(4)
        if first[1] == 0xA5:  #error replies always use the short frame
            return [parseReply(first + self.readExact(DET_REPLY - 4))]
        replies = [parseReply(first + self.readExact(MC_REPLY - 4), mc=True)]
        if replies[0]["status"] != 0:  #the board stops after an error frame
            return replies
        return replies + [parseReply(self.readExact(MC_REPLY), mc=True) for _ in range(MC_ITERATIONS - 1)]


#########################################
##                Main                 ##
#########################################
def loadSample():
    pixels = [int(line, 16) for line in sampleFile.read_text().split()]
    return np.array(pixels, dtype=np.uint8).reshape(1, 784), None


def asciiImage(pixels):
    rows = np.asarray(pixels).reshape(28, 28)
    return "\n".join("".join(" .:-=+*#%@"[min(9, int(p) // 26)] for p in row) for row in rows)


def main():
    parser = argparse.ArgumentParser(description="Nexys A7 cnnAccel test over UART")
    parser.add_argument("--port", required=True, help="COM port of the Nexys A7 USB-UART (COM5, /dev/ttyUSB1) or auto")
    parser.add_argument("--params", type=Path, default=golden.defaultParams)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--mnist", type=Path, help="Folder with the MNIST t10k idx files")
    source.add_argument("--sample", action="store_true", help="Use the single sample image in the repository")
    parser.add_argument("--count", type=int, default=100, help="Number of test images (deterministic)")
    parser.add_argument("--mc", type=int, default=3, help="Number of images also run in MC mode (50 passes each)")
    args = parser.parse_args()

    params = golden.loadParams(args.params)
    pixels, labels = loadSample() if args.sample else golden.loadMnistTest(args.mnist)
    pixels = pixels[:args.count]
    images = golden.normalize(pixels)
    board = Board(args.port)

    correct = mismatches = 0
    started = time.time()
    for index, image in enumerate(images):
        reply = board.infer(image)[0]
        problems = checkReply(params, image, reply)
        mismatches += bool(problems)
        label = None if labels is None else int(labels[index])
        correct += label is not None and reply["prediction"] == label
        if problems or index < 5 or args.sample:
            print(f"[{index:4d}] label={label} board={reply['prediction']} "
                  f"{'MATCH' if not problems else 'MISMATCH: ' + '; '.join(problems)}")
        if args.sample:
            print(asciiImage(pixels[index]))
    elapsed = time.time() - started
    print(f"\ndeterministic: {len(images)} images, {mismatches} mismatches vs model, {elapsed:.2f} s")
    if labels is not None:
        print(f"board accuracy: {correct}/{len(images)} = {100.0 * correct / len(images):.2f}%")

    for index, image in enumerate(images[:args.mc]):
        replies = board.infer(image, mc=True)
        bad = [r["iteration"] for r in replies if checkReply(params, image, r)]
        votes = np.bincount([r["prediction"] for r in replies], minlength=10)
        label = None if labels is None else int(labels[index])
        print(f"MC [{index}] label={label} votes={votes.tolist()} majority={int(np.argmax(votes))} "
              f"distinct masks={len({(r['mask1'], r['mask2']) for r in replies})} "
              f"{'MATCH' if not bad else f'MISMATCH at iterations {bad}'}")
        mismatches += bool(bad)
    print("\nRESULT:", "PASS (board matches the integer model bit-exactly)" if mismatches == 0 else f"FAIL ({mismatches})")
    return 0 if mismatches == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
