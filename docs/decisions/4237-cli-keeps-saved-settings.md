# 4237 — the cli keeps a folder's saved settings

- `star <folder>` starts from the folder's saved config; only flags that were typed change it, and the result is saved.
- When the input is a video and the saved config names that same video, the saved render settings (frame rate, codec,
  encoder, pixel format, muxer) stay: they may have been chosen in the app. Only `hasAudio` is read again from the file.
  Any other video brings its own settings. The daemon and the Mac gui differ: after reopening they still take the
  render settings from the video.
- A saved `sourceVideoPath` is kept for a run on the extracted frames folder, so `--render-video` cleans up after it as a
  run on `star_temp_<name>/config.json` does.
