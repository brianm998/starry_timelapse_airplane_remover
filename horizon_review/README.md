# Horizon Review

A macOS app, for the owner only, to validate incoming horizon submissions and browse the horizon corpus
(`horizon_corpus/README.md`). It is a front end: it reads files on the NAS, runs `horizon_corpus/review.py` and
`drain.py` from the star main checkout for anything that changes state, does not link StarCore and never handles
the GitHub token. It is not part of star: English only, no Kotlin twin.

So far it is the shell: a menu bar icon with the number of submissions waiting, a main window with the Incoming and
Corpus sections (both empty), and the settings.

## Install

    horizon_review/install.sh

builds a release, assembles `Horizon Review.app`, signs it with an "Apple Development" certificate and replaces the
copy in `~/Applications`, quitting a running one first. It does not launch the app. `--no-install` stops after
signing and prints the bundle's path.

Without a usable certificate it signs ad hoc, and macOS asks for permissions again after every install. There is no
sandbox and no notarisation: the app is built where it runs. There is no Xcode project on purpose.

## Settings

- **Corpus folder**: by default `STAR_HORIZON_CORPUS`, else `/mammoth/star_horizon_test_data`. An app started from
  the Finder does not see your shell's environment.
- **star main checkout**: by default `~/git/nighttime_timelapse_airplane_remover`; it must hold
  `horizon_corpus/review.py`.
- **Open at login**: macOS keeps this one (`SMAppService`); the folders are in `UserDefaults`.

## How it is put together

- `Sources/HorizonReview/` holds only `@main`.
- `Sources/HorizonReviewKit/` holds everything else: `AppModel` (the waiting count and the selected section),
  `AppSettings`, the scenes and views, and `WindowPolicy`. The app is a menu bar accessory (`LSUIElement`); it
  becomes a regular app, with a Dock icon and menus, while a window is open.
- Pictures: `FrameImageLoader` (decoding and the caches), `Levels` (brightening a frame) and `MaskImage` (sky or
  ground, its edge and tint). A file is named as a `FolderFile`, relative to its submission or sample folder, and
  is opened only when it resolves inside it.
- `SMAppService` and activation are behind protocols (`LoginItem`, `ActivationControlling`): tests use fakes.
  Anything else that needs a real app bundle, such as `UNUserNotificationCenter`, goes behind one too.
- The NAS is an NFS mount that can hang: never touch a file on it on the main thread.

## Tests

    swift test --package-path horizon_review

(suite `test-horizon_review`). They put nothing on screen: views are drawn with `cacheDisplay` in a window that is
never ordered in. Set `HORIZON_REVIEW_RENDERS` to a folder to keep the pictures.
