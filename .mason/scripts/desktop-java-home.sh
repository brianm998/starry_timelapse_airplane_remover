#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Print the home of a JDK 21 for star-desktop's gradle suites (sourceCompatibility 21: a newer JDK, such as the
# 25 in Android Studio on the second Mac, is not the one the build is written for).
# Order: Android Studio's JetBrains runtime (this Mac), the JAVA_HOME the job was given (a MASON node sets it),
# Homebrew's openjdk@21, then macOS's own lookup (a GitHub runner). Exits 1 when none is a JDK 21.
# docs/decisions/1129, "Desktop suites on a node".
for home in \
    "/Applications/Android Studio.app/Contents/jbr/Contents/Home" \
    "${JAVA_HOME:-}" \
    /opt/homebrew/opt/openjdk@21 \
    "$(/usr/libexec/java_home -v 21 2>/dev/null)"; do
  [ -n "$home" ] && [ -x "$home/bin/java" ] || continue
  if "$home/bin/java" -version 2>&1 | head -1 | grep -q '"21\.'; then
    echo "$home"
    exit 0
  fi
done
echo "DESKTOP-JDK21-MISSING no JDK 21 found" >&2
exit 1
