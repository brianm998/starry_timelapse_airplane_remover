# 1631: Windows Gherkin wedge, frame pictures drawn plain

Decision: on the Windows Gherkin runner, set `star.gherkin.plainArt` for every feature (not only `@ui`) and add
`star.gherkin.plainPictures`, which makes FrameImageView, filmstrip cells and the processing thumbnail box lay out the same but draw no bitmap.

Why: the watchdog saw the AWT event thread in Skia `_nDrawPicture` for 120 s on the software-rendered runner during "When I process every
frame", and halted the JVM. Both dumps said `plainArt=false`, and the stack does not name the picture, so every frame picture is made plain.

Also: the newest-frame processing thumbnail is downscaled to the flipbook's 192x128 box, so shipping never feeds a 12 MP-class bitmap into a
96x64 dp box. Performance only; macOS is unaffected and no strings change.

Verification is CI only: the next windows-2022 Gherkin/desktop shard 1 must not print RENDER WEDGE.
