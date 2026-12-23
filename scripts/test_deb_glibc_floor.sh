#!/bin/bash
# Tests deb-glibc-floor.sh with a fake objdump, so it runs on a machine without binutils or dpkg.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
FLOOR="$HERE/deb-glibc-floor.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0
check() { # <name> <want> <got>
    if [ "$2" = "$3" ]; then echo "ok: $1"; else echo "FAIL: $1 (want '$2', got '$3')"; fail=1; fi
}

# The fake prints what follows the 4 magic bytes of the file; a line "static" makes it fail.
cat > "$T/objdump" <<'FAKE'
#!/bin/bash
body="$(tail -c +5 "$2")"
[ "$body" = static ] && exit 1
printf '%s\n' "$body"
FAKE
chmod +x "$T/objdump"
export OBJDUMP="$T/objdump"
elf() { local f="$1"; shift; { printf '\177ELF'; printf '%s\n' "$@"; } > "$f"; }
und() { echo "0000000000000000      DF *UND*	0000000000000000 ($1) sym"; }
run() { bash "$FLOOR" "$@" 2>/dev/null || echo "rc=$?"; }

mkdir -p "$T/pkg/a/b c"
elf "$T/pkg/a/one" "$(und GLIBC_2.2.5)" "$(und GLIBC_2.9)"
check "2.9 beats 2.2.5" 2.9 "$(run "$T/pkg/a/one")"
elf "$T/pkg/a/b c/two" "$(und GLIBC_2.38)" "$(und GLIBC_2.17)"
check "2.38 beats 2.9, directory recursed" 2.38 "$(run "$T/pkg")"
check "several file arguments" 2.38 "$(run "$T/pkg/a/one" "$T/pkg/a/b c/two")"

elf "$T/ignored" "$(und GLIBC_2.17)" "$(und GLIBC_PRIVATE)" "$(und GLIBCXX_3.4.32)" "$(und GLIBC_ABI_DT_RELR)" \
    "0000000000001000 g    DF .text	0000000000000010  GLIBC_2.99  defined_here"
check "PRIVATE, ABI, GLIBCXX and definitions ignored" 2.17 "$(run "$T/ignored")"

mkdir "$T/mixed"
und GLIBC_9.9 > "$T/mixed/notelf"
elf "$T/mixed/static" static
elf "$T/mixed/real" "$(und GLIBC_2.34)"
check "non-ELF and static files skipped" 2.34 "$(run "$T/mixed")"

elf "$T/none" "$(und GLIBCXX_3.4)"
check "no version fails" rc=1 "$(run "$T/none")"
check "no ELF at all fails" rc=1 "$(run "$T/mixed/notelf")"
check "missing path fails" rc=1 "$(run "$T/mixed" "$T/absent")"
check "missing objdump fails" rc=1 "$(OBJDUMP="$T/absent" run "$T/mixed")"

control() { # <name> <want Depends line> <control lines>...
    local name="$1" want="$2"; shift 2
    printf '%s\n' "$@" > "$T/control"
    bash "$FLOOR" --set-control "$T/control" 2.38
    check "$name" "$want" "$(grep '^Depends:' "$T/control")"
    check "$name: one libc6 floor" 1 "$(grep -o 'libc6 (>= 2.38)' "$T/control" | wc -l | tr -d ' ')"
}
control "unversioned libc6" "Depends: libasound2, libc6 (>= 2.38), zlib1g" \
    "Package: star" "Depends: libasound2, libc6, zlib1g" "Section: graphics"
control "old floor replaced" "Depends: libc6 (>= 2.38), libstdc++6" \
    "Package: star" "Depends: libc6 (>= 2.17), libstdc++6"
control "libc6 appended" "Depends: libstdc++6, libc6 (>= 2.38)" "Package: star" "Depends: libstdc++6"
control "no Depends line" "Depends: libc6 (>= 2.38)" "Package: star" "Description: x" " more" ""
check "no Depends line: stays one paragraph" 0 "$(grep -c '^$' "$T/control" || true)"
control "similar names left alone" "Depends: libc6-compat (>= 1), xlibc6, libc6 (>= 2.38)" \
    "Depends: libc6-compat (>= 1), xlibc6"
control "folded Depends" "Depends: zlib1g, libc6 (>= 2.38), libstdc++6" \
    "Package: star" "Depends: zlib1g," " libc6, libstdc++6" "Section: graphics"
check "other fields kept" "$(printf 'Package: star\nSection: graphics')" "$(grep -v '^Depends:' "$T/control")"
exit $fail
