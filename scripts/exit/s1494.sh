#!/usr/bin/env bash
# s1494 exit check for task #1490: the mac gui UI failures carry the app's trace and the runner's state to the ticket.
# Runs the summary's tests and greps the sources: no app build, no star run, no UI.
set -euo pipefail
cd "$(dirname "$0")/../.."
runner=gui/starUITests/GuiFeatureRunner.swift

grep -qF 'after click:|ui state:' gherkin/summarize-xctest-failures.sh || { echo "FAIL: the summary drops the new lines"; exit 1; }
grep -qF '"\nui state: ' "$runner" || { echo "FAIL: the runner writes no ui state line"; exit 1; }
grep -qF 'UITestTrace.swift in Sources' gui/star.xcodeproj/project.pbxproj || { echo "FAIL: UITestTrace is not in the app"; exit 1; }
grep -qF 'enabled ?? ViewModel.uiTestProbes' gui/star/UITestTrace.swift || { echo "FAIL: the trace is not gated on the probes"; exit 1; }
for file in OutlierGroupView FrameEditView BottomRightView; do
  grep -qF 'UITestTrace.note(' "gui/star/$file.swift" || { echo "FAIL: $file traces nothing"; exit 1; }
done

cd pipeline
uv run pytest tests/test_xctest_failure_summary.py tests/test_gherkin_workflow.py
echo "s1494 OK"
