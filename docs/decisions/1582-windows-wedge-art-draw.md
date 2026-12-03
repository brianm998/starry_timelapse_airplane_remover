# 1582 — Windows ui wedge: stop drawing art bitmaps (experiment)

Task #1607. On the windows-2022 `Gherkin/desktop · ui` shard, 8 features hit RENDER WEDGE (the AWT event thread sits in Skia
`_nDrawPicture` for 120 s) and 5 more time out on `processing.modal` because the event thread is too busy drawing. The screens involved
show `ScaledArtImage(ART_IMPORT)` or the processing modal. The cause is not proven and the runner cannot be reproduced here.

Decision: a guarded experiment. `star.gherkin.plainArt=true` makes `ScaledArtImage` and `ArtImage` lay out at exactly the same size but
draw no bitmap. The harness sets it only for `@ui` features when `os.name` starts with Windows; shipping, Linux and macOS are unchanged.
The RENDER WEDGE header now names the screen, the visible test tags and whether plain art was on, so a recurrence names the next suspect.

Consequences: gallery screenshots taken on Windows lose their art. No product behaviour, catalogue key or `gui/` file changes (art pixels
are not user-visible behaviour and macOS is untouched), so no translation and no Swift twin. The `STAR_GHERKIN_ART_SIZES` art-size log
from the plan was not added; the header attribution comes first.

Verification is CI-only: read the next `Gherkin/desktop (windows-2022) · ui` job for `RENDER WEDGE` and `processing.modal` timeouts.
If gone, a follow-up pre-downscales the art and removes the flag; if not, the flag is removed and the header's suspect is pursued.
