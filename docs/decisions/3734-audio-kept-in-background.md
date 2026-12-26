# 3734 — The sound of a video extracted in the background is kept in the background

Keeping the sound demuxes the whole video, so `startVideoExtraction` does not wait for it.

- `VideoInfo.hasAudio` (and `Config.hasAudio`) from `startVideoExtraction` means the video has sound, which may still be being
  kept, or may turn out not to be keepable; a render then goes without it. `decodeVideo` and `readVideoInfo` still return only
  when the sound is on disk, and `hasAudio` there means it was kept.
- A render waits for the job. Cancelling the render stops the wait, not the job.
- Closing the sequence stops the job. A later render that finds no sound extracts it again from the source video, only into a
  folder whose extraction record names that video.
