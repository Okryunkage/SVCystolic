#!/usr/bin/env python3
"""OOD detection on the Nexys A7: MNIST (in-distribution) vs Fashion-MNIST and KMNIST (out-of-distribution).

For every test image the board runs one deterministic pass (command 03) and 50 MC-dropout passes (command 04).
The board returns int32 logits (real = score / 2048); softmax, entropy and AUROC are computed here.

  deterministic : p = softmax(logits)                      score = entropy H(p)
  MC (T = 50)   : p_t = softmax(logits_t), p = mean_t p_t  predictive entropy H(p)
                                                           expected entropy  mean_t H(p_t)
                                                           mutual information = predictive - expected
AUROC: OOD = positive class, higher score = more OOD (Mann-Whitney U with ties).
Entropy uses the natural log with probabilities clamped to 1e-8, as in models/dropChannel/MCDC_int8_Fixed.py.

The first --verify images of every dataset are also checked bit-exactly against golden.py (all 50 masks).
Results: <out>/ood_summary.json, <out>/ood_<dataset>.npz (logits, masks, labels, scores per image).

Usage (pyserial + numpy):
  oodEval.py --port auto --data DIR [--count 10000] [--out DIR]
  DIR/{mnist,fashion,kmnist}/ holds the t10k idx files; missing files are downloaded.
"""
import argparse
import json
import sys
import time
import urllib.request
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import golden  # noqa: E402
import host  # noqa: E402

LOGIT_SCALE = 2.0 ** -11
FILES = ("t10k-images-idx3-ubyte.gz", "t10k-labels-idx1-ubyte.gz")
SOURCES = {
    "mnist": ["https://ossci-datasets.s3.amazonaws.com/mnist/",
              "https://storage.googleapis.com/cvdf-datasets/mnist/"],
    "fashion": ["http://fashion-mnist.s3-website.eu-central-1.amazonaws.com/",
                "https://github.com/zalandoresearch/fashion-mnist/raw/master/data/fashion/"],
    "kmnist": ["http://codh.rois.ac.jp/kmnist/dataset/kmnist/"],
}
DATASETS = ("mnist", "fashion", "kmnist")


#########################################
##               Data                  ##
#########################################
def loadDataset(root, name):
    folder = Path(root) / name
    folder.mkdir(parents=True, exist_ok=True)
    for fileName in FILES:
        target = folder / fileName
        if target.exists() or (folder / fileName[:-3]).exists():
            continue
        for base in SOURCES[name]:
            try:
                print(f"  downloading {base}{fileName}")
                urllib.request.urlretrieve(base + fileName, target)
                break
            except Exception as error:  # try the next mirror
                print(f"    failed: {error}")
        else:
            raise SystemExit(f"could not download {name}/{fileName}; put the file in {folder}")
    pick = lambda stem: next(p for p in (folder / (stem + ".gz"), folder / stem) if p.exists())
    images = golden.readIdx(pick(FILES[0][:-3])).reshape(-1, 784)
    labels = golden.readIdx(pick(FILES[1][:-3]))
    return images, labels


#########################################
##              Metrics                ##
#########################################
def softmax(logits):
    z = logits - logits.max(axis=-1, keepdims=True)
    e = np.exp(z)
    return e / e.sum(axis=-1, keepdims=True)


def entropy(p):
    return -(p * np.log(np.clip(p, 1e-8, None))).sum(axis=-1)


def scores(detLogits, mcLogits):
    """detLogits[N,10], mcLogits[N,T,10] (int) -> dict of per-image arrays."""
    pDet = softmax(detLogits * LOGIT_SCALE)
    pT = softmax(mcLogits * LOGIT_SCALE)
    pMean = pT.mean(axis=1)
    predictive = entropy(pMean)
    expected = entropy(pT).mean(axis=1)
    return {
        "detPred": pDet.argmax(-1), "detEntropy": entropy(pDet), "detMaxProb": pDet.max(-1),
        "mcPred": pMean.argmax(-1), "mcEntropy": predictive, "mcMaxProb": pMean.max(-1),
        "mcExpectedEntropy": expected, "mcMutualInfo": predictive - expected,
    }


def auroc(inScores, outScores):
    """P(score_out > score_in) + 0.5 P(tie): OOD is the positive class."""
    allScores = np.concatenate([inScores, outScores])
    order = allScores.argsort(kind="mergesort")
    ranks = np.empty(len(allScores))
    sortedScores = allScores[order]
    i = 0
    while i < len(sortedScores):  #average ranks over ties
        j = i
        while j + 1 < len(sortedScores) and sortedScores[j + 1] == sortedScores[i]:
            j += 1
        ranks[order[i:j + 1]] = 0.5 * (i + j) + 1
        i = j + 1
    nIn, nOut = len(inScores), len(outScores)
    return float((ranks[nIn:].sum() - nOut * (nOut + 1) / 2) / (nIn * nOut))


def fprAt95(inScores, outScores):
    """Fraction of in-distribution images flagged as OOD when 95% of OOD images are caught."""
    threshold = np.percentile(outScores, 5)
    return float(np.mean(inScores >= threshold))


