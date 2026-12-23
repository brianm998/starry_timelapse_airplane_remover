# 3446: A video render writes a partial file and renames it over the target

Decision: `VideoExport.encodeReplacing` has ffmpeg write `.<name>.<uuid>.partial.<ext>` beside the target
and renames it over the target on success, for the cli, the daemon and the mac gui. A failed or cancelled
render removes only that file. Partial files a kill left are swept by the next render into the folder,
once untouched for 15 minutes.

Muxers that write more than the named file (hls, dash, segment, image2 and the like) still write straight
to the target, because renaming the one file would orphan the others.

Sandbox: the mac gui has no save panel for the video. It writes into the output folder, which is granted
as a folder, so a sibling file is allowed. This was checked by reading the code, not by running a
sandboxed build.
