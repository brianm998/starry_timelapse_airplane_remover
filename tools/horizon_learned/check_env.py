"""Prove this environment can train on the GPU and run on the Neural Engine.  Trains nothing: random input, no data read.

    uv run python check_env.py
"""
import platform
import time

import coremltools as ct
import numpy as np
import torch
import torch.nn.functional as F

from train_unet import UNet

W, H = 1536, 1024


def step_ms(device):
    """Median ms of one forward + backward + optimiser step on a random batch of 4."""
    net = UNet().to(device)
    opt = torch.optim.AdamW(net.parameters(), 1e-3)
    x = torch.rand(4, 3, H, W, device=device)
    y = (torch.rand(4, 1, H, W, device=device) > 0.5).float()
    ts = []
    for _ in range(6):
        t = time.perf_counter()
        loss = F.binary_cross_entropy_with_logits(net(x), y)
        opt.zero_grad(); loss.backward(); opt.step()
        assert np.isfinite(loss.item())  # .item() also waits for the GPU
        ts.append((time.perf_counter() - t) * 1e3)
    return sorted(ts[1:])[2]


def main():
    assert platform.machine() == "arm64", "this Python is an Intel build; use /opt/homebrew/bin/uv"
    assert torch.backends.mps.is_available(), "PyTorch cannot see the GPU"
    print(f"arm64 Python {platform.python_version()}, torch {torch.__version__}, coremltools {ct.__version__}")
    print(f"one step, batch 4 at {W}x{H}: GPU {step_ms('mps'):.0f} ms, CPU {step_ms('cpu'):.0f} ms")

    net = UNet().eval()
    x = torch.rand(1, 3, H, W)
    with torch.no_grad():
        want = net(x).numpy()
    model = ct.convert(torch.jit.trace(net, x), inputs=[ct.TensorType(name="image", shape=x.shape)],
                       outputs=[ct.TensorType(name="sky_logit")], minimum_deployment_target=ct.target.macOS14,
                       compute_units=ct.ComputeUnit.CPU_AND_NE)
    got = model.predict({"image": x.numpy()})["sky_logit"]
    print(f"Core ML vs PyTorch, largest logit difference: {np.abs(got - want).max():.4f}")
    assert np.abs(got - want).max() < 0.05, "Core ML output differs from PyTorch"

    plan = ct.models.compute_plan.MLComputePlan.load_from_path(
        model.get_compiled_model_path(), compute_units=ct.ComputeUnit.CPU_AND_NE)
    ops = plan.model_structure.program.functions["main"].block.operations
    on = [plan.get_compute_device_usage_for_mlprogram_operation(o) for o in ops]
    names = [type(u.preferred_compute_device).__name__ for u in on if u]
    print("layers by device:", {n: names.count(n) for n in set(names)})
    assert any("NeuralEngine" in n for n in names), "no layer was placed on the Neural Engine"
    print("OK")


if __name__ == "__main__":
    main()
