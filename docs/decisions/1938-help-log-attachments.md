# 1938 — help-request logs: private draft release, own gzip, cron-owned retention

Logs go to a draft release `help-<issue number>` in the relay's private repository, never into the public issue; the issue gets only a count and the release link. The upload token is one random 128-bit value per request, and each file can be sent once (a failed upload frees it).

Retention is driven by the registry's `hl:<id>` records, not by listing the repository's releases: the cron deletes the release each record names. That cannot touch an `incoming-*` release, and costs no list calls inside the 50-subrequest budget. A release the relay made but could not record is not found by the cron (the issue is still answered, with `logs_error`).

StarCore links no zlib and Foundation on Linux and Windows has no compressor, so `HelpLogAttachment` ships a small DEFLATE (LZ77, fixed Huffman) in Swift; it is checked against the system `gzip -dc`.

Rejected: public issue attachments (public), `incoming-` tag prefix (horizon drain and cleanup treat it as submissions), listing releases in the cron (call budget).
