#!/bin/bash

# Releases are tagged by MASON (release/{version}-{build}), not by hand.
# This script used to tag HEAD release/{version} and push it; it no longer tags.
# For local multi-platform builds without a tag see ./release.sh.
#
# Every release job first waits for `release-guard` (.github/scripts/release_guard.py), which refuses the tag unless
# the version equals version.pl, the commit is on origin/develop or origin/main, pr-gate succeeded for it and a
# `Gherkin: full` run succeeded on it. Without the last, dispatch one on the tag
# (gh workflow run gherkin.yml --ref <tag>) or commit release-waivers/<version>.md:
#   run: <run id>                                  (or `run: none -- <reason>`)
#   waive: <job name substring> -- <reason>        one per failed job of that run it accepts

echo "ERROR: releases are started with 'mason release start star' (or the Release now button)." >&2
echo "       MASON tags the build release/{version}-{build}; this script no longer pushes tags." >&2
exit 1
