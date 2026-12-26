# art

`masters/` holds the received images (named by brief ID), `slots.json` the runtime slots.
`python3 art/export.py` writes the gui imagesets, `star-desktop/src/main/resources/art/` and the generated
`StarArt.swift` / `StarArt.kt`, plus the app icon (mac `gui/star/StarIcon.icon`, desktop `star.icns`/`star.ico`/`star.png`) from `ICON-bg`, `ICON-mountains`, `ICON-star` (and `ICON-small` for 16-64 px in the icns; `ICON-star-on-black` is the star's source, not read) in masters, with `star.ico`/`star.png` still from BR-1 and BR-2. The three `.icon` layers (`Assets/sky.png`, `mountains.png`, `star.png`, byte copies of the masters) are full-bleed: macOS 26 applies the rounded shape and highlights itself, and art that does not fill the square is shrunk onto a grey tile. `star.icns` composites the three into the classic rounded tile. `--check` exits 1 if anything would change; `--sheet out.png` writes a contact sheet on #050A17.
`import_masters.py <first_41 dir>` was the one-off that copied the masters in (sha256 against MANIFEST.csv).
Needs Python 3 with Pillow and numpy.

Installer and README art, also written by `export.py`: `docs/readme-hero.jpg` (BR-7c, JPEG, at most 400 KB; the
README's first image), and `star-desktop/packaging/dmg/{Star-background.tiff,Star-dmg-setup.scpt}` (BR-7a at 144 dpi,
and the Finder layout that puts the app in the left third and the Applications link in the right third).
BR-7b (Windows installer side panel) is not used: see `star-desktop/packaging/README.md`.
