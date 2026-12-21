# 3322 — Keep the download result separate from progress

Each byte count supersedes the preceding count. A slow client would fall
behind if stard queued every callback during a large download. Keep only
the newest pending update with `bufferingNewest(1)` and allow the transport
to drop progress under load. Clients may see jumps in the received count.

The saved path or localized refusal is the outcome the client needs to
continue. Putting it in the same buffer could displace the only progress
update for a short download or expose the result to transport drops.
The worker finishes the progress stream on exit. After draining it, the
handler reads the worker result, sends a non-droppable `done` or `refused`
item, then ends the stream. Unexpected failures use the RPC error channel.
Cancellation propagates to the worker so StarCore can clean up the partial
file, and the handler suppresses the terminal response on cancellation.

## Verification

Inspection confirmed the one-item buffer and separate terminal send in
SessionHandlers.downloadVideo. The proto comparison passed. Build and test
results remain unconfirmed as recorded in [stage 3569](../stages/s3569.md).
Transport saturation has not been exercised.
