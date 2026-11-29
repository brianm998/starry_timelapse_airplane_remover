#!/usr/bin/env bash
# s1381 exit check for task #1369: the report lists every manifest pair and states a verdict.
set -euo pipefail
r=plans/horizon-band-fit-benchmark.md
test "$(grep -c '^VERDICT: \(ADOPT\|REJECT\)$' "$r")" = 1
grep -q 'band-fit' horizon_test_bench/Sources/HorizonTestBench.swift
for f in $(awk -F'\t' '!/^#/{n=split($2,a,"/"); print a[n]}' horizon_test_bench/band-fit-manifest.tsv); do grep -q "$f" "$r"; done
