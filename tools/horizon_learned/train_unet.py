"""Leave-one-place-out training of a small U-Net on the DEV split only.

    python train_unet.py OUT_DIR [--size 1536x1024] [--depth 6] [--epochs 40]

One network per place (common.PLACES): it trains on every other place and predicts only the one left out, so no
place is ever both trained on and scored.  Writes OUT/probs/<sample id>/<frame stem>.npy (sky probability, working
size) and OUT/without-<place>.pt.  Holdout is not reachable from here (see common.py).
"""
import argparse
import os
import random
import time
from concurrent.futures import ThreadPoolExecutor

import cv2
import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F

import common


def block(i, o):
    return nn.Sequential(nn.Conv2d(i, o, 3, padding=1), nn.BatchNorm2d(o), nn.ReLU(inplace=True),
                         nn.Conv2d(o, o, 3, padding=1), nn.BatchNorm2d(o), nn.ReLU(inplace=True))


class UNet(nn.Module):
    """`depth` resolutions, channels doubling from `c` up to 128. At 1024 rows six levels see about as much of the frame
    as four do at 256."""

    def __init__(self, c=16, depth=4):
        super().__init__()
        ch = [min(c * 2 ** i, 128) for i in range(depth)]
        self.enc = nn.ModuleList(block(i, o) for i, o in zip([3] + ch, ch))
        self.dec = nn.ModuleList(block(ch[i + 1] + ch[i], ch[i]) for i in reversed(range(depth - 1)))
        self.out = nn.Conv2d(c, 1, 1)

    def forward(self, x):
        skips = []
        for i, e in enumerate(self.enc):
            x = e(x if i == 0 else F.max_pool2d(x, 2))
            skips.append(x)
        for d, s in zip(self.dec, reversed(skips[:-1])):
            x = d(torch.cat([F.interpolate(x, scale_factor=2, mode="bilinear", align_corners=False), s], 1))
        return self.out(x)  # logits, sky = 1


class Residual(nn.Module):
    """ResNet's basic block, with torchvision's names so its published weights load."""

    def __init__(self, i, o, stride):
        super().__init__()
        self.conv1, self.bn1 = nn.Conv2d(i, o, 3, stride, 1, bias=False), nn.BatchNorm2d(o)
        self.conv2, self.bn2 = nn.Conv2d(o, o, 3, 1, 1, bias=False), nn.BatchNorm2d(o)
        self.downsample = nn.Sequential(nn.Conv2d(i, o, 1, stride, bias=False), nn.BatchNorm2d(o)) \
            if stride != 1 or i != o else nn.Identity()

    def forward(self, x):
        return F.relu(self.bn2(self.conv2(F.relu(self.bn1(self.conv1(x))))) + self.downsample(x))


class ResNet18(nn.Module):
    def __init__(self):
        super().__init__()
        self.conv1, self.bn1 = nn.Conv2d(3, 64, 7, 2, 3, bias=False), nn.BatchNorm2d(64)
        layer = lambda i, o, s: nn.Sequential(Residual(i, o, s), Residual(o, o, 1))
        self.layer1, self.layer2, self.layer3, self.layer4 = \
            layer(64, 64, 1), layer(64, 128, 2), layer(128, 256, 2), layer(256, 512, 2)
        self.fc = nn.Linear(512, 1000)

    def features(self, x):
        """Maps at 1/2, 1/4, 1/8, 1/16 and 1/32 of the frame. x: BGR 0..1, as common.load_frame gives it."""
        x = (x.flip(1) - x.new_tensor([0.485, 0.456, 0.406])[:, None, None]) / x.new_tensor([0.229, 0.224, 0.225])[:, None, None]
        out = [F.relu(self.bn1(self.conv1(x)))]
        x = F.max_pool2d(out[0], 3, 2, 1)
        for layer in (self.layer1, self.layer2, self.layer3, self.layer4):
            x = layer(x)
            out.append(x)
        return out


