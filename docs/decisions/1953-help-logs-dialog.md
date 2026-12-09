# 1953 — help dialog "Attach recent logs"

Both clients get an opt-in toggle under the system details, off by default. With it on the dialog lists the candidates (name, size before trimming), says the logs are cleaned, shared only with the maintainers and deleted after 90 days, and offers Show in Finder (gui) / Open folder (desktop, `FileReveal`).

The gui reads `HelpLogAttachment.candidates()` once when the dialog opens and sends through `HelpRequestClient.send(_:logs:onProgress:)`; trimming, scrubbing and gzip run off the main actor. The desktop asks the engine (`Help.ListLogs`) and sets `attach_logs` on `Help.Submit`. Because `Help.Submit` is one RPC, the desktop shows "Sending N logs…" without a running count; the gui shows the same text and a determinate bar.

The folder the desktop reveals is the parent of `engineLogPath`; it selects the newest listed file. The proto is unchanged: `ListLogs` stays name and size.

A log the gui could not read is reported with the ones the relay did not accept, by upload name (`<name>.txt.gz`).
