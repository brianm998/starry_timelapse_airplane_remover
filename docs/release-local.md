# Building star's macOS release jobs on the owner's Mac

GitHub sometimes gives a release run no Mac runner. That is not a failure of the release: MASON builds the dropped
job here, in a clean clone at the tag's commit, and puts the files into the same draft. The format of a recipe is in
MASON's `docs/releases.md`, "A dropped job is built on this Mac". The recipe below goes in the machine's registration
file, **never in this repository**, because it runs with signing credentials.

The work of each job is in `scripts/release/macos-*.sh`; the workflows call the same scripts. A recipe works only for a
tag whose commit has these scripts.

## The jobs

| job (as GitHub names it) | script | needs | makes | signs / notarizes / uploads |
|---|---|---|---|---|
| `OpenCV (macos) / OpenCV (macOS, macos-15)` | `macos-opencv.sh` | | `libopencv2.a` and headers | no |
| `ffmpeg / macOS universal (macos-15)` (cli) | `macos-ffmpeg.sh gpl` | | universal ffmpeg, ffprobe | ad hoc |
| `ffmpeg-macos / macOS universal (macos-15)` (desktop) | `macos-ffmpeg.sh gpl` | | the same | ad hoc |
| `ffmpeg-lgpl / macOS universal LGPL (macos-15)` | `macos-ffmpeg.sh lgpl` | | LGPL ffmpeg, ffprobe | ad hoc |
| `macOS (macos-15)` | `macos-cli.sh` | OpenCV, Linux | `star`, unsigned cli `.pkg` | no |
| `macOS end-to-end (installed .pkg)` | `macos-cli-e2e.sh` | macOS | nothing (test) | no |
| `macOS signed release (macos-26)` | `macos-signed-release.sh` | macOS, ffmpeg, guard, secrets | `star_cli_<v>.pkg`, `star_app_<v>.pkg` | signs and notarizes (Developer ID) |
| `macOS end-to-end (signed + notarized .pkg)` | `macos-signed-e2e.sh` | signed release | nothing (test) | checks them |
| `macOS App Store build -> TestFlight (macos-26)` | `macos-testflight.sh` | ffmpeg-lgpl, guard, secrets | TestFlight build | signs (Apple Distribution) and **uploads** |
| `macOS signed + notarized installer (macos-15)` | `macos-desktop.sh` | ffmpeg-macos, guard, secrets | `Star-Desktop_<v>.dmg`, app image | signs and notarizes |
| `macOS end-to-end (installed app)` | `macos-desktop-e2e.sh` | desktop installer | nothing (test) | no |

A runner installs the cli packages with `sudo installer`; this Mac never does, the end-to-end scripts unpack the
package into a temporary folder. So a local run does not exercise the installer itself.

## The recipe

Add to star's registration file (`~/.config/mason/projects/star.toml`), then `mason project reload --project star`.

MASON waits only for jobs `[release.steps]` maps, so add these lines to the existing `[release.steps]` table:

```toml
"OpenCV (macos) / OpenCV (macOS, macos-15)"        = "build"
"ffmpeg / macOS universal (macos-15)"              = "build"
"ffmpeg-macos / macOS universal (macos-15)"        = "build"
"ffmpeg-lgpl / macOS universal LGPL (macos-15)"    = "build"
"macOS (macos-15)"                                 = "build"
"macOS end-to-end (installed .pkg)"                = "build"
"macOS end-to-end (signed + notarized .pkg)"       = "build"
"macOS end-to-end (installed app)"                 = "build"
```

and the recipes:

