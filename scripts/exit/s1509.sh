#!/usr/bin/env bash
# s1509 exit check for task #1417: PRIVACY.md describes horizon submissions and quotes the app's licence.
# Greps only: no build, no star run, no UI.
set -euo pipefail
cd "$(dirname "$0")/../.."

licence='may be used to test and improve star; not published'
for file in PRIVACY.md \
  StarCore/Sources/StarCore/Resources/Localizations/en.json \
  gui/star/HorizonSubmissionPrompt.swift \
  star-desktop/src/main/kotlin/com/star/desktop/domain/HorizonSubmissionPrompt.kt; do
  grep -qF "$licence" "$file" || { echo "FAIL: $file lacks the licence"; exit 1; }
done
for text in '## Horizon Submissions (opt-in)' '### Deleting a submission' 'send that id to the contact below' \
  'Email: brian@preffect.com'; do
  grep -qF "$text" PRIVACY.md || { echo "FAIL: PRIVACY.md lacks: $text"; exit 1; }
done
echo "s1509 OK"
