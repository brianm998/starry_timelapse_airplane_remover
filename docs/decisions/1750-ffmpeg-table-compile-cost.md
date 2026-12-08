# 1750: compile cost of the generated FFmpeg tables (#126)

Status: not measured, parked.

`FFmpegCodec.swift` (13,080 lines) and `FFmpegPixelFormat.swift` (4,596 lines) have no recorded compile time.
The measurement needs a clean release build of StarCore with `-driver-time-compilation` or
`-warn-long-function-bodies=200`. `run_check` offers no StarCore build (`unknown check "build"`), and shell
`swift build` is refused, so no number could be taken.

The owner decided to park #126 until `run_check` can run build-StarCore with a timing-flag release variant.
No code changed. When measured: under 5% of the StarCore build means close with the numbers; 5% or more means
move the switch properties to a data table with `FFmpegTableTests` unchanged.

| File | Compile time | Share of StarCore |
|---|---|---|
| FFmpegCodec.swift | not measured | - |
| FFmpegPixelFormat.swift | not measured | - |
| StarCore total | not measured | - |
