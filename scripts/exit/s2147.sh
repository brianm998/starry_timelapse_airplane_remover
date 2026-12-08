#!/usr/bin/env bash
# s2147 exit check for task #2123: selective minFramesChanged admits the 8 changed frames measured on ubuntu.
set -euo pipefail
v="$(python3 -c 'import json;print(json.load(open("removal_tools/thresholds.json"))["selective"]["minFramesChanged"])')"
[ "$v" -le 8 ] && [ "$v" -ge 1 ] || { echo "FAIL: minFramesChanged=$v"; exit 1; }
echo "s2147 OK: selective.minFramesChanged=$v"
