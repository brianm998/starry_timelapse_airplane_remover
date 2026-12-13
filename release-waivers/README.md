Release waivers read by `.github/scripts/release_guard.py` (the `release-guard` job). `<version>.md` lets the tag
`release/<version>` go ahead without a green `Gherkin: full` run. Format, one directive per line:

    run: <run id>                     the Gherkin: full run on the tagged commit (or its gated parent)
    waive: <job name substring> -- <reason>     one per failing job accepted; every failed job must match one
    run: none -- <reason>             accept having no full run at all
