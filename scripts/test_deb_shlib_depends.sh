#!/bin/bash
# Tests deb-shlib-depends.sh with a fake objdump and dpkg-shlibdeps, so it runs on a machine without
# binutils or dpkg.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
DEPENDS="$HERE/deb-shlib-depends.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0
check() { # <name> <want> <got>
    if [ "$2" = "$3" ]; then echo "ok: $1"; else echo "FAIL: $1 (want '$2', got '$3')"; fail=1; fi
}

# The fake files say what they are: "dynamic", "static" or "text" (objdump fails on it).
cat > "$T/objdump" <<'FAKE'
#!/bin/bash
case "$(cat "$2")" in
    dynamic) printf 'Dynamic Section:\n  NEEDED               libc.so.6\n' ;;
    static)  echo "static" ;;
    *)       exit 1 ;;
esac
FAKE
# Records the files it was given, and refuses to run without debian/control, like the real one.
cat > "$T/shlibdeps" <<'FAKE'
#!/bin/bash
[ -f debian/control ] || exit 2
[ "$1" = -O ] || exit 2
shift
printf '%s\n' "$@" > "$FAKE_ARGS"
[ -z "${FAKE_FAIL:-}" ] || exit 1
echo "shlibs:Depends=libc6 (>= 2.38), libcurl4t64 (>= 7.16.2), libstdc++6 (>= 13)"
FAKE
chmod +x "$T/objdump" "$T/shlibdeps"
export OBJDUMP="$T/objdump" DPKG_SHLIBDEPS="$T/shlibdeps" FAKE_ARGS="$T/args"
run() { bash "$DEPENDS" "$@" 2>/dev/null || echo "rc=$?"; }
LIST="libc6 (>= 2.38), libcurl4t64 (>= 7.16.2), libstdc++6 (>= 13)"

mkdir "$T/a b"
echo dynamic > "$T/a b/stard"; echo static > "$T/ffmpeg"; echo text > "$T/script"
check "prefix stripped" "$LIST" "$(run "$T/a b/stard" "$T/ffmpeg" "$T/script")"
check "only the dynamic file is scanned" "$T/a b/stard" "$(cat "$T/args")"
check "relative path made absolute" "$LIST" "$(cd "$T/a b" && run stard)"
check "relative path made absolute: argument" "$(cd "$T/a b" && pwd)/stard" "$(cat "$T/args")"
rm "$T/args"
check "all static prints nothing" "" "$(run "$T/ffmpeg" "$T/script")"
check "all static does not run dpkg-shlibdeps" no "$([ -e "$T/args" ] && echo yes || echo no)"
check "tool failure fails" rc=1 "$(FAKE_FAIL=1 run "$T/a b/stard")"
check "missing file fails" rc=1 "$(run "$T/absent")"
check "missing dpkg-shlibdeps fails" rc=1 "$(DPKG_SHLIBDEPS="$T/absent" run "$T/a b/stard")"
check "missing objdump fails" rc=1 "$(OBJDUMP="$T/absent" run "$T/a b/stard")"

control() { # <name> <want Depends line> <list> <control lines>...
    local name="$1" want="$2" list="$3"; shift 3
    printf '%s\n' "$@" > "$T/control"
    bash "$DEPENDS" --merge-control "$T/control" "$list"
    check "$name" "$want" "$(grep '^Depends:' "$T/control")"
}
control "libc6 floor kept, unversioned replaced, new appended" \
    "Depends: libc6 (>= 2.39), libstdc++6 (>= 13), libcurl4t64 (>= 7.16.2)" \
    "libc6 (>= 2.38), libcurl4t64 (>= 7.16.2), libstdc++6 (>= 13)" \
    "Package: star" "Depends: libc6 (>= 2.39), libstdc++6" "Section: graphics"
check "other fields kept" "$(printf 'Package: star\nSection: graphics')" "$(grep -v '^Depends:' "$T/control")"
control "architecture qualifier ignored" "Depends: zlib1g:amd64 (>= 1), xdg-utils" \
    "zlib1g (>= 2)" "Depends: zlib1g:amd64 (>= 1), xdg-utils"
control "unversioned new entry adds nothing" "Depends: zlib1g" "zlib1g" "Depends: zlib1g"
control "similar names are different packages" "Depends: libc6-compat, libc6 (>= 2.38)" \
    "libc6 (>= 2.38)" "Depends: libc6-compat"
control "alternatives compared whole" "Depends: liba | libb, liba (>= 1)" \
    "liba|libb, liba (>= 1)" "Depends: liba | libb"
control "two bounds of one new package" "Depends: libx (>= 1), libx (<< 2)" \
    "libx (>= 1), libx (<< 2)" "Depends: "
control "folded Depends" "Depends: zlib1g, libc6 (>= 2.38), libpng16-16t64" \
    "libc6 (>= 2.38), libpng16-16t64" "Package: star" "Depends: zlib1g," " libc6" "Section: graphics"
control "no Depends line" "Depends: libc6 (>= 2.38)" "libc6 (>= 2.38)" \
    "Package: star" "Description: x" " more" ""
check "no Depends line: stays one paragraph" 0 "$(grep -c '^$' "$T/control" || true)"
control "empty list leaves it alone" "Depends: libc6" "" "Depends: libc6"
exit $fail
