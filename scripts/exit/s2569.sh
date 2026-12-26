#!/bin/bash
# the workflow floor must equal the number of test methods in final class GPUOpsTests
set -e
f=StarCpp/Tests/StarCppBridgeMacTests/GPUOpsTests.swift
n=$(awk '/^final class GPUOpsTests/{c=1;next} /^(final )?class /{c=0} c&&/func test/{n++} END{print n+0}' "$f")
grep -q "lt $n \]" .github/workflows/gpu-merge.yml || { echo "floor != $n" >&2; exit 1; }
echo ok
