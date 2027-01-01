"""The network's smoothed line for every frame of a sequence, as full-size rows, plus how unsure it was.
   net.py SEQUENCE_DIR FRAMES WEIGHTS_TEMPLATE PLACE OUT_TEMPLATE SEED..."""
import sys, os
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from concurrent.futures import ProcessPoolExecutor
import numpy as np, torch
import common, train_unet
common.set_size(1536, 1024)
def load(p): return common.load_frame(p)
def line(job):
    prob, (w, h) = job
    rows = common.smooth_split(prob.astype(np.float32)).sum(0)
    full = np.minimum(h, np.round(rows * h / common.H)).astype(np.int32)[np.arange(w) * common.W // w]
    return np.where(full >= h, -1, full).astype(np.int32), ((prob > .1) & (prob < .9)).sum(0).mean() / common.H * 100
if __name__ == "__main__":
    d, n, weights, place, out, *seeds = sys.argv[1:]; n = int(n)
    common.set_size(1536, 1024)
    nets = {}
    for s in seeds:
        net = train_unet.PretrainedUNet(os.environ["PLACES"])
        net.load_state_dict(torch.load(weights.format(s, place), weights_only=True, map_location="cpu"))
        nets[s] = net.to("mps").eval()
    rows = {s: [] for s in seeds}; unsure = {s: [] for s in seeds}
    with ProcessPoolExecutor(12) as pool, torch.no_grad():
        for b in range(0, n, 24):
            frames = list(pool.map(load, [f"{d}/image_{i+1:04d}.tiff" for i in range(b, min(n, b + 24))]))
            for s in seeds:
                probs = [torch.sigmoid(nets[s](torch.from_numpy(x)[None].to("mps")))[0, 0].cpu().numpy().astype(np.float16) for x, _ in frames]
                for r, u in pool.map(line, [(p, size) for p, (_, size) in zip(probs, frames)]):
                    rows[s].append(r); unsure[s].append(u)
            if b % 240 == 0: print(f"{b}/{n}", flush=True)
    for s in seeds:
        np.stack(rows[s]).astype("<i4").tofile(out.format(s) + ".rows"); np.save(out.format(s) + ".unsure.npy", np.array(unsure[s]))
