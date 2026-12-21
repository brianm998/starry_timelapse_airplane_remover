# Preserve readable video download names

Extracted frames live next to the video and configurations retain sourceVideoPath. Prefer the server's UTF-8 filename, then its plain filename, the final URL component and finally video. Strip directories and sanitize the name before saving.

Keep a supported extension or infer one from the container and then the media type. Use mkv for WebM so existing video detection accepts the file. Number collisions starting at 2 and count partial downloads as occupied to avoid reusing an in-progress name.
