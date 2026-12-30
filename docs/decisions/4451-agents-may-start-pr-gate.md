# 4451 — agents may start pr-gate on their own branch

Task #4639 (owner asked for the listing).

- Only `pr-gate.yml` is listed. It takes no inputs, so the entry has none.
- `max_per_task = 6` (MASON's default is 3): a task that must show three green runs in a row needs more than three
  starts if one is red. Each run takes a Linux and a macOS runner, so there is still a limit.
- The OpenCV jobs have `contents: write` and, on a cache miss, run the branch's `opencv/` scripts. Their uploads happen
  only on a push to develop, and the workflows name no repository secret.
- MASON refuses a branch that changes `.github/workflows/**` or `.mason/**` until the owner approves those files.
- A run started this way is a diagnostic, never a green for the test step or landing.
