#!/usr/bin/env bash
# s4314 exit check for task #3642: Windows builds with Swift 6.4.4. Static: the Windows jobs only run on GitHub.
set -euo pipefail
cd "$(dirname "$0")/../.."
fail() { echo "FAIL: $1"; exit 1; }

if grep -rnE '6\.1-(release|RELEASE)' .github; then fail "a workflow still names Swift 6.1"; fi
n=$(cat .github/workflows/*.yml | grep -c 'swift-build: 6\.4\.4-RELEASE')
[ "$n" -eq 5 ] || fail "expected 5 Windows 6.4.4 setup steps, found $n"
if grep -rn 'key: dt-windows-' .github/workflows | grep -v 'dt-windows-swift6\.4\.4-'; then
    fail "a Windows decision-tree cache key does not name the Swift version"
fi
if sed -n '/^#elseif os(Windows)/,/^#else/p' StarCpp/Package.swift | grep -nE '"(-I|-L)?\.\./opencv'; then
    fail "StarCpp's Windows branch has a relative OpenCV path"
fi
echo OK
