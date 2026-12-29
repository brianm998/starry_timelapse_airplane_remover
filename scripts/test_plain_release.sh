#!/usr/bin/env bash
# Tests scripts/plain-release.sh with a stub gh that records its calls (nothing reaches GitHub), and that no
# tag push starts cli.yml or kotlin-client.yml.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0
check() { # <name> <command...>
    local name="$1"; shift
    if "$@"; then echo "ok: $name"; else echo "FAIL: $name"; fail=1; fi
}

# A1: the two release workflows have no tag trigger under push and keep their other triggers.
triggers_ok() { # <workflow file>
    python3 - "$1" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
on = re.search(r"^on:\n((?:(?:[ #].*)?\n)+)", text, re.M).group(1)
def section(name):
    m = re.search(rf"^  {name}:.*\n((?:(?:    .*|\s*#.*|)\n)*)", on, re.M)
    return None if m is None else m.group(1)
push, pull = section("push"), section("pull_request")
ok = (push is not None and pull is not None and section("workflow_dispatch") is not None
      and not re.search(r"^\s*tags(-ignore)?:", push, re.M)
      and "branches: [main, develop]" in push and "branches: [main, develop]" in pull)
sys.exit(0 if ok else 1)
PY
}
for workflow in cli kotlin-client; do
    check "A1 $workflow.yml triggers" triggers_ok "$root/.github/workflows/$workflow.yml"
done

# ─── the stub gh ───
mkdir "$T/bin"
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env python3
import json, os, sys
state = os.environ["STUB"]
args = sys.argv[1:]
with open(state + "/calls", "a") as log:
    log.write(json.dumps(args) + "\n")
fx = json.load(open(state + "/fixture.json"))
def option(name):
    return args[args.index(name) + 1]
if args[0] == "api":
    path = next(a for a in args[1:] if a.startswith("repos/o/r/"))
    if "/matching-refs/" in path:
        print(json.dumps(fx["refs"]))
    elif "/git/tags/" in path:
        print(json.dumps({"object": {"sha": "c0ffee"}}))
    elif "/contents/" in path:
        assert path.endswith("?ref=c0ffee"), path
        name = path.split("/")[-1].split("?")[0]
        sys.stdout.write(open(state + "/workflows/" + name).read())
    else:
        sys.exit("unexpected api path " + path)
elif args[:2] == ["release", "list"]:
    print(json.dumps(fx["releases"]))
elif args[:2] == ["release", "view"]:
    if args[2] == "release/1.0.2-7":
        print(json.dumps(fx["release"]))
    else:
        draft = json.load(open(state + "/draft.json"))
        print(json.dumps(draft))
elif args[:2] == ["release", "download"]:
    sizes = {a["name"]: a["size"] for a in fx["release"]["assets"]}
    for i, a in enumerate(args):
        if a == "--pattern":
            name = args[i + 1]
            open(option("--dir") + "/" + name, "w").write("x" * sizes[name])
elif args[:2] == ["release", "create"]:
    open(state + "/notes", "w").write(open(option("--notes-file")).read())
    json.dump({"isDraft": True, "assets": []}, open(state + "/draft.json", "w"))
elif args[:2] == ["release", "upload"]:
    if os.environ.get("FAIL_UPLOAD"):
        sys.exit("upload failed")
    files = args[args.index("--repo") + 2:]
    assets = [{"name": os.path.basename(f), "size": os.path.getsize(f)} for f in files]
    if os.environ.get("SHORT_UPLOAD"):
        assets[0]["size"] -= 1
    json.dump({"isDraft": True, "assets": assets}, open(state + "/draft.json", "w"))
elif args[:2] == ["release", "edit"]:
    pass
else:
    sys.exit("unexpected gh call: " + " ".join(args))
STUB
chmod +x "$T/bin/gh"

# A fresh stub state: a good MASON release, with this repository's own workflow files at its commit.
setup() {
    export STUB="$T/state"
    rm -rf "$STUB"
    mkdir -p "$STUB/workflows"
    cp "$root/.github/workflows/cli.yml" "$root/.github/workflows/kotlin-client.yml" "$STUB/workflows/"
    python3 - "$STUB/fixture.json" <<'PY'
import json, sys
names = ["star_cli_1.0.2.pkg", "star_cli_1.0.2_amd64.deb", "star_cli_1.0.2_windows_x64.zip",
         "star_cli_1.0.2_windows_x64_setup.exe", "star_app_1.0.2.pkg", "Star-Desktop_1.0.2.dmg",
         "Star-Desktop_1.0.2_amd64.deb", "Star-Desktop-1.0.2.exe"]
json.dump({
    "release": {"isDraft": False, "isPrerelease": False, "name": "star 1.0.2", "body": "What is new\n- a fix\n",
                "assets": [{"name": n, "size": 10 + i} for i, n in enumerate(names)]},
    "refs": [{"ref": "refs/tags/release/1.0.2-7", "object": {"type": "tag", "sha": "7a9"}}],
    "releases": [{"tagName": "release/1.0.2-7"}],
}, open(sys.argv[1], "w"))
PY
}
edit_fixture() { # <python statement on fx>
    python3 -c 'import json,sys; p=sys.argv[1]; fx=json.load(open(p)); exec(sys.argv[2]); json.dump(fx,open(p,"w"))' \
        "$STUB/fixture.json" "$1"
}
run() { # <args...>; sets status and out
    status=0
    out="$(PATH="$T/bin:$PATH" GITHUB_REPOSITORY=o/r bash "$root/scripts/plain-release.sh" "$@" 2>&1)" || status=$?
}
said() { case "$out" in *"$1"*) return 0 ;; *) echo "$out"; return 1 ;; esac; }
# The writing calls the stub saw, one "release <verb>" per line.
writes() {
    python3 - "$STUB/calls" <<'PY'
import json, sys
for line in open(sys.argv[1]):
    a = json.loads(line)
    if a[0] == "api":
        if any(x.startswith(("-X", "-f", "-F", "--method", "--field", "--raw-field", "--input")) for x in a):
            print("api write")
    elif a[:2] not in (["release", "view"], ["release", "list"], ["release", "download"], ["repo", "view"]):
        print(" ".join(a[:2]))
PY
}
no_writes() { [ -z "$(writes)" ] || { writes; return 1; }; }
not_published() { case "$(writes)" in *"release edit"*) return 1 ;; esac; }

