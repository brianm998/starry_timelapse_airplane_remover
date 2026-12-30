# 4410: GPU pools are off only while that can help

Task #4556. Replaces "off while any reservation waits" (`MemoryMonitor.reserve`).

**When off.** A reservation is waiting, and the effective budget is below the structural one, or the reality brake is
holding, or the pressure level is not normal (`droppingPoolsCanHelp`). Pooled bytes are not on the ledger, so a waiter
held by the ledger alone gains nothing from emptying the pools.

**Back on.** Once the condition has been false for 5 s of drain passes, even with waiters queued. At once when the
queue empties, as before: nothing is then waiting for the memory, and a run's end must not leave pooling off.

**Not measured.** Whether the 5 s delay is the right length.
