# 1673: plain art and plain pictures on macOS too (#1728)

**Cause.** `Gherkin/desktop (macos-15) · ui` went red: the AWT event thread wedged in Skia `_nDrawPicture` (software Skia on the runner) and
the RENDER WEDGE watchdog halted the JVM after 120 s. In run 47540957497 four features wedged in attempt 1 and uiGalleryLocation again in
attempt 2. Every dump printed plainArt=false plainPictures=false. It is the same signature fixed on Windows by #1607 and #1631.

**Decision.** DesktopFeatureRunner sets `star.gherkin.plainArt` and `star.gherkin.plainPictures` on macOS as well as Windows (not Linux).
Test harness only; no product change. Screenshots on macOS show blank art, as on Windows. The fix is speculative: the stacks do not name the picture.

**Verification (CI only).** The next `Gherkin/desktop (macos-15) · ui` job must print no RENDER WEDGE and pass all features. If it still
wedges, read the header flags and stacks for the next suspect (the Initial-screen start video, the import dialog).
