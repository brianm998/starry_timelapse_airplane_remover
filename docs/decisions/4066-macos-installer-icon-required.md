# 4066: a release of the macOS desktop installer needs the macOS 26 icon

Replaces the CI part of 0688. The signed installer job (`kotlin-client.yml`, `macos-signed`) now runs on the `xcode-27`
image, whose actool can compile `StarIcon.icon` (macos-15's cannot). Its check name keeps "(macos-15)".

Decision: `fixBundledBinaries` fails when `STAR_REQUIRE_MACOS_ICON=true` and the icon is not compiled or not named in
Info.plist. The workflow sets it for a real release only (`resolve-release` says `dry_run=false`: a release tag, or a
dispatch with dry run off). Dry runs, branch pushes and local builds warn and ship `star.icns` only, as before.
