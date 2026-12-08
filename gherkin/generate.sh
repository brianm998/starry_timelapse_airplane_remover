#!/usr/bin/env bash
# Regenerate every generated Gherkin source (Swift kernel, cli/gui test entry points, Kotlin). See README.md.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# The generator needs the Ruby `gherkin` CLI. A bare runner (MASON's GitHub legs have no setup-ruby step)
# has a Ruby but no parser: install the pinned one into a cache directory and point $GHERKIN_BIN at it.
working_gherkin() {
    local c
    for c in ${GHERKIN_BIN:+"$GHERKIN_BIN"} /usr/local/bin/gherkin /opt/homebrew/bin/gherkin \
             /opt/homebrew/lib/ruby/gems/*/bin/gherkin $(command -v gherkin 2>/dev/null || true); do
        [ -x "$c" ] && "$c" --help >/dev/null 2>&1 && return 0
    done
    return 1
}
if ! working_gherkin; then
    cache="${XDG_CACHE_HOME:-$HOME/.cache}/star-gherkin-ruby"
    gem_bin=""
    for g in /opt/homebrew/opt/ruby*/bin/gem /usr/local/opt/ruby*/bin/gem $(command -v gem 2>/dev/null || true); do
        [ -x "$g" ] || continue
        # cucumber-gherkin 42 needs Ruby 3; macOS's system Ruby 2.6 cannot install it.
        "$(dirname "$g")/ruby" -e 'exit(Gem::Version.new(RUBY_VERSION) >= Gem::Version.new("3.0") ? 0 : 1)' 2>/dev/null || continue
        gem_bin="$g"; break
    done
    if [ -n "$gem_bin" ]; then
        if [ ! -x "$cache/bin/gherkin" ]; then
            echo "generate.sh: no working gherkin; installing cucumber-gherkin 42.0.1 into $cache with $gem_bin" >&2
            "$gem_bin" install cucumber-gherkin -v 42.0.1 --no-document --install-dir "$cache" --bindir "$cache/bin" >&2
        fi
        GEM_PATH="$cache:$("$gem_bin" env gempath)"
        export GEM_PATH
        export GHERKIN_BIN="$cache/bin/gherkin"
    fi
fi

exec swift run --package-path "$here/StarGherkin" star-gherkin-gen --root "$(cd "$here/.." && pwd)" "$@"
