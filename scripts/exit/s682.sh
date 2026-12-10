#!/bin/bash
set -e
cd "$(dirname "$0")/../.."
grep -q "^Summary: " docs/stages/s682.md
# the old pipeline's pytest check was retired with pipeline/ (#2205)
echo "s682 OK"
