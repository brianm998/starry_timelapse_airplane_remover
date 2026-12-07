#!/bin/bash
# Prints the codesigning identity the GUI suites use.
#   STAR_TEST_SIGN_IDENTITY, when set (even empty -> default), wins.
#   On a MASON node (MASON_NODE=1) with no Apple Development identity: "-" (ad hoc), because a node
#   has no signing certificate and the build would die at signing (task #2018).
#   Anywhere else: "Apple Development" (the team identity; the owner's Mac).
if [ -n "${STAR_TEST_SIGN_IDENTITY-}" ]; then echo "$STAR_TEST_SIGN_IDENTITY"; exit 0; fi
if [ "${MASON_NODE-}" = "1" ] && ! security find-identity -v -p codesigning 2>/dev/null | grep -q "Apple Development"; then
  echo "-"; exit 0
fi
echo "Apple Development"
