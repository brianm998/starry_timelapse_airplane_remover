# Windows ui shard: a Skia render wedge ends in 2 minutes (#1566)

In run 46808266656, 13 `ui` features on windows-2022 each sat 12 minutes (the step hang limit) with the AWT event thread RUNNABLE in
native `org.jetbrains.skia.Canvas._nDrawPicture` (via `SkikoComposeUiTest.render`), one core pegged, stard idle. The wait deadline in
`waitFor` is checked inside the idle loop and is never reached while the render does not return.

Change (test harness only, no product code, no strings): `StepWatchdog` in `DesktopFeatureRunner.kt` now notices the event thread sitting in
`_nDrawPicture` at every 5 s poll for 120 s, prints `RENDER WEDGE` with every thread's stack and per-thread CPU, and ends the JVM, so a
wedged feature costs about 2 minutes, not 12. The cause (which composable/picture) is not yet attributed: read the `RENDER WEDGE` stacks
in the next Windows ui run. The 90 s "processing.modal" failures are a separate runner-speed issue and untouched.
