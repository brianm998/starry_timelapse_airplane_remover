#!/usr/bin/env bash
# s1425 real-corpus check (owner's Mac only): the gate runs on the corpus and every case passes the committed
# baseline. Run as `mason run --needs compile --exclusive -- scripts/exit/s1425-real.sh`.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
log="$(mktemp "${TMPDIR:-/tmp}/s1425-gate.XXXXXX")"
horizon_corpus/gate.sh 2>&1 | tee "$log"
python3 - "$log" <<'PY'
import json, subprocess, sys

request = {"jsonrpc": "2.0", "id": 1, "method": "parser.parse", "params": {"text": open(sys.argv[1]).read()}}
done = subprocess.run(
    [sys.executable, "-B", "parser.py"], cwd=".mason/extensions/horizon-corpus",
    input=json.dumps(request) + "\n", capture_output=True, text=True, check=True,
)
reply = json.loads(done.stdout)
if "error" in reply:
    sys.exit(reply["error"]["message"])
for case in reply["result"]["tests"]:
    print(case["status"], case["name"], case.get("detail", ""))
failed = [c["name"] for c in reply["result"]["tests"] if c["status"] != "pass"]
sys.exit(f"s1425-real: {len(failed)} cases regressed" if failed else 0)
PY
echo "s1425-real OK"
