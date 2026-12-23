# 3448: An abandoned video open takes back what it made

## Context

A background extraction belongs to the session, but until the client has the session only the open knows about it.
A failure or cancel in that time left ffmpeg running, and a late cancel left a hidden session.

## Decision

- The open stops the extraction and waits for its writers, then removes the frames folder only if it created it.
- A resumed folder is stopped, never deleted.
- Cancellation is checked again after `didOpen()`; a cancelled open closes and removes the session.

The core's own cancellation inside `startVideoExtraction` is unchanged.