# A2: the default run checks, prints and writes nothing.
setup
run release/1.0.2-7
check "A2 check run succeeds" [ "$status" = 0 ]
check "A2 check run says what it would do" said "would create release/1.0.2 "
check "A2 check run lists the files" said "Star-Desktop-1.0.2.exe"
check "A2 check run makes no writing call" no_writes

# A3: each refusal, with --publish so that a missed one would write.
refused() { # <name> <message>
    run release/1.0.2-7 --publish
    check "A3 $1 is refused" [ "$status" != 0 ]
    check "A3 $1 says why" said "$2"
    check "A3 $1 writes nothing" no_writes
}
setup; edit_fixture 'fx["release"]["isDraft"]=True'; refused "a draft" "still a draft"
setup; edit_fixture 'fx["release"]["isPrerelease"]=True'; refused "a prerelease" "is a prerelease"
setup; edit_fixture 'del fx["release"]["assets"][5]'; refused "a missing file" "missing: Star-Desktop_1.0.2.dmg"
setup; edit_fixture 'fx["refs"].append({"ref":"refs/tags/release/1.0.2","object":{"type":"commit","sha":"c0ffee"}})'
refused "an existing plain tag" "tag release/1.0.2 already exists"
setup; edit_fixture 'fx["releases"].append({"tagName":"release/1.0.2"})'
refused "an existing plain release" "a release release/1.0.2 already exists"
for workflow in cli kotlin-client; do
    setup
    awk '/^  pull_request:/ { print "    tags: [\047release/*\047, \047!release/*-*\047]" } { print }' \
        "$root/.github/workflows/$workflow.yml" > "$STUB/workflows/$workflow.yml"
    refused "an old $workflow.yml" "$workflow.yml at release/1.0.2-7's commit (c0ffee) still starts on release tags"
done
setup; printf 'on: [push]\njobs: {}\n' > "$STUB/workflows/cli.yml"
refused "an unfiltered push trigger" "still starts on release tags"

# A4: draft, upload, compare, publish.
setup
run release/1.0.2-7 --publish
check "A4 publish succeeds" [ "$status" = 0 ]
order() {
    python3 - "$STUB/calls" "$STUB/notes" <<'PY'
import json, sys
calls = [json.loads(l) for l in open(sys.argv[1])]
steps = [(i, a) for i, a in enumerate(calls) if a[0] == "release" and a[2] == "release/1.0.2"]
assert [a[1] for _, a in steps] == ["create", "upload", "view", "edit"], steps
create, upload, _, edit = [a for _, a in steps]
assert "--draft" in create and create[create.index("--target") + 1] == "c0ffee", create
assert create[create.index("--title") + 1] == "star 1.0.2", create
assert open(sys.argv[2]).read() == "What is new\n- a fix\n"
assert len(upload[upload.index("--repo") + 2:]) == 8, upload
assert "--draft=false" in edit and "--latest=false" in edit, edit
PY
}
check "A4 order is draft, upload, compare, publish with latest off" order
check "A4 only the plain release is written" [ "$(writes)" = "$(printf 'release create\nrelease upload\nrelease edit')" ]

# A5: a failed or short upload leaves the draft unpublished.
setup
FAIL_UPLOAD=1 run release/1.0.2-7 --publish
check "A5 a failed upload fails" [ "$status" != 0 ]
check "A5 a failed upload publishes nothing" not_published
check "A5 says how to remove the draft" said "gh release delete release/1.0.2 --repo o/r --yes"
setup
SHORT_UPLOAD=1 run release/1.0.2-7 --publish
check "A5 a short file fails" [ "$status" != 0 ]
check "A5 a short file publishes nothing" not_published
check "A5 a short file is named" said "expected size"

if [ "$fail" != 0 ]; then exit 1; fi
echo "plain-release checks passed"
