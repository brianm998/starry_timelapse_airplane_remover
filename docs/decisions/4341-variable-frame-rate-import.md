# A variable frame rate is imported as its average

A video is imported at `r_frame_rate` unless `avg_frame_rate` differs from it by more than 0.5 percent; then the
average is used and one `videoTimingEvened` warning says so (`FrameRate.imported`, task #4540).

`r_frame_rate` is the finest step the timestamps keep to, often 30 or 120 for a variable-rate file. Each decoded
picture becomes one frame of the same length, so only the average gives back the video's length.

The original timing is not preserved: no per-frame durations are written from the timestamp table, since frames can be
dropped or added and the render dialog shows one constant rate.
