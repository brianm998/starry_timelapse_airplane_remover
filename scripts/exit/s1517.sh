#!/usr/bin/env bash
# s1517 exit check for task #1513: the painter guard exists in both clients and the catalogue is complete.
set -euo pipefail
cd "$(dirname "$0")/../.."
grep -q processingBlockedByHorizonPainter gui/star/ImageSequenceViewModel.swift
grep -q processingBlockedByHorizonPainter star-desktop/src/main/kotlin/com/star/desktop/ui/sequence/SequenceViewModel.kt
python3 i18n/check.py | tail -1
