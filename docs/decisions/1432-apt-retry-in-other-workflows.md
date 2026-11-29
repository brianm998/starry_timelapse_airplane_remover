# 1432 — Retry apt in the other workflows too

Task #1450. wgpu, removal-measure, ffmpeg, pr-gate, ffmpeg-gpu, cli and opencv ran `apt-get update` and `install`
once, so a mirror outage turned their Linux jobs red. Task #1449 landed first and pointed those steps at
`.github/scripts/apt-install.sh` (1431). They now call `scripts/ci/apt-install-retry.sh` instead, with the same
packages and the same `if:` conditions. This supersedes that part of 1431.

- **Which script:** `scripts/ci/apt-install-retry.sh` (five attempts, 30, 60, 120 and 180 s apart, apt retries and
  timeouts), not `.github/scripts/apt-install.sh` (three attempts, 20 and 40 s): 1422 records a red run that three
  tries that close together did not survive. All seven steps already passed `--no-install-recommends`, which the
  script adds itself.
- **gherkin.yml** needed no change: #1447 had already replaced its inline loop.
- **Not chosen:** merging the two scripts. The installer jobs of kotlin-client.yml install a .deb with its
  recommended packages, which the longer script cannot do; both stay as they are.
- **Paths filters:** wgpu, ffmpeg-gpu, kotlin-client and gherkin-smoke now run on a change to the script. wgpu and
  ffmpeg-gpu no longer list `.github/scripts/apt-install.sh`, which they stop using; kotlin-client still does.
- **Limit:** a longer outage still turns a job red, and a rerun is then the remedy.