```toml
[release.local]
env_file = "/Users/brian/.config/mason/release/star.env"

[release.local.jobs."OpenCV (macos) / OpenCV (macOS, macos-15)"]
command = "bash scripts/release/macos-opencv.sh"
files = [".release-out/opencv-macos.tar.gz"]
artifact = "opencv-macos"
time_limit = "90m"

[release.local.jobs."ffmpeg / macOS universal (macos-15)"]
command = "bash scripts/release/macos-ffmpeg.sh gpl"
files = ["ffmpeg/dist/macos-universal/ffmpeg", "ffmpeg/dist/macos-universal/ffprobe", "ffmpeg/dist/macos-universal/LICENSE-ffmpeg.txt", "ffmpeg/dist/macos-universal/BUILDINFO.txt"]
artifact = "ffmpeg-macos-universal"
time_limit = "90m"

[release.local.jobs."ffmpeg-macos / macOS universal (macos-15)"]
command = "bash scripts/release/macos-ffmpeg.sh gpl"
files = ["ffmpeg/dist/macos-universal/ffmpeg", "ffmpeg/dist/macos-universal/ffprobe", "ffmpeg/dist/macos-universal/LICENSE-ffmpeg.txt", "ffmpeg/dist/macos-universal/BUILDINFO.txt"]
artifact = "ffmpeg-macos-universal"
time_limit = "90m"

[release.local.jobs."ffmpeg-lgpl / macOS universal LGPL (macos-15)"]
command = "bash scripts/release/macos-ffmpeg.sh lgpl"
files = ["ffmpeg/dist/macos-universal-lgpl/ffmpeg", "ffmpeg/dist/macos-universal-lgpl/ffprobe", "ffmpeg/dist/macos-universal-lgpl/LICENSE-ffmpeg.txt", "ffmpeg/dist/macos-universal-lgpl/BUILDINFO.txt"]
artifact = "ffmpeg-macos-universal-lgpl"
time_limit = "90m"

[release.local.jobs."macOS (macos-15)"]
needs = ["OpenCV (macos) / OpenCV (macOS, macos-15)"]
command = "bash scripts/release/macos-cli.sh"
files = ["cli/.build/star_cli_{version}_unsigned.pkg"]
artifact = "star-cli-macos-pkg-unsigned"
time_limit = "90m"

[release.local.jobs."macOS end-to-end (installed .pkg)"]
needs = ["macOS (macos-15)"]
command = "bash scripts/release/macos-cli-e2e.sh"
time_limit = "20m"

[release.local.jobs."macOS signed release (macos-26)"]
needs = ["OpenCV (macos) / OpenCV (macOS, macos-15)", "macOS (macos-15)", "ffmpeg / macOS universal (macos-15)"]
command = "bash scripts/release/macos-signed-release.sh"
files = ["cli/.build/star_cli_{version}.pkg", "gui/.build/star_app_{version}.pkg"]
artifact = "star-cli-macos-pkg"
time_limit = "3h"

[release.local.jobs."macOS end-to-end (signed + notarized .pkg)"]
needs = ["macOS signed release (macos-26)"]
command = "bash scripts/release/macos-signed-e2e.sh"
time_limit = "20m"

[release.local.jobs."macOS App Store build -> TestFlight (macos-26)"]
needs = ["OpenCV (macos) / OpenCV (macOS, macos-15)", "ffmpeg-lgpl / macOS universal LGPL (macos-15)"]
command = "bash scripts/release/macos-testflight.sh"
uploads = true
marks_upload = true
time_limit = "3h"

[release.local.jobs."macOS signed + notarized installer (macos-15)"]
needs = ["ffmpeg-macos / macOS universal (macos-15)"]
command = "bash scripts/release/macos-desktop.sh"
files = ["star-desktop/build/compose/binaries/main/dmg/Star-Desktop_{version}.dmg", "star-desktop-app.tar"]
artifact = "app-image-macos"
time_limit = "3h"

[release.local.jobs."macOS end-to-end (installed app)"]
needs = ["macOS signed + notarized installer (macos-15)"]
command = "bash scripts/release/macos-desktop-e2e.sh"
time_limit = "20m"
```

A job that uses OpenCV or ffmpeg takes them from `$MASON_INPUTS/<artifact>/` and builds them itself when they are not
there. `needs` is complete: every job whose files or success the command depends on, since MASON does not see GitHub's
job graph. The signed release and the desktop installer upload two workflow artifacts each on GitHub; `artifact` names
the one a later job reads.

MASON kills a job when it restarts and starts it again in a cleaned clone. A whole-job run first removes the source
checkouts `git clean` leaves behind (`opencv/opencv`, `ffmpeg/.work`, the `.build` folders), so run a script by hand
in a clone, not in a tree whose builds you want to keep. TestFlight creates `$MASON_UPLOAD_MARK` after the package has
been validated and right before the upload.

## Jobs a normal release skips