class PretrainedUNet(nn.Module):
    """A U-Net whose encoder is a published ResNet-18 (torchvision's ImageNet one, or Places365's). Its batch statistics
    stay as published: batches of 4 from a few places are too small to re-estimate them."""

    def __init__(self, weights):
        super().__init__()
        self.encoder = ResNet18()
        known = torch.load(weights, weights_only=True, map_location="cpu")
        known = {k.removeprefix("module."): v for k, v in known.get("state_dict", known).items()}
        self.encoder.fc = nn.Linear(512, len(known["fc.bias"]))  # unused; kept so the file loads whole
        self.encoder.load_state_dict(known)
        self.stem = block(3, 16)
        ch = [16, 64, 64, 128, 256, 512]
        out = [16, 32, 48, 64, 128]
        self.dec = nn.ModuleList(block((ch[5] if i == 4 else out[i + 1]) + ch[i], out[i]) for i in reversed(range(5)))
        self.out = nn.Conv2d(16, 1, 1)

    def train(self, mode=True):
        super().train(mode)
        for m in self.encoder.modules():
            if isinstance(m, nn.BatchNorm2d):
                m.eval()
        return self

    def forward(self, x):
        skips = [self.stem(x)] + self.encoder.features(x)
        x = skips.pop()
        for d in self.dec:
            x = d(torch.cat([F.interpolate(x, scale_factor=2, mode="bilinear", align_corners=False), skips.pop()], 1))
        return self.out(x)


def cached(samples):
    """Every dev frame at working size: {(sample, stem): (frame as float16, sky mask, weight)}.

    An approximate mask errs toward ground by a few rows, so the rows just under its line carry no weight."""
    jobs = [(s, st, fp, mp) for s in samples for st, fp, mp in s["frames"]]

    def one(job):
        s, st, fp, mp = job
        y = common.load_mask(mp)
        w = np.ones_like(y)
        if s["precision"] != "exact":
            n = max(1, round(common.H * 0.006))
            below = np.zeros_like(y)
            below[n:] = y[:-n]
            w[(y == 0) & (below == 1)] = 0
        return (s["id"], st), (common.load_frame(fp)[0].astype(np.float16), y, w)

    with ThreadPoolExecutor(8) as pool:
        return dict(pool.map(one, jobs))


def training_keys(s, per_stationary):
    stems = [st for st, _, _ in s["frames"]]
    if s["kind"] == "stationary" and len(stems) > per_stationary:
        stems = [stems[i] for i in np.linspace(0, len(stems) - 1, per_stationary).round().astype(int)]
    return [(s["id"], st) for st in stems]


def augment(x, y, w):
    """Flip, zoom in up to 1.3x, shift up to 10% of the height, gamma and gain."""
    x = x.astype(np.float32)
    if random.random() < 0.5:
        x, y, w = x[:, :, ::-1], y[:, ::-1], w[:, ::-1]
    z, (h, wd) = random.uniform(1.0, 1.3), y.shape
    tx = -random.uniform(0, z - 1) * wd
    ty = -random.uniform(0, z - 1) * h + random.uniform(-0.1, 0.1) * h
    m = np.float32([[z, 0, tx], [0, z, ty]])
    warp = lambda a, f: cv2.warpAffine(np.ascontiguousarray(a), m, (wd, h), flags=f, borderMode=cv2.BORDER_REPLICATE)
    x = warp(x.transpose(1, 2, 0), cv2.INTER_LINEAR).transpose(2, 0, 1)
    y, w = warp(y, cv2.INTER_NEAREST), warp(w, cv2.INTER_NEAREST)
    x = np.clip(x, 0, 1) ** random.uniform(0.7, 1.4) * random.uniform(0.8, 1.2)
    return np.ascontiguousarray(x, dtype=np.float32), y, w


