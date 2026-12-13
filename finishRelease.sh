#!/bin/bash

# Releases are tagged by MASON (release/{version}-{build}), not by hand.
# This script used to move the packages to releases/ and push release/{version}; it no longer tags.

echo "ERROR: releases are started with 'mason release start star' (or the Release now button)." >&2
echo "       MASON tags the build release/{version}-{build}; this script no longer pushes tags." >&2
exit 1
