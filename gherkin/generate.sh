#!/usr/bin/env bash
# Regenerate every generated Gherkin source (Swift kernel, cli/gui test entry points, Kotlin). See README.md.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# A fresh CI runner or node has no Ruby gherkin. Install the pinned one into the build dir, not the system.
if [ -z "${GHERKIN_BIN:-}" ] && ! command -v gherkin >/dev/null 2>&1 \
   && [ ! -x /opt/homebrew/bin/gherkin ] && [ ! -x /usr/local/bin/gherkin ]; then
  export GEM_HOME="$here/StarGherkin/.build/gherkin-gems"
  gem install cucumber-gherkin -v 42.0.1 --no-document --conservative >&2
  export GHERKIN_BIN="$GEM_HOME/bin/gherkin"
fi
exec swift run --package-path "$here/StarGherkin" star-gherkin-gen --root "$(cd "$here/.." && pwd)" "$@"
