# 1494 — What a run deletes after rendering a video from a video

Task #1514. Owner decision: video in, video out deletes the output frames and the extracted frames and keeps config.json.

- **The config records the video.** `Config.sourceVideoPath`, set by `Config.set(videoInfo:)` from `VideoInfo.sourcePath`
  (which `readVideoInfo` fills in), so the cli, gui and daemon record it without code of their own. The video settings it sits
  beside all have defaults, so they cannot say whether a video was imported. It is not a user setting: no proto field, no UI row.
  A config saved before this has none, and its frames are kept.
- **A folder of frames given as an image sequence is an image sequence**, even if it holds an `extraction.json`.
- **Extracted frames need proof**: the folder's `extraction.json` must name the config's video. Without it they are kept.
- **Folders are not removed wholesale.** The output folder can be one the user named and the frames folder one that already
  existed, so only the files star writes are deleted, and a folder goes once empty.
- **In the frames folder, star's files are the ones the record implies** (its frame count, digits and format, plus the
  sound and the record), not the sequence's file list: a folder that already held the user's images lists those too. An
  output folder that is the frames folder follows the same rule. `cleanup.sh` does likewise.
- **The rendered video and the source video are never deleted**, wherever `--video-path` put the former.
- After this cleanup `star <temp>/config.json` has no frames to resume from; `--keep-temp-files` help says so.
