# The .deb libc6 floor is derived from the shipped binaries

The `libc6 (>= X)` of a Linux .deb is computed at packaging time from what the package's ELF files import
(`scripts/deb-glibc-floor.sh`), never written by hand: it follows the build machine's glibc, which changes with the CI
image. Packaging fails if no version can be read; there is no fallback number.

Only glibc is covered. Floors for libstdc++ and the other libraries are not derived here.
