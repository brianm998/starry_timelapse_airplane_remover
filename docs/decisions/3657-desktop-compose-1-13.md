# 3657: desktop images are loaded by our own classpath loader

**Decision.** `painterResource(String)` is replaced by `resourcePainter`, which decodes the PNG or
JPEG with Skia into an immutable `BitmapPainter`. The images stay in `src/main/resources`.

**Why not the Compose resources library.** It would move and rename every image, change the output
paths of `art/export.py` and the lookups by name (tool icons, cursors), and add a build step. The
loader uses the decoder `painterResource` used, so nothing looks different.

**Limit.** It reads raster files only. An SVG or XML vector image would need its own loader.
