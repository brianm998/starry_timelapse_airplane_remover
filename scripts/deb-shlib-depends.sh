#!/bin/bash
# The shared-library Depends of a .deb, derived by dpkg-shlibdeps from the binaries it ships.
#
# Usage: deb-shlib-depends.sh <elf>...
#            prints the Depends list of those files; files that link no shared library are skipped,
#            and nothing is printed if that is all of them
#        deb-shlib-depends.sh --merge-control <DEBIAN/control> <list>
#            adds the list to the control file's Depends. A versioned entry replaces an unversioned
#            one of the same package; an entry already versioned is kept.
#
# A library that no Debian package owns makes dpkg-shlibdeps fail, and so this: such a .deb would not run.
#
# OBJDUMP and DPKG_SHLIBDEPS override the tools used. Runs under macOS bash 3.2 as well as Linux.
set -euo pipefail

die() { echo "deb-shlib-depends: $*" >&2; exit 1; }

merge_control() { # <control> <list>
    local control="$1" tmp
    [ -f "$control" ] || die "$control not found"
    [ -n "$2" ] || return 0
    tmp="$(mktemp)"
    awk -v add="$2" '
        function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
        # The package an entry is about, without architecture or version; "a | b" is compared whole.
        function name(e) {
            if (index(e, "|")) { gsub(/[ \t]+/, "", e); return e }
            sub(/[ \t]*\(.*$/, "", e); sub(/:[a-z0-9-]+$/, "", e)
            return e
        }
        function join(entry) { out = out (out == "" ? "" : ", ") entry }
        function merged(current,   n, m, i, j, old, new, key, taken, seen) {
            out = ""
            n = split(current, old, ",")
            m = split(add, new, ",")
            for (i = 1; i <= n; i++) {
                old[i] = trim(old[i])
                if (old[i] == "") continue
                key = name(old[i])
                for (j = 1; j <= m; j++) {
                    new[j] = trim(new[j])
                    if (new[j] == "" || name(new[j]) != key) continue
                    taken[j] = 1
                    if (!index(old[i], "(") && index(new[j], "(")) old[i] = new[j]
                }
                if (!(old[i] in seen)) { join(old[i]); seen[old[i]] = 1 }
            }
            for (j = 1; j <= m; j++) {
                new[j] = trim(new[j])
                if (new[j] == "" || (j in taken) || (new[j] in seen)) continue
                join(new[j]); seen[new[j]] = 1
            }
            return out
        }
        function flush() {
            if (!pending) return
            sub(/^Depends:/, "", depends)
            print "Depends: " merged(depends)
            pending = 0; written = 1
        }
        pending && /^[ \t]/ { depends = depends $0; next }
        { flush() }
        /^Depends:/ { depends = $0; pending = 1; next }
        /^[ \t]*$/ { next }   # a blank line would end the paragraph before an appended Depends
        { print }
        END { flush(); if (!written) print "Depends: " merged("") }
    ' "$control" > "$tmp"
    cat "$tmp" > "$control"   # keeps the mode dpkg-deb checks
    rm -f "$tmp"
}

if [ "${1:-}" = "--merge-control" ]; then
    [ $# -eq 3 ] || die "usage: --merge-control <DEBIAN/control> <list>"
    merge_control "$2" "$3"
    exit 0
fi

[ $# -gt 0 ] || die "usage: <elf>..."
OBJDUMP="${OBJDUMP:-objdump}"
DPKG_SHLIBDEPS="${DPKG_SHLIBDEPS:-dpkg-shlibdeps}"
command -v "$OBJDUMP" >/dev/null || die "$OBJDUMP not found (apt install binutils)"

dynamic=()
for file in "$@"; do
    [ -f "$file" ] || die "$file not found"
    file="$(cd "$(dirname "$file")" && pwd)/$(basename "$file")"   # dpkg-shlibdeps runs elsewhere
    # objdump fails on a non-ELF file, and a static one has no NEEDED entry: nothing to depend on.
    headers="$("$OBJDUMP" -p "$file" 2>/dev/null)" || continue
    grep -qE '^[[:space:]]*NEEDED[[:space:]]' <<< "$headers" || continue
    dynamic+=("$file")
done
[ "${#dynamic[@]}" -gt 0 ] || exit 0

command -v "$DPKG_SHLIBDEPS" >/dev/null || die "$DPKG_SHLIBDEPS not found (apt install dpkg-dev)"
# dpkg-shlibdeps insists on a source tree: an empty debian/control is enough.
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/debian"
: > "$work/debian/control"
vars="$(cd "$work" && "$DPKG_SHLIBDEPS" -O "${dynamic[@]}")" || die "$DPKG_SHLIBDEPS failed on: ${dynamic[*]}"
list="$(sed -n 's/^shlibs:Depends=//p' <<< "$vars")"
[ -n "$list" ] || die "$DPKG_SHLIBDEPS reported no dependencies for: ${dynamic[*]}"
echo "$list"
