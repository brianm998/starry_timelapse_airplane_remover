#!/usr/bin/env bash
# s1763 exit check for task #1744: the help dialog's keys are in all 22 tables, the menu command and ids are registered,
# and PRIVACY.md has the help-request section. Static: no build, no GPU use.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
python3 i18n/check.py | tail -1
python3 -I - <<'PY'
import glob, json, os
keys = ["menu.help", "help.menu_item", "help.title", "help.summary", "help.what_happened", "help.what_happened.placeholder",
        "help.include_system", "help.public_notice", "help.send", "help.sent", "help.open_in_browser", "help.copy_link",
        "help.error.rate_limited", "help.error.disabled", "help.error.rejected", "help.error.server", "help.error.network"]
d = "StarCore/Sources/StarCore/Resources/Localizations/"
files = [f for f in glob.glob(d + "*.json") if not f.endswith("languages.json")]
assert len(files) == 22, len(files)
for f in files:
    t = json.load(open(f))
    missing = [k for k in keys if k not in t]
    assert not missing, (f, missing)
cmds = json.load(open("gherkin/ui/commands.json"))
assert any(c["id"] == "getHelp" and c["menu"] == "help" for c in cmds["commands"]) and cmds["menus"]["help"] == "menu.help"
ids = json.load(open("gherkin/ui/ids.json"))["ids"]
assert "helpdialog.send" in ids
assert "Help Requests" in open("PRIVACY.md").read()
print("s1763 OK")
PY