None of the jobs in `[release.steps]` above is skipped by its own `if:` on a release that is not a dry run
(`Upload installers to MASON's draft` is skipped on a dry run). These are skipped on a release tag, and none of them
needs a line or a recipe: `ffmpeg (macOS lookup)`, and the jobs `opencv.yml` and `ffmpeg-gpu.yml` hold for the other
platforms of each call (`OpenCV (Linux)`, `OpenCV (Windows, MSVC 14.40)`, `OpenCV (macOS lookup)` in the Linux and
Windows calls, ffmpeg's Linux and Windows builds). `OpenCV (macOS, macos-15)` is skipped only off a tag, when the
prebuilt asset is there.

## The credentials file

`/Users/brian/.config/mason/release/star.env`, `chmod 600`, `KEY=VALUE` lines. The names are the GitHub secrets';
GitHub does not give their values back, so make each again from its source. `KEYCHAIN_PASSWORD` is not needed here
(the script makes a random one).

| name | where the value comes from |
|---|---|
| `APPLE_CERTIFICATE_P12_BASE64` | Keychain Access, My Certificates: export **both** "Developer ID Application" and "Developer ID Installer" with their keys as one `.p12`, then `base64 -i file.p12` |
| `APPLE_CERTIFICATE_PASSWORD` | the password chosen at that export |
| `APPLE_TEAM_ID` | developer.apple.com, Membership (the Developer ID team) |
| `APPLE_API_KEY_P8_BASE64` | App Store Connect, Users and Access, Integrations: the `AuthKey_<id>.p8` (downloadable once; role App Manager or Admin), `base64 -i` |
| `APPLE_API_KEY_ID` | that key's ID |
| `APPLE_API_ISSUER_ID` | the issuer ID on the same page |
| `APPSTORE_CERTIFICATE_P12_BASE64` | Keychain Access: export "Apple Distribution" and "Mac Installer Distribution" (or "3rd Party Mac Developer Installer") with keys as one `.p12`, `base64 -i` |
| `APPSTORE_CERTIFICATE_PASSWORD` | the password chosen at that export |
| `APPSTORE_PROVISIONING_PROFILE_BASE64` | developer.apple.com, Profiles: the Mac App Store `.provisionprofile` for the app's bundle id, `base64 -i` |
| `APPSTORE_BUNDLE_ID` | optional: the repository variable of that name (default `com.star`) |

## What this Mac needs

Checked on 2026-12-29: **no job lacks a tool**. Present: Xcode 27.3 (27C47), cmake and ninja under `/opt/homebrew`,
Temurin JDK 21, Rosetta, and under `/usr/local` (Intel Homebrew, run through Rosetta) meson, nasm, pkg-config and
the Eigen headers. `macos-ffmpeg.sh` runs that meson with the arm64 `python3` of `/opt/homebrew`, or else the dav1d
build fails to link. Optional, to drop the Intel copies: `/opt/homebrew/bin/brew install meson nasm pkgconf eigen`.

Differences from the runners: the signed cli release and the desktop installer pin Xcode 27.2, the `macos-15` jobs
take the newest Xcode 26 and TestFlight the newest on `macos-26`. This Mac has 27.3 only, so a locally built release
is built with a newer Xcode than a runner's. Set `DEVELOPER_DIR` in the credentials file to use another one.

## Safety

* Signing happens in a temporary keychain, first in the search list only while the job runs. It is removed on exit,
  on an interrupt, and after a kill (a watchdog in its own session); only that entry is taken out of the list. The default
  keychain is never changed.
* Passwords go to `security` on stdin. The secrets are not exported to the builds. The API key id and issuer id are
  arguments of `notarytool`, `altool` and `xcodebuild`, which take them no other way; they are identifiers, not keys.
* `--dry-run` (the argument only) signs no certificate, notarizes and uploads nothing, and is refused where any
  release secret is set. Without it, a job refuses to start unless `VERSION` matches the tree and every secret it needs
  is there.
* The TestFlight upload creates `$MASON_UPLOAD_MARK` and prints `::release-step destinations:testflight start` right
  before it, and is never retried.
* SwiftPM and Xcode still keep their package caches under `~/Library/Caches`; build products stay in the clone and a
  temporary folder.

## Trying a job without credentials

    bash scripts/release/macos-signed-release.sh --dry-run

In a clean clone. Run it through `mason run --needs compile -- ...`; a job that runs star (`macos-cli.sh`'s smoke
test, the end-to-end scripts) needs `--exclusive`.
