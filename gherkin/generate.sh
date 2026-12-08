#!/usr/bin/env bash
# Regenerate every generated Gherkin source (Swift kernel, cli/gui test entry points, Kotlin). See README.md.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# The generator needs the Ruby `gherkin` CLI (cucumber-gherkin). A machine or CI runner without one
# (GitHub's macos-15 image has Ruby but not the gem) gets the pinned version installed once into a
# private cache dir, the same version the workflows install, and $GHERKIN_BIN pointed at it.
gherkin_version="42.0.1"
# A candidate counts only if its `--help` runs (system Ruby's gherkin 9.0.0 can be present and broken),
# the same test star-gherkin-gen applies.
works() { [ -x "$1" ] && "$1" --help >/dev/null 2>&1; }
have_gherkin() {
  [ -n "${GHERKIN_BIN:-}" ] && return 0
  local g
  for g in /usr/local/bin/gherkin /opt/homebrew/bin/gherkin /opt/homebrew/lib/ruby/gems/*/bin/gherkin \
           "$(command -v gherkin 2>/dev/null || true)"; do
    [ -n "$g" ] && works "$g" && return 0
  done
  return 1
}
if ! have_gherkin; then
  if ! command -v gem >/dev/null 2>&1; then
    echo "generate.sh: no Ruby \`gherkin\` and no \`gem\` to install cucumber-gherkin with" >&2
    exit 1
  fi
  gem_dir="${XDG_CACHE_HOME:-$HOME/.cache}/star-gherkin/$gherkin_version"
  if [ ! -x "$gem_dir/bin/gherkin" ]; then
    echo "generate.sh: installing cucumber-gherkin $gherkin_version into $gem_dir" >&2
    gem install cucumber-gherkin -v "$gherkin_version" --no-document \
      --install-dir "$gem_dir" --bindir "$gem_dir/bin" >&2
  fi
  GEM_PATH="$gem_dir:$(gem env gempath)"
  export GEM_PATH
  export GHERKIN_BIN="$gem_dir/bin/gherkin"
fi

exec swift run --package-path "$here/StarGherkin" star-gherkin-gen --root "$(cd "$here/.." && pwd)" "$@"
