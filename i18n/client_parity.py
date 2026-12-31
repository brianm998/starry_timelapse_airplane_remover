#!/usr/bin/env python3
"""Fail when one client uses a catalogue key the other never references.

    ./client_parity.py            print one-sided keys that are not allowlisted; exit 1 if any
    ./client_parity.py --report   print every one-sided key, allowlisted or not (exit 0)
    ./client_parity.py --root DIR scan another tree (the tests do)

gui  = gui/star + StarCore Swift sources.  desktop = star-desktop/src/main Kotlin + stard Swift.
A key counts as used when a string literal equals it, or when an interpolated literal
("tool.help.\\(x)", "ui.horizon_line.${x}") has a prefix it starts with. Only keys in en.json count.
Comments are not scanned. An interpolation straight after a namespace ("ui.\\(x)", "tool.${x}")
would count every key there as used, so it is an error: write the keys out in full.
i18n/client-parity-allowlist.json maps "<key or prefix*>" to {"side", "why"}.
"""
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
CATALOGUE = os.path.join("StarCore", "Sources", "StarCore", "Resources", "Localizations", "en.json")
ALLOWLIST = os.path.join("i18n", "client-parity-allowlist.json")
SIDES = {
    "gui": [("gui/star", ".swift"), ("StarCore/Sources/StarCore", ".swift")],
    "desktop": [("star-desktop/src/main", ".kt"), ("daemon/Sources/stard", ".swift")],
}
LITERAL = re.compile(r'"([A-Za-z0-9_.]+)"')
STRING_START = re.compile(r'(#*)("""|")')
CHAR = re.compile(r"'(?:\\u[0-9a-fA-F]{4}|\\.|[^\\'\n])'")
DYNAMIC = re.compile(r'"([A-Za-z0-9_.]*)(?:\\\(|\$)')


BARE = re.compile(r"[A-Za-z0-9_]+\.")


def strip_comments(text, kotlin):
    """`text` with // and /* */ comments blanked (newlines kept), leaving string literals alone.
    Knows nested block comments, triple-quoted and Swift #"raw"# strings, Kotlin character
    literals, and the code inside \\(...) and ${...}, which may hold strings of its own."""
    out, i, size = [], 0, len(text)
    # innermost last: ["code", open bracket, close bracket, depth] or ["string", quote, hashes]
    stack = [["code", "", "", 0]]
    while i < size:
        top = stack[-1]
        if top[0] == "string":
            quote, hashes = top[1], top[2]
            opener = "${" if kotlin else "\\" + "#" * hashes + "("
            if text.startswith(quote + "#" * hashes, i):
                stack.pop()
                step = len(quote) + hashes
            elif text.startswith(opener, i):
                stack.append(["code", "{" if kotlin else "(", "}" if kotlin else ")", 0])
                step = len(opener)
            elif text[i] == "\\" and not hashes and not (kotlin and quote == '"""'):
                step = 2
            elif text[i] == "\n" and quote == '"':
                stack.pop()  # an unterminated string ends with its line
                step = 1
            else:
                step = 1
        elif text.startswith("//", i):
            end = text.find("\n", i)
            end = size if end < 0 else end
            out.append(" " * (end - i))
            i = end
            continue
        elif text.startswith("/*", i):
            depth, end = 1, i + 2
            while end < size and depth:
                if text.startswith("/*", end):
                    depth, end = depth + 1, end + 2
                elif text.startswith("*/", end):
                    depth, end = depth - 1, end + 2
                else:
                    end += 1
            out.append(re.sub(r"[^\n]", " ", text[i:end]))
            i = end
            continue
        else:
            match = STRING_START.match(text, i)
            char = CHAR.match(text, i) if kotlin else None
            if match:
                stack.append(["string", match.group(2), len(match.group(1))])
                step = match.end() - i
            elif char:
                step = char.end() - i
            else:
                step = 1
                if text[i] == top[1]:
                    top[3] += 1
                elif text[i] == top[2]:
                    if top[3]:
                        top[3] -= 1
                    else:
                        stack.pop()
        out.append(text[i:i + step])
        i += step
    return "".join(out)


def files(root, sub, ext):
    for base, _, names in os.walk(os.path.join(root, sub)):
        for name in names:
            if name.endswith(ext):
                yield os.path.join(base, name)


def scan(root, side, english):
    """The keys `side` uses, and (file, prefix) for each interpolation that covers a whole namespace."""
    exact, prefixes, bare = set(), set(), []
    namespaces = {k.split(".")[0] + "." for k in english if "." in k}
    for sub, ext in SIDES[side]:
        for path in files(root, sub, ext):
            with open(path, encoding="utf-8", errors="replace") as handle:
                text = strip_comments(handle.read(), ext == ".kt")
            exact.update(k for k in LITERAL.findall(text) if k in english)
            for prefix in DYNAMIC.findall(text):
                if BARE.fullmatch(prefix) and prefix in namespaces:
                    bare.append((os.path.relpath(path, root), prefix))
                elif prefix:
                    prefixes.add(prefix)
    used = set(exact)
    for key in english:
        if any(key.startswith(p) for p in prefixes):
            used.add(key)
    return used, bare


def one_sided(root):
    with open(os.path.join(root, CATALOGUE), encoding="utf-8") as handle:
        english = json.load(handle)
    (gui, gui_bare), (desktop, desktop_bare) = scan(root, "gui", english), scan(root, "desktop", english)
    sided = {**{k: "gui" for k in gui - desktop}, **{k: "desktop" for k in desktop - gui}}
    return sided, sorted(set(gui_bare + desktop_bare))


def allowed(key, allowlist):
    for pattern in allowlist:
        if pattern == key or (pattern.endswith("*") and key.startswith(pattern[:-1])):
            return True
    return False


def main(argv):
    root = os.path.join(HERE, "..")
    if "--root" in argv:
        root = argv[argv.index("--root") + 1]
    path = os.path.join(root, ALLOWLIST)
    allowlist = {}
    if os.path.exists(path):
        with open(path, encoding="utf-8") as handle:
            allowlist = json.load(handle)
    sided, bare = one_sided(root)
    for name, prefix in bare:
        print(f"{name}: interpolated key \"{prefix}...\" covers the whole {prefix} namespace; write the keys out in full")
    if "--report" in argv:
        for key in sorted(sided):
            note = allowlist[key]["why"] if key in allowlist else (
                next((v["why"] for p, v in allowlist.items() if allowed(key, [p])), "NOT ALLOWLISTED"))
            print(f"{sided[key]:8} {key}  [{note}]")
        return 0
    bad = sorted(k for k in sided if not allowed(k, allowlist))
    for key in bad:
        print(f"only {sided[key]} references {key}")
    if bad:
        print(f"{len(bad)} one-sided catalogue key(s): port to the other client, or add to {ALLOWLIST} with a reason")
    if bad or bare:
        return 1
    print("client parity ok")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
