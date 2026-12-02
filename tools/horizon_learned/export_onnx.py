"""Export a trained fold to ONNX and time it on CPU with onnxruntime.

    python export_onnx.py OUT_DIR/fold0.pt model.onnx
Prints file size and min/median ms per frame at the 384x256 working input (1 thread and all cores).
"""
import sys
import time

import numpy as np
import onnxruntime as ort
import torch

import common
from train_unet import UNet


def main():
    ckpt, out = sys.argv[1], sys.argv[2]
    net = UNet(); net.load_state_dict(torch.load(ckpt)); net.eval()
    x = torch.zeros(1, 3, common.H, common.W)
    torch.onnx.export(net, x, out, input_names=["image"], output_names=["sky_logit"], opset_version=17)
    import os
    print(f"{out}: {os.path.getsize(out)/1e6:.2f} MB, {sum(p.numel() for p in net.parameters())} params")
    ref = net(x).detach().numpy()
    for threads in (1, 0):
        so = ort.SessionOptions(); so.intra_op_num_threads = threads
        sess = ort.InferenceSession(out, so, providers=["CPUExecutionProvider"])
        got = sess.run(None, {"image": x.numpy()})[0]
        assert np.allclose(got, ref, atol=1e-3), "onnx differs from torch"
        ts = []
        for _ in range(15):
            t = time.perf_counter(); sess.run(None, {"image": x.numpy()}); ts.append(time.perf_counter() - t)
        print(f"threads={threads or 'all'}: min {min(ts)*1e3:.1f} ms, median {sorted(ts)[len(ts)//2]*1e3:.1f} ms")


if __name__ == "__main__":
    main()
