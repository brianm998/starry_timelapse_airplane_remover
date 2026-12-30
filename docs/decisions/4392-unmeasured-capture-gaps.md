# 4392: an unmeasured long capture gap is left out, never guessed

## Decision

- A gap is measured from keypoints (3.5 steps, then 12 under the same gates), then from the images.
  Phase correlation is believed up to a quarter of its crop: it wraps at half, and the Hann window
  costs overlap before that.
- A gap neither can measure is checked against the frames' times: EXIF `DateTimeOriginal` when every
  frame has it, otherwise every file's modification time, never a mix.
- Times are believed only with at least four intervals, none negative, a median of at least 1 s (a
  copy or a video extraction writes far faster) and four in five within max(25% of the median, 1 s)
  of it. A gap is long over 1.5 times the median and more than 1 s past it.
- Times only choose gaps to leave out. They never supply a span, and a star measurement wins.
- A neighbour is left out when its pair spans a long unmeasured gap, or spans an anomaly and totals
  more than three times the largest offset the median set measured.
- Otherwise (cloud, or times that cannot be trusted) the gap stays nominal, and the log names it.
- A frame can end up with no neighbours; the merge then keeps the frame as it is and says so.
