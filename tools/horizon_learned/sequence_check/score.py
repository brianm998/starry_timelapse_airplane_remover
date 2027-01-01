"""Check 1 scores, by the bench's `exact` rules (CorpusScoring.swift). score.py SEQUENCE:SAMPLE:OFFSET[:MAP] ...
   SEQUENCE names the rows files; MAP is "index=row,..." when painted frames sit at other rows than their manifest index."""
import json, os, sys, cv2, numpy as np
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import common
C = os.environ.get("CHECK_DIR", ".build/horizon-train/check1") + "/"; KINDS = ["star", "net11", "net12", "net13"]
samples = {s["id"]: s for s in json.loads(common.MANIFEST.read_text())["samples"]}
def painted(path):
    m = cv2.imread(str(path), -1)
    if m.ndim == 3: m = m[..., 0]
    sky = m > (127 if m.dtype == np.uint8 else 32767); h = sky.shape[0]
    return np.where(sky.all(0), h, (~sky).argmax(0)), h
def score(rows, truth, h):
    e = np.sort(np.abs(np.where(rows < 0, h, rows) - truth)); n = len(e)
    return e.mean() / h * 100, e[max(0, (n * 95 + 99) // 100 - 1)] / h * 100
def main():
    summary = {}
    for arg in sys.argv[1:]:
        seq, sid, *m = arg.split(":"); s = samples[sid]
        assert s["split"] == "dev" and s["precision"] == "exact", (sid, s["split"], s["precision"])
        remap = dict(map(int, p.split("=")) for p in m[0].split(",")) if m else {}
        base = common.ROOT / s["path"]; masks = {common.stem(x.get("applies_to") or x["file"]): base / x["file"] for x in s["masks"]}
        frames = [(remap.get(f["index"], f["index"]), *painted(masks[common.stem(f["file"])])) for f in s["frames"] if common.stem(f["file"]) in masks]
        print(f"\n{seq}: {len(frames)} painted frames; mean error / p95, % of height")
        for kind in KINDS:
            line = f"  {kind:6}"
            for stage in ("", ".combined"):
                w = len(frames[0][1])
                rows = np.memmap(f"{C}{seq}.{kind}{stage}.rows", "<i4", "r").reshape(-1, w)
                v = np.array([score(rows[i], t, h) for i, t, h in frames]); summary.setdefault((kind, stage), []).append(v.mean(0))
                line += f"   {stage[1:] or 'raw':8} {v[:,0].mean():.3f} / {v[:,1].mean():.3f}"
                if stage: line += "   frames " + " ".join(f"{x:.2f}" for x in v[:, 0])
            print(line)
    print("\nAverage over shoots")
    for (k, st), v in summary.items(): a = np.mean(v, 0); print(f"  {k:6} {st[1:] or 'raw':8} {a[0]:.3f} / {a[1]:.3f}")
if __name__ == "__main__": main()
