#!/bin/bash
# Exit check for s1445 (task #1453): the pr-gate Linux job gets star's ffmpeg and proves the video tests ran.
# No build, no star run, no network: the "Prove tests ran" step runs on fake logs.
set -euo pipefail
cd "$(dirname "$0")/../.."

workflow=.github/workflows/pr-gate.yml
fail() { echo "FAIL: $*" >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

/usr/bin/ruby -ryaml -e '
  jobs = YAML.load_file(ARGV[0]).fetch("jobs")
  ffmpeg = jobs.fetch("ffmpeg-linux")
  abort "ffmpeg-linux: uses" unless ffmpeg["uses"] == "./.github/workflows/ffmpeg-gpu.yml"
  abort "ffmpeg-linux: with" unless ffmpeg["with"] == { "platforms" => "linux" }
  abort "ffmpeg-linux: needs" unless Array(ffmpeg["needs"]) == ["changes"]
  abort "ffmpeg-linux: if" unless ffmpeg["if"] == "needs.changes.outputs.program == \x27true\x27"
  linux = jobs.fetch("linux")
  abort "linux: needs" unless Array(linux["needs"]).include?("ffmpeg-linux")
  steps = linux.fetch("steps")
  at = lambda { |name| steps.index { |s| s["name"] == name } or abort "linux: no step #{name}" }
  fetch = at.call("Fetch ffmpeg/ffprobe")
  use = at.call("Make ffmpeg/ffprobe executable and point STAR_FFMPEG_DIR at them")
  abort "download action" unless steps[fetch]["uses"].to_s.start_with?("actions/download-artifact@")
  abort "download inputs" unless steps[fetch]["with"] == { "name" => "ffmpeg-linux-x64", "path" => "external_binaries/bin" }
  video = at.call("StarCore video tests")
  command = steps[video].fetch("run")
  abort "video step command" unless command.include?("swift test --package-path StarCore --filter \x27VideoConvertTests|VideoFrameSourceTests\x27 > starcore-video-test.log 2>&1 ||")
  abort "video step hides a failure" if !command.include?("exit 1; }") || steps[video]["continue-on-error"]
  abort "video step is not before the prove step" unless video < at.call("Prove tests ran (not a vacuous green)")
  File.write(ARGV[1], command)
  tests = [at.call("StarCore tests"), at.call("Daemon tests"), video]
  abort "ffmpeg steps are not before the tests" unless fetch < use && use < tests.min
  run = steps[use].fetch("run")
  abort "the ffmpeg step hides a failure" if run.include?("||") || run.include?("|") || steps[use]["continue-on-error"]
  ["chmod +x external_binaries/bin/ffmpeg external_binaries/bin/ffprobe",
   "external_binaries/bin/ffmpeg -hide_banner -version",
   "external_binaries/bin/ffprobe -hide_banner -version",
   "echo \"STAR_FFMPEG_DIR=$GITHUB_WORKSPACE/external_binaries/bin\" >> \"$GITHUB_ENV\""].each do |line|
    abort "the ffmpeg step lacks: #{line}" unless run.lines.map(&:strip).include?(line)
  end
  print steps[at.call("Prove tests ran (not a vacuous green)")].fetch("run")
' "$workflow" "$tmp/video.sh" > "$tmp/prove.sh" || fail "$workflow does not have the expected jobs and steps"

daemon="CancellableFFmpegTests ExportSequenceTests ExportVideoAudioTests BackgroundExtractionSessionTests"
core="VideoConvertTests VideoFrameSourceTests"

# log <file> <format: linux|darwin> <class to show as skipped, or none> <classes...>
log() {
  local file=$1 format=$2 skipped=$3 c result
  shift 3
  : > "$file"
  for c in "$@"; do
    result=passed
    [ "$c" != "$skipped" ] || result=skipped
    if [ "$format" = linux ]; then
      echo "Test Case '$c.testOne' $result (0.1 seconds)" >> "$file"
    else
      echo "Test Case '-[StarTests.$c testOne]' $result (0.1 seconds)." >> "$file"
    fi
  done
  echo "	 Executed $# tests, with 0 failures (0 unexpected) in 0.4 seconds" >> "$file"
}

# prove <format> <skipped class or none>: the step's exit status, run the way GitHub's bash runs it
prove() {
  log "$tmp/daemon-test.log" "$1" "$2" $daemon
  log "$tmp/starcore-test.log" "$1" none OtherTests
  log "$tmp/starcore-video-test.log" "$1" "$2" $core
  (cd "$tmp" && bash -e -o pipefail prove.sh > prove.out 2>&1)
}

for format in linux darwin; do
  prove "$format" none || fail "all passed ($format) should exit 0: $(cat "$tmp/prove.out")"
  for c in $daemon $core; do
    ! prove "$format" "$c" || fail "$c only skipped ($format) should fail"
    grep -q "::error::no test of $c passed" "$tmp/prove.out" || fail "$c: no error naming it"
  done
  # one failed test beside a passed one of the same class
  for c in $daemon $core; do
    prove "$format" none || fail "all passed ($format) should exit 0"
    log "$tmp/daemon-test.log" "$format" none $daemon
    log "$tmp/starcore-video-test.log" "$format" none $core
    case " $daemon " in *" $c "*) file=daemon-test.log ;; *) file=starcore-video-test.log ;; esac
    grep "$c" "$tmp/$file" | sed 's/testOne/testTwo/; s/ passed / failed /' >> "$tmp/$file"
    ! (cd "$tmp" && bash -e -o pipefail prove.sh > prove.out 2>&1) || fail "$c with a failed test ($format) should fail"
    grep -q "::error::a test of $c failed" "$tmp/prove.out" || fail "$c: no error for its failed test"
  done
done

# the video step, with a stand-in swift: its exit status is swift test's, and the log reaches the output either way
for status in 0 1; do
  code=0
  (cd "$tmp" && PATH="$tmp:$PATH" && printf '#!/bin/sh\necho from-swift\nexit %s\n' "$status" > swift && chmod +x swift &&
     bash -e video.sh > video.out 2>&1) || code=$?
  [ "$code" = "$status" ] || fail "the video step exited $code when swift test exited $status"
  grep -q from-swift "$tmp/video.out" || fail "the video step did not print its log (swift exit $status)"
done

echo "s1445 OK"
