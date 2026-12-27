# 3913: which containers the Render Video dialog offers

2026-12-26, task #4029.

`ffmpeg/muxer_codecs.c` lists a container for an encoder when:

- `avformat_query_codec` answers 1. It answers a negative number when the muxer cannot say, which C counted as yes, so
  muxers with no codec table listed every encoder.
- or the pair is in the generator's `known_holders`: real containers (MPEG-TS, MPEG-PS, MXF, GXF, Ogg, SWF) that answer
  "unknown", each checked by encoding into it and reading the codec back with ffprobe.

Muxers that do not write one video file (checksums, network streams, segmenters, playlists, audio and icon files) list
nothing.

`image2pipe` is listed only for still-image codecs no video container takes (BMP, PPM, QOI and the like), so that no codec
the dialog offered before loses its last container. For some of them (PAM, bitpacked) ffprobe cannot read the frames back;
they could not be rendered into a playable video before either.

Every muxer stays an `FFmpegMuxer` case, so a `config.json` naming one that is no longer offered still loads.
