#!/usr/bin/env bash
# Regenerate every generated Gherkin source (Swift kernel, cli/gui test entry points, Kotlin). See README.md.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# The generator needs the Ruby `gherkin` CLI (cucumber-gherkin). A machine or CI runner without one
# (GitHub's macos-15 image has Ruby but not the gem) gets the pinned version installed once into a
# private cache dir, the same version the workflows install, and $GHERKIN_BIN pointed at it.
gherkin_version="42.0.1"
have_gherkin() {
  [ -n "${GHERKIN_BIN:-}" ] && return 0
  command -v gherkin >/dev/null 2>&1 && return 0
  [ -x /usr/local/bin/gherkin ] || [ -x /opt/homebrew/bin/gherkin ] && return 0
  for g in /opt/homebrew/lib/ruby/gems/*/bin/gherkin; do [ -x "$g" ] && return 0; done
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
