"""Leave-scene-groups-out training of a small U-Net on the DEV split only.

    python train_unet.py OUT_DIR [--folds 4] [--epochs 40]

Scene groups are dealt into folds; a fold's model is trained on the other folds' groups and predicts
only its own held-out groups, so no scene is ever both trained on and scored.  Writes
OUT/probs/<sample id>/<frame stem>.npy (out-of-fold sky probability, working size) and
OUT/fold<k>.pt.  Holdout is not reachable from here (see common.py).
"""
import argparse
import os
import random
import time

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F

import common


def block(i, o):
    return nn.Sequential(nn.Conv2d(i, o, 3, padding=1), nn.BatchNorm2d(o), nn.ReLU(inplace=True),
                         nn.Conv2d(o, o, 3, padding=1), nn.BatchNorm2d(o), nn.ReLU(inplace=True))


class UNet(nn.Module):
    def __init__(self, c=16):
        super().__init__()
        self.e1, self.e2, self.e3, self.e4 = block(3, c), block(c, 2 * c), block(2 * c, 4 * c), block(4 * c, 8 * c)
        self.u3, self.u2, self.u1 = block(12 * c, 4 * c), block(6 * c, 2 * c), block(3 * c, c)
        self.out = nn.Conv2d(c, 1, 1)

    def forward(self, x):
        e1 = self.e1(x)
        e2 = self.e2(F.max_pool2d(e1, 2))
        e3 = self.e3(F.max_pool2d(e2, 2))
        e4 = self.e4(F.max_pool2d(e3, 2))
        up = lambda t: F.interpolate(t, scale_factor=2, mode="bilinear", align_corners=False)
        d3 = self.u3(torch.cat([up(e4), e3], 1))
        d2 = self.u2(torch.cat([up(d3), e2], 1))
        d1 = self.u1(torch.cat([up(d2), e1], 1))
        return self.out(d1)  # logits, sky = 1


def load_all(samples, per_stationary):
    items = []
    for s in samples:
        frames = s["frames"]
        if s["kind"] == "stationary" and len(frames) > per_stationary:
            idx = np.linspace(0, len(frames) - 1, per_stationary).round().astype(int)
            frames = [frames[i] for i in idx]
        for st, fp, mp in frames:
            x, size = common.load_frame(fp)
            items.append({"sample": s["id"], "group": s["scene_group"], "stem": st, "x": x,
                          "y": common.load_mask(mp), "size": size, "all": s["kind"]})
    return items


def augment(x, y):
    if random.random() < 0.5:
        x, y = x[:, :, ::-1], y[:, ::-1]
    g = random.uniform(0.7, 1.4)
    x = np.clip(x, 0, 1) ** g * random.uniform(0.8, 1.2)
    return np.ascontiguousarray(x, dtype=np.float32), np.ascontiguousarray(y, dtype=np.float32)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("out")
    ap.add_argument("--folds", type=int, default=4)
    ap.add_argument("--epochs", type=int, default=40)
    ap.add_argument("--seed", type=int, default=1)
    a = ap.parse_args()
    random.seed(a.seed); np.random.seed(a.seed); torch.manual_seed(a.seed)
    samples = common.dev_samples()
    groups = sorted({s["scene_group"] for s in samples})
    fold_of = {g: i % a.folds for i, g in enumerate(groups)}
    print("folds:", fold_of, flush=True)
    t0 = time.time()
    train_items = load_all(samples, per_stationary=12)
    print(f"{len(train_items)} training frames loaded in {time.time()-t0:.0f}s", flush=True)
    # Frames to predict: every dev frame of the held-out group, not just the training subsample.
    for k in range(a.folds):
        tr = [i for i in train_items if fold_of[i["group"]] != k]
        net = UNet()
        opt = torch.optim.AdamW(net.parameters(), 2e-3, weight_decay=1e-4)
        sched = torch.optim.lr_scheduler.OneCycleLR(opt, 4e-3, total_steps=a.epochs * ((len(tr) + 3) // 4))
        for ep in range(a.epochs):
            net.train(); random.shuffle(tr); tot = 0
            for b in range(0, len(tr), 4):
                pairs = [augment(i["x"], i["y"]) for i in tr[b:b + 4]]
                x = torch.from_numpy(np.stack([p[0] for p in pairs]))
                y = torch.from_numpy(np.stack([p[1] for p in pairs]))[:, None]
                logit = net(x)
                p = torch.sigmoid(logit)
                loss = F.binary_cross_entropy_with_logits(logit, y) + \
                    (1 - (2 * (p * y).sum() + 1) / (p.sum() + y.sum() + 1))
                opt.zero_grad(); loss.backward(); opt.step(); sched.step(); tot += loss.item()
            if ep % 10 == 9:
                print(f"fold {k} epoch {ep+1} loss {tot/((len(tr)+3)//4):.4f} {time.time()-t0:.0f}s", flush=True)
        os.makedirs(a.out, exist_ok=True)
        torch.save(net.state_dict(), os.path.join(a.out, f"fold{k}.pt"))
        net.eval()
        with torch.no_grad():
            for s in samples:
                if fold_of[s["scene_group"]] != k:
                    continue
                for st, fp, _ in s["frames"]:
                    x, _ = common.load_frame(fp)
                    prob = torch.sigmoid(net(torch.from_numpy(x)[None]))[0, 0].numpy()
                    d = os.path.join(a.out, "probs", s["id"]); os.makedirs(d, exist_ok=True)
                    np.save(os.path.join(d, st + ".npy"), prob.astype(np.float16))
        print(f"fold {k} done {time.time()-t0:.0f}s", flush=True)


if __name__ == "__main__":
    main()
