#!/usr/bin/env bash
# Add a plain release/X.Y.Z release beside MASON's release/X.Y.Z-N, with the same commit, title, notes and files,
# so that installed copies of star 1.0.1 and older (they read only the plain form) are offered it.
# See docs/decisions/4327-plain-release-for-1-0-2.md.
#
#   scripts/plain-release.sh release/X.Y.Z-N             check only, and print what --publish would do
#   scripts/plain-release.sh release/X.Y.Z-N --publish   do it
#
# Needs gh (signed in, with write access for --publish) and python3. GITHUB_REPOSITORY overrides the repository.
set -euo pipefail

usage() { echo "usage: $0 release/X.Y.Z-N [--publish]" >&2; exit 2; }
die() { echo "ERROR: $*" >&2; exit 1; }

publish=false
tag=""
for arg in "$@"; do
    case "$arg" in
        --publish) publish=true ;;
        -*) usage ;;
        *) [ -z "$tag" ] || usage; tag="$arg" ;;
    esac
done
[[ "$tag" =~ ^release/([0-9]+\.[0-9]+\.[0-9]+)-[1-9][0-9]*$ ]] || usage
version="${BASH_REMATCH[1]}"
plain="release/$version"

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

tmp="$(mktemp -d)"
draft_started=false
published=false
finish() {
    local status=$?
    if [ "$draft_started" = true ] && [ "$published" != true ]; then
        echo "The publish of $plain did not finish. A draft $plain may be left on GitHub: look at it, and remove it with" >&2
        echo "    gh release delete $plain --repo $repo --yes" >&2
        echo "before running this again. $tag was not changed." >&2
    fi
    rm -rf "$tmp"
    exit "$status"
}
trap finish EXIT

# Each helper is a python program; `read` rather than $(cat <<...) because macOS has bash 3.2.
read -r -d '' PY_REPO <<'PY' || true
import json, sys
print(json.load(sys.stdin)["nameWithOwner"])
PY

# <release.json> <version> <release.toml> <tag> <outdir>: check MASON's release; write title, notes and assets.
read -r -d '' PY_RELEASE <<'PY' || true
import json, re, sys
release_path, version, toml_path, tag, out = sys.argv[1:]
release = json.load(open(release_path))
def die(message):
    sys.exit("ERROR: " + message)
if release["isDraft"]:
    die(f"{tag} is still a draft: publish it first")
if release["isPrerelease"]:
    die(f"{tag} is a prerelease: it must be a published release")
section = re.search(r"^\[train\.assets\]\s*$(.*?)(?=^\[|\Z)", open(toml_path).read(), re.M | re.S)
patterns = re.search(r"patterns\s*=\s*\[(.*?)^\]", section.group(1), re.M | re.S) if section else None
wanted = [p.replace("{version}", version) for p in re.findall(r'"([^"]+)"', patterns.group(1))] if patterns else []
if not wanted:
    die(f"no [train.assets] patterns found in {toml_path}")
assets = {a["name"]: a["size"] for a in release["assets"]}
missing = [name for name in wanted if name not in assets]
if missing:
    die(f"{tag} is missing: " + ", ".join(missing))
open(out + "/title", "w").write(release["name"] or "")
open(out + "/notes", "w").write(release["body"] or "")
open(out + "/assets", "w").write("".join(f"{name}\t{size}\n" for name, size in sorted(assets.items())))
PY

# <refs.json> <releases.json> <tag> <plain>: refuse an existing plain tag or release; print the MASON tag's object.
read -r -d '' PY_REFS <<'PY' || true
import json, sys
refs_path, releases_path, tag, plain = sys.argv[1:]
refs = {r["ref"]: r["object"] for r in json.load(open(refs_path))}
if "refs/tags/" + plain in refs:
    sys.exit(f"ERROR: the tag {plain} already exists")
if any(r["tagName"] == plain for r in json.load(open(releases_path))):
    sys.exit(f"ERROR: a release {plain} already exists (it may be a draft)")
target = refs.get("refs/tags/" + tag)
if target is None:
    sys.exit(f"ERROR: the tag {tag} does not exist")
print(target["type"], target["sha"])
PY

read -r -d '' PY_TAG_OBJECT <<'PY' || true
import json, sys
print(json.load(sys.stdin)["object"]["sha"])
PY

# <workflow.yml>: exit 1 if a tag push would start it. `push` starts on tags when it filters them, or when it
# filters no branches. Anything this cannot read as a block is treated as starting.
read -r -d '' PY_WORKFLOW <<'PY' || true
import re, sys
lines = [l.rstrip() for l in open(sys.argv[1], encoding="utf-8")]
lines = [l for l in lines if l.strip() and not l.lstrip().startswith("#")]
def indent(line):
    return len(line) - len(line.lstrip(" "))
def block(start):
    body = []
    for line in lines[start + 1:]:
        if indent(line) <= indent(lines[start]):
            break
        body.append(line)
    return body
