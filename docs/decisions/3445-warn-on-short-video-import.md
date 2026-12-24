# 3445: A video imported short is kept, with a warning

Decision: `VideoFrameSource` posts a `videoImportedShort` warning when fewer frames came out than the
video's own exact count, or when a sweep from the first frame reported ffmpeg decode errors (ffmpeg
exits 0 in that case). The frames are kept, and the count is not recorded as exact. A count that was
only an estimate says nothing without decode errors. Seeking sweeps and jumps are ignored for errors,
because a seek can report them about a healthy video.

Limit: `StarWarnings` drops a repeat of a kind for 30 seconds, so a second damaged video finishing
within that time in the same gui or daemon process is not reported.
