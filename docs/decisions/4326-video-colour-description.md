# 4326: the colours of an imported video

A render used to pass ffmpeg no colour options, so RGB became YUV with the BT.601 matrix in an untagged stream, which
HD players read as BT.709.

- The source's matrix, primaries, transfer and range are kept (`Config.videoColor...`) and tagged on the render.
  `unknown`, `unspecified` and empty count as absent. An RGB source's matrix and range are not kept.
- Untagged values are BT.709 where the shorter side of the frames is 720 or more, BT.601 (`smpte170m`) below, and
  limited range. The shorter side, so that a rotated clip is assumed the same way when decoded and when rendered.
- Decode and render convert with the same matrix and range. Jpeg frames are converted to BT.601 full range, which is
  how every jpeg reader takes them.
- A matrix swscale cannot convert (`ictcp`, `ycgco`, ...) falls back to the default; `bt2020c` is converted as
  `bt2020nc`. The tag always names what was converted with.
- Both conversions use `accurate_rnd+full_chroma_int`: without it an 8 bit source loses 3 levels on decode.
- RGB output formats get no YUV matrix or range.

Frames are never tone or gamut converted: HLG and PQ frames hold the source's own values.
An import of an untagged HD video that was half extracted by an earlier version finishes with the new matrix, so its two
halves differ slightly; deleting the frames and importing again fixes it.
