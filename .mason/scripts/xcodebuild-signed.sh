#!/bin/bash
# xcodebuild with the signing the GUI suites use. Default: the team's Apple Development
# identity, so macOS privacy approvals (removable volumes) survive rebuilds. Set
# STAR_TEST_SIGN_IDENTITY=- to sign ad hoc; a machine with no such identity does so by itself.
# Manual signing with no -allowProvisioningUpdates: headless, no Xcode account dialog.
# With -derivedDataPath, SYMROOT/OBJROOT are pinned under it: an Xcode custom build location
# (IDECustomDerivedDataLocation) would otherwise send products to gui/DerivedData.
# Also removes unsigned/invalid PlugIns/*.xctest bundles a failed test build left in the products.
# Also links the gitignored build artifacts (link-artifacts.sh, idempotent) so the build works in
# any worktree, including ledger worktrees that never ran the setup step. Failure is non-fatal.
bash "$(dirname "$0")/link-artifacts.sh" >&2 || echo "xcodebuild-signed: link-artifacts failed; building anyway" >&2
# A gui project build on a checkout without the gitignored artifacts (a node's slot, a GitHub runner):
# - builds the Debug StarDecisionTrees library from the in-repo package unless one is linked in
#   (ensure-decision-trees-debug.sh; without it `import StarDecisionTrees` fails), and
# - leaves out the sample video and the bundled ffmpeg/ffprobe when their files are missing
#   (EXCLUDED_SOURCE_FILE_NAMES). Release builds name them in the project and still need them.
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
optional=()
prevarg=""
isgui=0
for a in "$@"; do
  [ "$prevarg" = "-project" ] && [ "$a" = "gui/star.xcodeproj" ] && isgui=1
  prevarg="$a"
done
if [ "$isgui" = 1 ]; then
  if [ -f "$here/ensure-decision-trees-debug.sh" ]; then
    bash "$here/ensure-decision-trees-debug.sh" >&2 || { echo "xcodebuild-signed: ensure-decision-trees-debug failed" >&2; exit 1; }
  fi
  skip=""
  [ -e "$root/gui/videos/11_30_2024-fx3-aurora-topaz-star.mp4" ] || skip="$skip 11_30_2024-fx3-aurora-topaz-star.mp4"
  [ -e "$root/external_binaries/bin/ffmpeg" ] || skip="$skip ffmpeg"
  [ -e "$root/external_binaries/bin/ffprobe" ] || skip="$skip ffprobe"
  if [ -n "$skip" ]; then
    echo "xcodebuild-signed: not bundling:$skip (files missing)" >&2
    optional=("EXCLUDED_SOURCE_FILE_NAMES=${skip# }")
  fi
fi
ident="${STAR_TEST_SIGN_IDENTITY-Apple Development}"
[ -n "$ident" ] || ident="Apple Development"
# A machine with no usable Apple Development identity (a GitHub runner, a fresh node user, or a keychain
# that is locked, as in a bare ssh session) signs ad hoc instead of failing the build. Usable means the
# identity is listed and signs a throwaway script. Where one is usable it is used, as before.
usable_identity() {
  # By hash: a name that matches two certificates is ambiguous to codesign.
  local hash probe rc=1
  probe=$(mktemp "${TMPDIR:-/tmp}/xcodebuild-signed-probe.XXXXXX") || return 1
  printf '#!/bin/sh\n' > "$probe"
  for hash in $(/usr/bin/security find-identity -v -p codesigning 2>/dev/null | grep -F "$1" | awk '{print $2}'); do
    if /usr/bin/codesign --force --sign "$hash" "$probe" >/dev/null 2>&1; then rc=0; break; fi
  done
  rm -f "$probe"
  return $rc
}
if [ "$ident" != "-" ] && ! usable_identity "$ident"; then
  echo "xcodebuild-signed: no usable '$ident' identity (none installed, or its keychain is locked); signing ad hoc (-)" >&2
  ident="-"
fi
if [ "$ident" = "-" ]; then team=""; else team="G3L75S65V9"; fi
dd=""; prev=""
for a in "$@"; do
  [ "$prev" = "-derivedDataPath" ] && dd="$a"
  prev="$a"
