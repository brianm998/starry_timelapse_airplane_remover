#!/usr/bin/env bash
# s1520 exit check for task #1515: the cleanup-after-render pieces exist in StarCore, the daemon and both clients, and every new
# ui key is translated. The behaviour is covered by the suites named in docs/decisions/1510-cleanup-after-render.md; this only
# checks that nothing was left out (no star run, no GPU use).
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."

need() { grep -q -- "$2" "$1" || { echo "FAIL: $1 lacks $2"; exit 1; }; }
need StarCore/Sources/StarCore/Config.swift "intermediateDataDeleted"
need StarCore/Sources/StarCore/RunCleanup.swift "func markDeleted"
need daemon/proto/star.proto "message CleanupRunRequest"
need daemon/Sources/stard/Dispatcher.swift "Cleanup.Run"
need gui/star/DeleteIntermediateView.swift "DeleteIntermediateView"
need star-desktop/src/main/kotlin/com/star/desktop/ui/dialogs/DeleteIntermediateDialog.kt "DeleteIntermediateDialog"
diff <(grep -v '^option java_' daemon/proto/star.proto) <(grep -v '^option java_' star-desktop/proto/star.proto) >/dev/null \
  || { echo "FAIL: the two star.proto copies differ"; exit 1; }

python3 -I - <<'PY'
import json, glob, sys
keys = ["ui.delete_intermediate_files", "ui.delete_intermediate_files_frees", "ui.delete_intermediate_files_frames", "ui.delete",
        "ui.keep_the_files_and_stop_asking_after_a_render", "ui.offer_to_delete_intermediate_files",
        "ui.offer_to_delete_intermediate_files_help", "ui.intermediate_files_delete_failed", "ui.frames_deleted_after_rendering",
        "ui.frames_deleted_after_rendering_detail", "ui.working_files_deleted_after_rendering", "ui.reveal_video",
        "ui.import_video_again", "ui.the_original_video_is_missing"]
d = "StarCore/Sources/StarCore/Resources/Localizations/"
en = json.load(open(d + "en.json"))
for f in sorted(glob.glob(d + "*.json")):
    if f.endswith(("languages.json", "en.json")): continue
    t = json.load(open(f))
    for k in keys:
        assert k in t, (f, k)
        assert t[k] != en[k], (f, k, "same as English")
print("all", len(keys), "keys translated in 21 tables")
PY
python3 i18n/check.py >/dev/null
echo "s1520 OK"