#########################################
##               Board                 ##
#########################################
def runDataset(board, params, name, images, labels, verify, outDir):
    count = len(images)
    detLogits = np.zeros((count, 10), dtype=np.int64)
    mcLogits = np.zeros((count, host.MC_ITERATIONS, 10), dtype=np.int64)
    masks = np.zeros((count, host.MC_ITERATIONS, 2), dtype=np.int64)
    normalized = golden.normalize(images)
    mismatches, started = 0, time.time()
    for index, image in enumerate(normalized):
        det = board.infer(image)[0]
        mc = board.infer(image, mc=True)
        if det["status"] != 0 or len(mc) != host.MC_ITERATIONS or any(r["status"] for r in mc):
            raise RuntimeError(f"{name}[{index}]: board error status {det['status']:02X}")
        detLogits[index] = det["scores"]
        mcLogits[index] = [r["scores"] for r in mc]
        masks[index] = [(r["mask1"], r["mask2"]) for r in mc]
        if index < verify:
            for reply in [det] + mc:
                problems = host.checkReply(params, image, reply)
                if problems:
                    mismatches += 1
                    print(f"  {name}[{index}] iteration {reply['iteration']}: {'; '.join(problems)}")
        if (index + 1) % 500 == 0 or index + 1 == count:
            rate = (index + 1) / (time.time() - started)
            print(f"  {name}: {index + 1}/{count}  ({rate:.1f} images/s, "
                  f"{(count - index - 1) / rate / 60:.1f} min left)", flush=True)
    result = scores(detLogits, mcLogits)
    np.savez_compressed(Path(outDir) / f"ood_{name}.npz", labels=labels, detLogits=detLogits,
                        mcLogits=mcLogits, masks=masks, **result)
    return result, mismatches, time.time() - started


def main():
    parser = argparse.ArgumentParser(description="OOD detection with MC dropout on the Nexys A7")
    parser.add_argument("--port", default="auto")
    parser.add_argument("--data", type=Path, required=True, help="Dataset root (downloads go here)")
    parser.add_argument("--out", type=Path, default=Path("."))
    parser.add_argument("--count", type=int, default=10000, help="Images per dataset")
    parser.add_argument("--verify", type=int, default=100, help="Images per dataset checked against golden.py")
    parser.add_argument("--params", type=Path, default=golden.defaultParams)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)

    data = {}
    for name in DATASETS:
        print(f"loading {name}")
        images, labels = loadDataset(args.data, name)
        data[name] = (images[:args.count], labels[:args.count])

    params = golden.loadParams(args.params)
    board = host.Board(args.port)
    results, summary = {}, {"count": args.count, "mcPasses": host.MC_ITERATIONS, "datasets": {}}
    totalMismatches = 0
    for name in DATASETS:
        print(f"running {name} on the board")
        images, labels = data[name]
        result, mismatches, seconds = runDataset(board, params, name, images, labels, args.verify, args.out)
        results[name] = result
        totalMismatches += mismatches
        entry = {"seconds": round(seconds, 1), "verifiedImages": min(args.verify, len(images)),
                 "mismatches": mismatches,
                 "meanDetEntropy": float(result["detEntropy"].mean()),
                 "meanMcEntropy": float(result["mcEntropy"].mean()),
                 "meanMutualInfo": float(result["mcMutualInfo"].mean())}
        if name == "mnist":
            entry["detAccuracy"] = float(np.mean(result["detPred"] == labels))
            entry["mcAccuracy"] = float(np.mean(result["mcPred"] == labels))
        summary["datasets"][name] = entry

    rows = []
    inResult = results["mnist"]
    for oodName in DATASETS[1:]:
        outResult = results[oodName]
        metrics = {}
        for key, label in (("detEntropy", "det entropy"), ("mcEntropy", "MC predictive entropy"),
                           ("mcMutualInfo", "MC mutual information"),
                           ("detMaxProb", "det max softmax"), ("mcMaxProb", "MC max softmax")):
            inS, outS = inResult[key], outResult[key]
            if "MaxProb" in key:  #lower confidence = more OOD
                inS, outS = -inS, -outS
            metrics[key] = {"auroc": auroc(inS, outS), "fpr95": fprAt95(inS, outS)}
            rows.append((oodName, label, metrics[key]["auroc"], metrics[key]["fpr95"]))
        summary["datasets"][oodName]["ood"] = metrics

    (args.out / "ood_summary.json").write_text(json.dumps(summary, indent=2))
    mnist = summary["datasets"]["mnist"]
    print("\n================ OOD results (board) ================")
    print(f"MNIST accuracy: deterministic {100 * mnist['detAccuracy']:.2f}%, MC50 {100 * mnist['mcAccuracy']:.2f}%")
    for name in DATASETS:
        d = summary["datasets"][name]
        print(f"{name:8s} mean entropy det {d['meanDetEntropy']:.4f}  MC {d['meanMcEntropy']:.4f}  "
              f"MI {d['meanMutualInfo']:.4f}  ({d['seconds']:.0f} s)")
    print(f"\n{'OOD set':8s} {'score':24s} {'AUROC':>7s} {'FPR@95':>7s}")
    for oodName, label, a, f in rows:
        print(f"{oodName:8s} {label:24s} {a:7.4f} {f:7.4f}")
    print(f"\nbit-exact check: {totalMismatches} mismatches in "
          f"{sum(d['verifiedImages'] for d in summary['datasets'].values())} images x 51 replies")
    print(f"saved {args.out / 'ood_summary.json'} and ood_<dataset>.npz")
    return 0 if totalMismatches == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
