# 2484 Private releases through MASON

Task #2529. A single star train uses a version bump commit and a distinct annotated
`release/{version}-{build}` tag for each build. MASON reads older
`release/{version}` tags as history, including the public 1.0.0 release. Both the
CLI and Kotlin client workflows must finish for a complete private draft. The
train also covers notarized distributions and the macOS App Store upload to
TestFlight.

Use user-facing notes because the macOS new-release sheet shows the GitHub
release body. Start builds manually until the first build is ready. The owner
then sets 01:00 nightly builds in the star registration (#2534) because a
release consumes about 30 jobs on the shared GitHub account. Draft retention
follows once MASON #2524 is live. The schema 1 manifest can land ahead of both
changes.
