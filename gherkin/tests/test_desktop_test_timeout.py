"""Every desktop Compose UI test that runs a real stard sets its own time limit: Compose's default is 1 minute."""
import re
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
DIR = ROOT / "star-desktop/src/gherkinTest/kotlin/com/star/desktop/gherkin"
FILES = ["DesktopFeatureRunner.kt", "UiSnapshotTest.kt", "SettingsSheetLiveApplyTest.kt"]


def arguments(text, start):
    """The text inside the parentheses opening at `start`, or "" for a call without them."""
    if not text[start:].startswith("("):
        return ""
    depth = 0
    for i in range(start, len(text)):
        depth += {"(": 1, ")": -1}.get(text[i], 0)
        if depth == 0:
            return text[start + 1:i]
    return ""


@pytest.mark.parametrize("name", FILES)
def test_every_call_passes_a_test_timeout(name):
    text = (DIR / name).read_text(encoding="utf-8")
    calls = [m for m in re.finditer(r"\brunDesktopComposeUiTest\b", text)
             if not text[text.rfind("\n", 0, m.start()) + 1:m.start()].startswith("import ")]
    assert calls, f"{name} has no runDesktopComposeUiTest call"
    for call in calls:
        line = text.count("\n", 0, call.start()) + 1
        assert re.search(r"\btestTimeout\s*=", arguments(text, call.end())), f"{name}:{line} passes no testTimeout"