done
extra=()
if [ -n "$dd" ]; then
  case "$dd" in /*) ;; *) dd="$PWD/$dd" ;; esac
  # check-gui-signing.sh reads this: an ad hoc build has no team to check.
  mkdir -p "$dd"
  if [ "$ident" = "-" ]; then : > "$dd/ad-hoc-signed"; else rm -f "$dd/ad-hoc-signed"; fi
  extra=("SYMROOT=$dd/Build/Products" "OBJROOT=$dd/Build/Intermediates.noindex")
fi
# A test build that fails to compile leaves an empty, unsigned PlugIns/starTests.xctest in Star.app;
# the next plain build then dies at "CodeSign Star.app" (t1397). Remove any bundle codesign rejects;
# Xcode recreates it when a test build needs it. Valid bundles are kept.
if [ -n "$dd" ]; then
  for b in "$dd"/Build/Products/*/*.app/Contents/PlugIns/*.xctest; do
    [ -e "$b" ] || continue
    if ! /usr/bin/codesign --verify "$b" >/dev/null 2>&1; then
      echo "xcodebuild-signed: removing unsigned/invalid $b (left by a failed test build)" >&2
      rm -rf "$b"
    fi
  done
fi
istest=0
for a in "$@"; do [ "$a" = "test" ] && istest=1; done
if [ "$istest" = 1 ]; then
  if /usr/bin/pgrep -f /Applications/Star.app/Contents/MacOS/Star >/dev/null 2>&1; then
    echo "xcodebuild-signed: note: /Applications/Star.app is running; the Debug test host is com.star.debug so it should not conflict (t485)" >&2
    for p in $(/usr/bin/pgrep -f /Applications/Star.app/Contents/MacOS/Star); do
      st=$(/bin/ps -o stat= -p "$p" 2>/dev/null | tr -d ' ')
      case "$st" in T*) echo "xcodebuild-signed: warning: Star.app pid $p is SIGSTOPped (state $st); it can wedge the test run" >&2 ;; esac
    done
  fi
  # Other test xcodebuilds (not ours) may hold the instruments server. Report only; never kill.
  for p in $(/usr/bin/pgrep -x xcodebuild 2>/dev/null); do
    [ "$p" = "$$" ] && continue
    /bin/ps -o args= -p "$p" 2>/dev/null | grep -qw test || continue
    echo "xcodebuild-signed: warning: another xcodebuild test is running: pid $p, elapsed $(/bin/ps -o etime= -p "$p" | tr -d ' '), cpu $(/bin/ps -o cputime= -p "$p" | tr -d ' ')" >&2
  done
fi
# The shim in .mason/shims passes straight through when this is set (no loop back into it).
export STAR_XCODEBUILD_SHIM_PASSED=1
cmd=(xcodebuild "$@" ${extra[@]+"${extra[@]}"} ${optional[@]+"${optional[@]}"} CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=$ident" "DEVELOPMENT_TEAM=$team")
hang_after="${STAR_XCODEBUILD_HANG_AFTER_S-600}"
hang_cpu="${STAR_XCODEBUILD_HANG_CPU_S-10}"
poll="${STAR_XCODEBUILD_POLL_S-15}"
if [ "$istest" != 1 ] || [ "$hang_after" = 0 ]; then
  exec "${cmd[@]}"
fi

# Supervised test run. A wedged run waits in DVTLocalComputer primaryInstrumentsServer (testmanagerd)
# at ~0 CPU until the suite times out. Detect it early: past hang_after seconds with less than
# hang_cpu seconds of CPU across the whole xcodebuild tree. Kills only our own tree.
tree() { # pid and all descendants
  local c
  echo "$1"
  for c in $(/usr/bin/pgrep -P "$1" 2>/dev/null); do tree "$c"; done
}
cpu_total() { # seconds, whole tree
  local p
  for p in $(tree "$1"); do /bin/ps -o cputime= -p "$p" 2>/dev/null; done | awk '
    { n = split($1, a, ":"); s = 0; for (i = 1; i <= n; i++) s = s * 60 + a[i]; t += s }
    END { printf "%d\n", t }'
}
alive() { # running and not a zombie: an exited process reads as 0 CPU, which is not a hang
  local st
  kill -0 "$1" 2>/dev/null || return 1
  st=$(/bin/ps -o stat= -p "$1" 2>/dev/null | tr -d ' ')
  [ -n "$st" ] && [ "${st#Z}" = "$st" ]
}
"${cmd[@]}" &
pid=$!
trap 'kill -TERM "$pid" 2>/dev/null' TERM INT
SECONDS=0
hung=0
while alive "$pid"; do
  /bin/sleep "$poll" &
  wait $! 2>/dev/null
  alive "$pid" || break
  if [ "$SECONDS" -ge "$hang_after" ] && [ "$(cpu_total "$pid")" -lt "$hang_cpu" ] && alive "$pid"; then
    hung=1
    break
  fi
done
if [ "$hung" = 1 ]; then
  confirmed=no
  /usr/bin/sample "$pid" 1 2>/dev/null | grep -q primaryInstrumentsServer && confirmed=yes
  echo "xcodebuild-signed: HUNG: instruments server" >&2
  echo "xcodebuild-signed: xcodebuild used under ${hang_cpu}s CPU in ${SECONDS}s (sample shows primaryInstrumentsServer: $confirmed)." >&2
  echo "xcodebuild-signed: it is waiting on testmanagerd/instruments. Likely causes: a wedged /usr/libexec/testmanagerd," >&2
  echo "xcodebuild-signed: a stray xcodebuild from another session, or a SIGSTOPped /Applications/Star.app." >&2
  echo "xcodebuild-signed: owner recovery: stop the stray xcodebuild, kill -CONT or quit Star.app, restart testmanagerd." >&2
  victims=$(tree "$pid" | sort -rn)
  for p in $victims; do kill -TERM "$p" 2>/dev/null; done
  /bin/sleep 2
  for p in $victims; do kill -KILL "$p" 2>/dev/null; done
  wait "$pid" 2>/dev/null
  exit 75
fi
wait "$pid"
exit $?
