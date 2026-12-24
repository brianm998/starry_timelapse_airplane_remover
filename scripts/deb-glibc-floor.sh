#!/bin/bash
# The libc6 floor of a .deb, derived from the binaries it ships.
#
# Usage: deb-glibc-floor.sh <file-or-dir>...
#            prints the highest GLIBC_x.y[.z] version that any ELF file there imports
#        deb-glibc-floor.sh --set-control <DEBIAN/control> <version>
#            makes the control file depend on libc6 (>= <version>), leaving the other dependencies alone
#
# OBJDUMP overrides the objdump used. Runs under macOS bash 3.2 as well as Linux.
set -euo pipefail

die() { echo "deb-glibc-floor: $*" >&2; exit 1; }

set_control() { # <control> <version>
    local control="$1" tmp
    [ -f "$control" ] || die "$control not found"
    tmp="$(mktemp)"
    awk -v dep="libc6 (>= $2)" '
        function flush(   n, i, part, entry, out, found) {
            if (!pending) return
            sub(/^Depends:/, "", depends)
            n = split(depends, part, ",")
            out = ""; found = 0
            for (i = 1; i <= n; i++) {
                entry = part[i]
                gsub(/^[ \t]+|[ \t]+$/, "", entry)
                if (entry == "") continue
                if (entry ~ /^libc6(:[a-z0-9-]+)?([ \t]*\(.*\))?$/) {
                    if (found) continue
                    found = 1; entry = dep
                }
                out = out (out == "" ? "" : ", ") entry
            }
            if (!found) out = out (out == "" ? "" : ", ") dep
            print "Depends: " out
            pending = 0; written = 1
        }
        pending && /^[ \t]/ { depends = depends $0; next }
        { flush() }
        /^Depends:/ { depends = $0; pending = 1; next }
        /^[ \t]*$/ { next }   # a blank line would end the paragraph before an appended Depends
        { print }
        END { flush(); if (!written) print "Depends: " dep }
    ' "$control" > "$tmp"
    cat "$tmp" > "$control"   # keeps the mode dpkg-deb checks
    rm -f "$tmp"
}

if [ "${1:-}" = "--set-control" ]; then
    [ $# -eq 3 ] || die "usage: --set-control <DEBIAN/control> <version>"
    [[ "$3" =~ ^[0-9]+(\.[0-9]+)+$ ]] || die "not a version: '$3'"
    set_control "$2" "$3"
    exit 0
fi

[ $# -gt 0 ] || die "usage: <file-or-dir>..."
for path in "$@"; do [ -e "$path" ] || die "$path not found"; done
OBJDUMP="${OBJDUMP:-objdump}"
command -v "$OBJDUMP" >/dev/null || die "$OBJDUMP not found (apt install binutils)"

versions="$(mktemp)"
trap 'rm -f "$versions"' EXIT
magic="$(printf '\177ELF')"

while IFS= read -r -d '' file; do
    [ "$(LC_ALL=C head -c 4 "$file" | tr -d '\0')" = "$magic" ] || continue
    # objdump fails on an ELF with no dynamic symbols (static, object file): nothing to import.
    symbols="$("$OBJDUMP" -T "$file" 2>/dev/null)" || continue
    # Only imports: a library's own GLIBC_ definitions are not requirements. GLIBC_PRIVATE,
    # GLIBC_ABI_* and GLIBCXX_ do not match.
    { grep -F '*UND*' <<< "$symbols" || true; } |
        { grep -oE 'GLIBC_[0-9]+(\.[0-9]+)+' || true; } >> "$versions"
done < <(find "$@" -type f -print0)

floor="$(sed 's/^GLIBC_//' "$versions" | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1)"
[ -n "$floor" ] || die "no GLIBC_ version found in: $*"
echo "$floor"