on = next((i for i, l in enumerate(lines) if re.match(r"""["']?on["']?:""", l)), None)
if on is None or lines[on].split(":", 1)[1].split("#")[0].strip():
    sys.exit(1)
body = block(on)
if not body:
    sys.exit(1)
level = indent(body[0])
for n, line in enumerate(body):
    if indent(line) != level:
        continue
    key, _, value = line.strip().partition(":")
    if key.startswith("-"):
        sys.exit(1)
    if key != "push":
        continue
    if value.split("#")[0].strip():
        sys.exit(1)
    children = []
    for child in body[n + 1:]:
        if indent(child) <= level:
            break
        children.append(child)
    keys = {c.strip().split(":")[0] for c in children if indent(c) == indent(children[0])}
    if keys & {"tags", "tags-ignore"} or not keys & {"branches", "branches-ignore"}:
        sys.exit(1)
PY

# <assets> <release.json>: the draft holds exactly the same names and sizes.
read -r -d '' PY_COMPARE <<'PY' || true
import json, sys
want = dict((name, int(size)) for name, size in (l.rstrip("\n").split("\t") for l in open(sys.argv[1])))
release = json.load(open(sys.argv[2]))
have = {a["name"]: a["size"] for a in release["assets"]}
if not release["isDraft"]:
    sys.exit("ERROR: the new release is not a draft")
if have != want:
    for name in sorted(set(want) | set(have)):
        if want.get(name) != have.get(name):
            print(f"ERROR: {name}: expected size {want.get(name)}, the draft has {have.get(name)}", file=sys.stderr)
    sys.exit(1)
PY

repo="${GITHUB_REPOSITORY:-}"
if [ -z "$repo" ]; then
    repo="$(gh repo view --json nameWithOwner | python3 -c "$PY_REPO")"
fi

gh release view "$tag" --repo "$repo" --json isDraft,isPrerelease,name,body,assets > "$tmp/release.json" \
    || die "cannot read the release $tag in $repo"
python3 -c "$PY_RELEASE" "$tmp/release.json" "$version" .mason/release.toml "$tag" "$tmp"

# matching-refs matches by prefix, so this one answer holds both the plain tag and MASON's.
gh api "repos/$repo/git/matching-refs/tags/$plain" > "$tmp/refs.json" || die "cannot list the tags of $repo"
gh release list --repo "$repo" --limit 1000 --json tagName > "$tmp/releases.json" || die "cannot list the releases of $repo"
target="$(python3 -c "$PY_REFS" "$tmp/refs.json" "$tmp/releases.json" "$tag" "$plain")"
type="${target% *}"
sha="${target#* }"
if [ "$type" = tag ]; then
    sha="$(gh api "repos/$repo/git/tags/$sha" | python3 -c "$PY_TAG_OBJECT")"
fi

# GitHub runs the workflow files of the tagged commit, so these are the ones the new tag would start.
for workflow in cli.yml kotlin-client.yml; do
    gh api -H "Accept: application/vnd.github.raw+json" "repos/$repo/contents/.github/workflows/$workflow?ref=$sha" \
        > "$tmp/$workflow" || die "cannot read $workflow at $sha"
    python3 -c "$PY_WORKFLOW" "$tmp/$workflow" \
        || die "$workflow at $tag's commit ($sha) still starts on release tags: the plain tag would build and upload everything again. Release from a commit that has no tag trigger."
done

count="$(wc -l < "$tmp/assets" | tr -d ' ')"
echo "Checks passed for $tag ($repo, commit $sha)."
if [ "$publish" != true ]; then
    echo "With --publish this would create $plain at that commit, titled \"$(cat "$tmp/title")\", with the same notes"
    echo "and these $count files, and publish it without making it Latest:"
    cut -f1 "$tmp/assets" | sed 's/^/    /'
    echo "Nothing was changed."
    exit 0
fi

mkdir "$tmp/files"
files=()
patterns=()
while IFS=$'\t' read -r name _; do
    files+=("$tmp/files/$name")
    patterns+=(--pattern "$name")
done < "$tmp/assets"

echo "Downloading $count files from $tag..."
gh release download "$tag" --repo "$repo" --dir "$tmp/files" "${patterns[@]}"

echo "Creating the draft $plain..."
draft_started=true
gh release create "$plain" --repo "$repo" --draft --target "$sha" \
    --title "$(cat "$tmp/title")" --notes-file "$tmp/notes"

echo "Uploading..."
gh release upload "$plain" --repo "$repo" "${files[@]}"

gh release view "$plain" --repo "$repo" --json isDraft,assets > "$tmp/draft.json"
python3 -c "$PY_COMPARE" "$tmp/assets" "$tmp/draft.json"

echo "Publishing $plain..."
gh release edit "$plain" --repo "$repo" --draft=false --latest=false
published=true
echo "Published $plain. $tag is unchanged and stays Latest."
