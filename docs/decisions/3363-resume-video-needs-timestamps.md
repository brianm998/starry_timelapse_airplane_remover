# 3363: A resumed video extraction needs the timestamp table

## Context

A resumed extraction starts ffmpeg at the first missing frame. The seek time comes from the video's timestamp table,
which was not read for a sweep-only import with a header frame count (the ordinary import). ffmpeg then got `-ss 0`
and wrote the start of the video under the later frame numbers, and the folder was recorded complete.

## Decision

- `VideoFrameSource.make` reads the table whenever frames are already there and more are missing.
- If it cannot be read, or does not match the frame count, star removes the frames it extracted and starts from
  frame 0. Other files in the folder stay.
- `launch` never seeks for a start above 0 without a seek time: it is an error.

## Not repaired

A folder an older star resumed wrongly and recorded `complete: true` is left as it is. The damage cannot be detected
there; the user has to remove the folder and import the video again.
