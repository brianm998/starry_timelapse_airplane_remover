# 4448: what "available memory" means on Windows

The smaller of `ullAvailPhys` and `ullAvailPageFile` from `GlobalMemoryStatusEx`.

`ullAvailPageFile` is the commit still available. Windows fails an allocation at the commit limit
even with physical memory free, so physical memory alone would overstate what star can take; the
commit figure alone includes page file, which star should not plan to swap into.
