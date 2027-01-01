# horizon_learned — training a horizon network

Began as the spike in `docs/horizon-learned-segmentation.md` (task #1519). Results since: `plans/NEURAL_NET_PROPOSAL.md`. Next steps:
`plans/HORIZON_NETWORK_INTEGRATION_PLAN.md`. Not shipped, not imported by star.

Setup on an Apple silicon Mac (Python 3.12, pinned in `uv.lock`). Name Homebrew's `uv`: an Intel one may come first on the
PATH, and an Intel Python cannot use the GPU.

```
cd tools/horizon_learned
/opt/homebrew/bin/uv sync
/opt/homebrew/bin/uv run python check_env.py    # GPU and Neural Engine work; trains nothing
```

The spike's numbers came from an Intel Mac with torch 2.2.2.

1. `horizon_test_bench corpus-eval --split dev --out <o> --dump-masks <shipped>`: baseline and the shipped masks.
2. `train_unet.py <dir> --pretrained resnet18-f37072fd.pth --seed <n>`: one network per place, each leaving that place out, on the **dev** split.
   Writes `<dir>/probs`. The weights are torchvision's ResNet-18; without `--pretrained` a plain U-Net is trained from scratch, which scored worse.
   `--pretrained resnet18_places365.pth.tar` starts from MIT's Places365 weights instead, the version meant to ship, with `--no-submissions` to keep
   shoots that users sent in out of training.
   `--all` trains one network on every dev shoot instead (`<dir>/all.pt`), for an export or a holdout check.
3. `predict_masks.py <dir>/probs <shipped> <masks>`: candidate masks in `unet/`, `smooth/` (the one that was chosen) and `blend/`.
4. `horizon_test_bench corpus-eval --split dev --masks-dir <masks>/smooth --out <o>`: score a candidate.
5. `export_onnx.py` exports only the spike's four-level U-Net. The pretrained network needs the changes listed in the integration plan.
6. `sequence_check/` scores finished lines on whole sequences, after neighbouring frames are combined. See its README.

Every script here reads the corpus through `common.dev_samples()`, which returns split == dev only. Holdout was read once, for the final check of
2026-12-31, and is used up for choosing between versions of this network.
