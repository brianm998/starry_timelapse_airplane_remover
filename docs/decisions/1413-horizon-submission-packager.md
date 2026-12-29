# 1413 — Horizon submission packager

- **Reduced-only extras.** An extra frame sent without full resolution is one lossless file under
  `frames-reduced/` (its own size when the long edge is 3200 or less), and `frames[].file` points there.
  Nothing shrunk is put in `frames/`, which holds originals. Ingest allows that folder only for `role: extra`,
  requires the size to be the mask's fitted to 3200, skips the dark-sky check on it, and keeps and lists it.
  Anything scoring such a frame against the mask must scale the mask first.
- **No reduced copies from clients.** A frame sent in `frames/` is not also sent reduced (the copies were
  27% of a large upload). Ingest makes them when it accepts a submission.
- **`auto_mask`** is null, or a list of `{file: "auto-masks/...", sha256, applies_to}` shaped like `masks`.
  `star_version` is set only when it is present.
- **Capture.** The automatic mask is copied to `<temp>/horizonAuto/` when the painter is seeded and before a
  save, only while nothing is painted (moving: on that frame; stationary: nothing in `horizonReference/` but
  the automatic `reference.tiff` and tuned parameters). It never computes a mask. It cannot go in
  `horizonReference/`, where any extra file marks `reference.tiff` as painted.
- **Location.** Every doubt counts: an unparseable file, BigTIFF, compressed PNG text, a trailing video or
  Exif block. A JPEG loses its Exif, XMP, Photoshop, multi-picture and comment segments without re-encoding
  (so the orientation tag goes too, matching the raw pixel layout star reads). A TIFF or PNG is decoded and
  written again, which keeps pixels and depth and drops all metadata, including later TIFF pages. A JPEG that
  cannot be parsed is refused.
- **Masks** are written as 8-bit gray, thresholded at half range.

## Wording for the NAS README (owner to apply; this change does not write there)

- `frames-reduced/<name>`: reduced copies (long edge 3200 px, same bit depth, lossless), made by ingest;
  clients do not send them. An extra frame sent without full resolution exists only here, and its
  `frames[].file` points here.
- `auto-masks/<name>`: the automatic masks, when sent.
- `auto_mask`: null, or a list of `{file, sha256, applies_to}`.
- `overlay.jpg`: the first masked frame, long edge 800, with the mask's edge in red.
