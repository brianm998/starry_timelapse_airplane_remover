#!/usr/bin/env python3
"""Session-hook rewrite for `[hook.bash]` (`mason hook bash`): command on stdin, command to run on stdout.

Rewrites an unsigned gui `xcodebuild` (`CODE_SIGNING_ALLOWED=NO`, `CODE_SIGN_IDENTITY=-`) to
`.mason/scripts/xcodebuild-signed.sh` (task #888): an unsigned test host is a new TCC identity every build.
Anything else is printed unchanged. Stdlib only.
"""

import os
import re
import sys

XCODEBUILD_SEGMENT = re.compile(
    r"(?P<pre>(?:^|[;&|(\n])\s*)(?:[\w./-]+/)?xcodebuild\b(?P<args>[^;&|\n]*)"
)
UNSIGNED = re.compile(r"(?<!\S)(?:CODE_SIGNING_ALLOWED=NO|CODE_SIGN_IDENTITY=-)(?!\S)")
SIGNED_WRAPPER = ".mason/scripts/xcodebuild-signed.sh"


def sign_gui_builds(command: str) -> str:
    if os.environ.get("STAR_TEST_SIGN_IDENTITY") == "-" or "xcodebuild-signed.sh" in command:
        return command

    def fix(m: re.Match[str]) -> str:
        args = m.group("args")
        if "gui/star.xcodeproj" not in args or not UNSIGNED.search(args):
            return m.group(0)
        args = re.sub(r"[ \t]{2,}", " ", UNSIGNED.sub("", args))
        return f"{m.group('pre')}{SIGNED_WRAPPER}{args.rstrip() if not args.endswith(' ') else args}"

    return XCODEBUILD_SEGMENT.sub(fix, command)


if __name__ == "__main__":
    text = sys.stdin.read()
    try:
        sys.stdout.write(sign_gui_builds(text))
    except re.error:
        sys.stdout.write(text)