def batches(keys, data, pool):
    """Augmented batches of 4, prepared a few ahead of the GPU."""
    groups = [keys[b:b + 4] for b in range(0, len(keys), 4)]
    make = lambda g: [torch.from_numpy(np.stack(a)) for a in zip(*(augment(*data[k]) for k in g))]
    pending = [pool.submit(make, g) for g in groups[:3]]
    for g in groups[3:] + [None] * 3:
        if not pending:
            break
        yield pending.pop(0).result()
        if g is not None:
            pending.append(pool.submit(make, g))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("out")
    ap.add_argument("--epochs", type=int, default=40)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--size", default="1536x1024", help="network input, WxH, multiples of 2^(depth-1)")
    ap.add_argument("--depth", type=int, default=6)
    ap.add_argument("--pretrained", help="ResNet-18 weights (resnet18-f37072fd.pth or resnet18_places365.pth.tar): use PretrainedUNet, ignore --depth")
    ap.add_argument("--no-submissions", action="store_true", help="never train on shoots users sent in (they are still predicted)")
    ap.add_argument("--only", help="train just the fold that leaves this place out")
    ap.add_argument("--all", action="store_true", help="leave no place out: train one network on every dev shoot (OUT/all.pt)")
    ap.add_argument("--device", default="mps" if torch.backends.mps.is_available() else "cpu")
    a = ap.parse_args()
    random.seed(a.seed); np.random.seed(a.seed); torch.manual_seed(a.seed)
    common.set_size(*map(int, a.size.split("x")))
    samples = common.dev_samples()
    places = sorted({s["place"] for s in samples})
    print(f"{len(samples)} dev samples, {len(places)} places, {a.size} {"pretrained" if a.pretrained else f"depth {a.depth}"} on {a.device}", flush=True)
    t0 = time.time()
    data = cached(samples)
    print(f"{len(data)} frames loaded in {time.time()-t0:.0f}s", flush=True)
    os.makedirs(a.out, exist_ok=True)
    pool = ThreadPoolExecutor(3)
    for place in ["nothing"] if a.all else [a.only] if a.only else places:
        tr = [k for s in samples if s["place"] != place
              and not (a.no_submissions and s["scene_group"].startswith("upload-")) for k in training_keys(s, 12)]
        held = [s for s in samples if s["place"] == place]
        net = (PretrainedUNet(a.pretrained) if a.pretrained else UNet(depth=a.depth)).to(a.device)
        steps = (len(tr) + 3) // 4
        # A pretrained encoder learns at a tenth of the rate, so it keeps what it already knows.
        known = [p for n, p in net.named_parameters() if n.startswith("encoder.") and not n.startswith("encoder.fc")]
        new = [p for n, p in net.named_parameters() if not n.startswith("encoder.")]
        opt = torch.optim.AdamW([{"params": new}] + ([{"params": known}] if known else []), 2e-3, weight_decay=1e-4)
        rates = [4e-3, 4e-4][:len(opt.param_groups)]
        sched = torch.optim.lr_scheduler.OneCycleLR(opt, rates, total_steps=a.epochs * steps)
        for ep in range(a.epochs):
            net.train(); random.shuffle(tr); tot = 0
            for x, y, w in batches(tr, data, pool):
                x, y, w = x.to(a.device), y[:, None].to(a.device), w[:, None].to(a.device)
                logit = net(x)
                p = torch.sigmoid(logit) * w
                loss = (F.binary_cross_entropy_with_logits(logit, y, reduction="none") * w).sum() / w.sum() + \
                    (1 - (2 * (p * y).sum() + 1) / (p.sum() + (y * w).sum() + 1))
                opt.zero_grad(); loss.backward(); opt.step(); sched.step(); tot += loss.item()
            if ep % 5 == 4 or ep == a.epochs - 1:
                print(f"without {place}: epoch {ep+1} loss {tot/steps:.4f} {time.time()-t0:.0f}s", flush=True)
        torch.save(net.state_dict(), os.path.join(a.out, "all.pt" if a.all else f"without-{place}.pt"))
        net.eval()
        with torch.no_grad():
            for s in held:
                d = os.path.join(a.out, "probs", s["id"]); os.makedirs(d, exist_ok=True)
                for st, _, _ in s["frames"]:
                    x = torch.from_numpy(data[s["id"], st][0].astype(np.float32))[None].to(a.device)
                    np.save(os.path.join(d, st + ".npy"), torch.sigmoid(net(x))[0, 0].cpu().numpy().astype(np.float16))
        print(f"without {place}: trained on {len(tr)} frames, predicted {[s['id'] for s in held]} {time.time()-t0:.0f}s",
              flush=True)


if __name__ == "__main__":
    main()
