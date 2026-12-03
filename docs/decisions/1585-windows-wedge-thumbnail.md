# 1585 — Windows shard 3 wedge: load the thumbnail-size preview in the Processing modal

Ticket #1606. Evidence: Gherkin run 47070391639 (windows-2022 shard 3). Only autoMovingTiff16 failed; the #1566 watchdog printed
`RENDER WEDGE ... _nDrawPicture has not returned for 120s`. The AWT event thread spent 128 CPU-seconds in
`Canvas.drawPicture <- RenderNodeLayer.drawLayer`; stard was healthy and finished cleanly.

Hypothesis (the stack does not name the picture): the Processing modal's newest-frame thumbnail loaded the full 4240x2827 preview and
Skia's software rasteriser downsampled it into a 96x64 dp box on every redraw. Change: `newestPictureLoader` asks for
`PREVIEW_SIZE_THUMBNAIL` first and falls back to the full preview. The RENDER WEDGE dump now prints the thumbnail bitmap size, so a
recurrence confirms or refutes this.

Performance only: no string, layout or behaviour change, so the macOS gui (Core Animation) needs no twin and the catalogues are untouched.
