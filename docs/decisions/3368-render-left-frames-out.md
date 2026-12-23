# 3368: a video with frames left out keeps the intermediate files

Rendering what exists stays allowed. But a video that skipped frames with no finished image is not a
replacement for them, so `RunCleanup` removes no frames when the missing count is above 0, and neither
client raises the cleanup question. The daemon's export event carries the missing and total counts.

Asking before the render starts was left out of scope.
