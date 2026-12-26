# 3818: what an imported video's render settings are

2026-12-26, task #4028.

The container comes from the lower-cased extension: mp4 and m4v are mp4, mov is mov, mkv is matroska, webm is webm, avi is
avi. ffmpeg's `m4v` muxer is a raw MPEG-4 stream, not what an `.m4v` file is. Any other extension is taken as a muxer name,
else mov.

The codec, encoder, pixel format and container then pass through `FFmpegCodec.consistentSettings`, because the cli's render
and the daemon's export use them as they are. A source codec star cannot encode (VC-1) is replaced; so the settings may
differ from the source's where keeping them would fail the render.
