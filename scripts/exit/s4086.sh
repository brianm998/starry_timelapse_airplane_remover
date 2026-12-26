#!/usr/bin/env bash
# s4086 exit check for task #4156: the Windows ffmpeg build has perl, which libvpx's configure and make need.
# Reads the files only: no ffmpeg build. The Windows job itself is proven by CI on develop.
set -euo pipefail
cd "$(dirname "$0")/../.."

ruby -ryaml -e '
  steps = YAML.load_file(".github/workflows/ffmpeg-gpu.yml")["jobs"]["windows"]["steps"]
  install = steps.find { |s| s["uses"].to_s.start_with?("msys2/setup-msys2@") }["with"]["install"].split
  abort "FAIL: the MSYS2 install list in ffmpeg-gpu.yml has no perl" unless install.include?("perl")
'
bash -n ffmpeg/build.sh
preflight="$(sed -n '/^preflight() {$/,/^}$/p' ffmpeg/build.sh)"
grep -Eq '^ *need_cmd perl ' <<<"$preflight" || { echo "FAIL: build.sh preflight does not require perl"; exit 1; }
grep -Eq 'windows\) hint=.* perl ' <<<"$preflight" || { echo "FAIL: the windows hint does not name perl"; exit 1; }
grep -Eq '^\| Windows \|.*[ `]perl[ `]' ffmpeg/README.md || { echo "FAIL: ffmpeg/README.md's Windows row does not name perl"; exit 1; }
echo "s4086 OK"
