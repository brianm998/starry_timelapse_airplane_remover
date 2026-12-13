#!/bin/bash

# Releases are tagged by MASON (release/{version}-{build}), not by hand.
# This script used to tag HEAD release/{version} and push it; it no longer tags.
# For local multi-platform builds without a tag see ./release.sh.

echo "ERROR: releases are started with 'mason release start star' (or the Release now button)." >&2
echo "       MASON tags the build release/{version}-{build}; this script no longer pushes tags." >&2
exit 1
