# horizon_learned — research spike (task #1519)

Scratch-style prototypes for `docs/horizon-learned-segmentation.md`. Not shipped, not imported by star.

Python 3.11 venv on an Intel Mac: `torch==2.2.2 "numpy<2" onnx onnxruntime pillow opencv-python-headless coremltools`.

1. `horizon_test_bench corpus-eval --split dev --out <o> --dump-masks <shipped>`: baseline and the shipped masks.
2. `train_unet.py <unet-dir>`: leave-scene-groups-out U-Net on the **dev** split (out-of-fold probabilities).
3. `predict_masks.py <unet-dir>/probs <shipped> <masks> --tiles`: candidate mask dirs `unet/`, `blend/`, `tiles/`.
4. `horizon_test_bench corpus-eval --split dev --masks-dir <masks>/<candidate> --out <o>`: score a candidate.
5. `export_onnx.py <unet-dir>/fold0.pt model.onnx`: ONNX export, size and CPU timing.

`common.dev_samples()` is the only corpus access and returns split == dev only. Holdout is never read.
