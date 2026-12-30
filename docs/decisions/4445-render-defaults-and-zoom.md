# 4445: render setting defaults and edit view zoom, the same in both clients

## Render Video pickers

A value that is still valid is kept. Otherwise: the first encoder, the first pixel format of the list
(`VideoExport.prioritized`), and the codec's default container (`FFmpegCodec.defaultMuxers`). A codec change also moves
the container when the old one is not among the new codec's defaults, so H.264 in mp4 changed to VP9 gives WebM.
A stored container that is not a default stays as long as the codec does not change.

## Zoom over a resize

The zoom stays as far above fit as it was (the desktop's `FrameTransform.userZoom`), inside the new limits: at fit it
stays at fit, and a view twice as close as fit stays twice as close. The absolute scale therefore follows the window.
Keeping the absolute scale in the gui was not chosen because the desktop does not do that.
