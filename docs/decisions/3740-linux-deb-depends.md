# 3740 — The Linux .debs' Depends come from dpkg-shlibdeps

## Decision

The shared-library dependencies of both Linux .debs are derived at packaging time by
`dpkg-shlibdeps` from the binaries each ships; no list is written by hand. A library that no Debian
package owns (a Swift toolchain `.so`, say) fails the build: there is no `--ignore-missing-info`.
The Desktop package keeps jpackage's Depends and has the bundled binaries' dependencies merged in.
The `libc6` floor is still the one `scripts/deb-glibc-floor.sh` computes.

## Trade-off

The package names are those of the build host, `ubuntu-24.04` (with its `t64` names), so the .debs
target Ubuntu 24.04+ and Debian trixie+. The `libc6` floor already implied that.
