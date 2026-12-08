# 1923 — UI features do not pin counts that come from a platform's own cli run

Each ui shard builds its own processed fixture, so a count such as frame 1's outlier groups differs per platform. Features pin only frame 0's count and use `stops saying` for the later frame.

Apply in the multi-choice sheet is a daemon call over all frames; the sheet closes when it returns, so key presses sent before that are dropped. Features wait for `"multichoice.summary" is not shown` after each apply.

Rejected: pinning per-platform numbers (the fixture changes with the cli).
