#!/bin/bash
# Exit check for s1441 (task #1449): the other workflows install apt packages with retries.
# Since task #1450 (decision 1432) those steps call scripts/ci/apt-install-retry.sh, so that is the script checked.
# No build, no star run, no network: sudo and apt-get are stubs.
set -euo pipefail
cd "$(dirname "$0")/../.."

script=scripts/ci/apt-install-retry.sh
dir=.github/workflows
fail() { echo "FAIL: $*" >&2; exit 1; }

[ -x "$script" ] || fail "$script is not executable"
! grep -rnE 'apt-get[^#]*(update|install)' "$dir" || fail "apt-get is still run directly in a workflow"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"
cat > "$tmp/bin/sudo" <<'STUB'
#!/bin/bash
exec "$@"
STUB
cat > "$tmp/bin/apt-get" <<'STUB'
#!/bin/bash
echo "$*" >> "$APT_LOG"
STUB
chmod +x "$tmp/bin/sudo" "$tmp/bin/apt-get"

base="cmake make git pkg-config perl"
libs="libeigen3-dev zlib1g-dev libpng-dev libtiff-dev libjpeg-dev"
curl=libcurl4-openssl-dev

# check <workflow> <job> <step name> <expected packages>
check() {
  local file="$dir/$1.yml"
  [ "$(grep -cE "^ +$script " "$file")" -eq 1 ] || fail "$file does not call the script once"
  /usr/bin/ruby -ryaml -e '
    file, job, name = ARGV
    steps = YAML.load_file(file).fetch("jobs").fetch(job).fetch("steps")
    i = steps.index { |s| s["name"] == name } or abort "no step #{name}"
    abort "step sets working-directory" if steps[i]["working-directory"]
    checkout = steps[0...i].find { |s| s["uses"].to_s.start_with?("actions/checkout@") }
    abort "no full checkout before the step" unless checkout && !(checkout["with"] || {})["sparse-checkout"]
    print steps[i].fetch("run")
  ' "$file" "$2" "$3" > "$tmp/run.sh" || fail "$file: cannot read the step"
  : > "$tmp/log"
  PATH="$tmp/bin:$PATH" APT_LOG="$tmp/log" bash -e "$tmp/run.sh" || fail "$file: the step failed"
  local opts="-o Acquire::Retries=3 -o Acquire::http::Timeout=30 -o Acquire::https::Timeout=30"
  local want="$opts install -y --no-install-recommends $4"
  [ "$(grep ' install ' "$tmp/log")" = "$want" ] ||
    fail "$file installs: $(grep ' install ' "$tmp/log"), expected: $want"
}

check pr-gate linux "Install apt prerequisites" "$base $libs $curl"
check cli linux "Install apt prerequisites" "$base dpkg-dev zip $libs $curl"
check opencv linux "Install apt prerequisites" "$base $libs"
check wgpu linux "Install apt prerequisites" "$base $libs $curl mesa-vulkan-drivers libvulkan1 vulkan-tools"
check ffmpeg-gpu linux "Install build tools" \
  "build-essential nasm pkg-config cmake meson ninja-build git curl xz-utils ca-certificates"
check ffmpeg linux "Install build dependencies" \
  "nasm pkg-config libx264-dev libx265-dev libvpx-dev libmp3lame-dev libopus-dev libnuma-dev"
check removal-measure measure-linux "Install apt prerequisites" "$base dpkg-dev zip $libs $curl"

for f in wgpu ffmpeg-gpu; do
  /usr/bin/ruby -ryaml -e '
    # YAML 1.1 reads the key "on" as true
    doc = YAML.load_file(ARGV[0])
    on = doc["on"] || doc[true]
    %w[push pull_request].each do |e|
      abort "#{e}.paths lacks #{ARGV[1]}" unless on.fetch(e).fetch("paths").include?(ARGV[1])
    end
  ' "$dir/$f.yml" "$script" || fail "$f.yml: both paths lists must name the script"
  [ "$(grep -c "^ *- '$script'" "$dir/$f.yml")" -eq 2 ] || fail "$f.yml: not two path entries"
done

echo "s1441 OK"
