#!/usr/bin/env bash
# s2398: the stage note and decision record exist.
set -eu
cd "$(dirname "$0")/../.."
test -f docs/stages/s2398.md
test -f docs/decisions/2173-desktop-protoc-429-not-a-code-failure.md
