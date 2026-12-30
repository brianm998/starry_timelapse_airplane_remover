# 4339: output frames keep the input's ICC profile and EXIF

- **No colour conversion.** Pixels stay in the input's colour space; the output is tagged with the input's profile.
- **Own parsing, no dependency.** ImageIO is Apple only, and star runs on Linux and Windows too.
- **A TIFF is appended to.** The profile, the Exif and GPS directories and a new first directory go at the end of the
  file, and the header's pointer is changed last. No pixel is rewritten.
- **Carried from a TIFF:** the profile, the descriptive tags (make, model, date and the like), Exif, Interop and GPS.
  Not Orientation, since OpenCV has already turned the pixels, and not the MakerNote, whose internal offsets would break.
- **Carried from a JPEG:** the Exif segment and the profile segments. Orientation stays (OpenCV does not turn a JPEG
  read unchanged). The thumbnail is unlinked and zeroed, because it shows the frame before removal. GPS stays: it is
  the user's own output.
- **Damage never costs a frame.** A bad profile or EXIF block is left out with a log line. Only a failed flush fails
  the save, as it does without metadata.
