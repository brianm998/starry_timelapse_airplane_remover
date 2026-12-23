# 3437: A painted horizon that cannot be saved is reported, also when the painter is closing

Decision: StarCore throws `HorizonSaveError` when a painted mask or the tuned parameters do not reach
the disk. Closing the painter with H or the panel button reports that in each client's app-level error
dialog; the desktop client's log-only copy of the mac's `try?` is gone. The painter still closes.
The computed (merged) reference is only a cache, so a failed write of it is logged and the run goes on.

Not verified: nothing was reproduced in a running client with a full or unplugged disk. The evidence is
tests that save into a read-only folder, and a desktop test against a daemon that answers with an error.
