# 1876: MASON's build-gui strips the app icon on older hosted runners

Task #2079. `build-gui` fails on GitHub's macos-15 runner (Xcode 26.3) at `CompileAssetCatalogVariant`.
Run 48099501589 shows actool's asset agent dying with `IBPlatformToolFailureException: The tool closed the
connection` while compiling `gui/star/StarIcon.icon`. Decisions 0651 and 0652 saw the same for the Gherkin gui
jobs and added `scripts/ci/strip-app-icon.sh`, wired into `gherkin.yml` only.

Decision: `.mason/scripts/gui-prepare.sh` runs that script when `GITHUB_ACTIONS=true` and the macOS major version is
below 26. Other machines, macOS 26 runners and the release/signed builds keep the icon and the tracked project is untouched.

Follow-up: fix the `.icon` bundle written by `art/export.py` so the strip can go.
