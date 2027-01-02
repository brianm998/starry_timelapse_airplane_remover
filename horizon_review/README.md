# Horizon Review

A macOS app, for the owner only, to validate incoming horizon submissions and browse the horizon corpus
(`horizon_corpus/README.md`). It is a front end: it reads files on the NAS, runs `horizon_corpus/review.py` and
`drain.py` from the star main checkout for anything that changes state, does not link StarCore and never handles
the GitHub token. It is not part of star: English only, no Kotlin twin.

So far it watches for submissions: a menu bar icon with the number waiting, a notification for each new one, warnings
for a failing or stopped drain and an unreachable corpus, and "Check GitHub now". The main window has the Incoming
section (the list and the selected submission) and the Corpus section, and there are the settings.

## The corpus

The Corpus section lists every accepted sample (`review.py corpus --json`), when first shown and on Refresh.

- Command-F searches id, scene group, camera, tags and notes; every word must match, case and accents ignored.
- Facets on the left narrow by property and date. Values of one facet are alternatives, except tags, which are all
  needed. Each value shows how many samples it would give.
- A grid of thumbnails with the mask's outline, or a sortable table. The filter and layout are remembered. A sample
  opens in the viewer with all that is known of it, the other samples of its scene group, "Show in Finder" and
  "Copy path". A holdout sample says that it is kept for blind scoring.
- Camera and the owner's notes can be changed, here and in the Incoming detail; nothing else can. They are saved
  with `review.py catalog-set --json` on Return or when the field loses focus (`CatalogEditor`: one save at a time;
  the value shows at once and goes back, with the reason, if it cannot be saved). A camera read from the shoot name
  says so until confirmed (Return or "Confirm") or changed.
- The last listing is kept in the app's caches folder and shown at once, with its age while it is not fresh.

## The viewer

`HorizonViewer` shows a list of `ViewerItem`s (a frame, its mask, optionally star's first mask and the painted band)
and a selection; it knows nothing about submissions or samples.

- Pinch or Command-scroll zooms, drag or scroll pans, Fit and 100% (one image pixel per screen pixel) are buttons.
  Zoom and position stay when stepping between frames of one size.
- Keys, while the picture has the focus: Left/Right step, O cycles the overlay (off, outline, tint sky), 0 fits,
  1 is 100%.
- The full image replaces the preview only when the screen needs more pixels than the preview has.

## Incoming

- `SubmissionStore` runs `review.py list --json` from the star checkout when the window opens, when the waiting ids
  change and on Refresh, one run at a time. A failed or slow run keeps the list on screen and says why.
- The list is newest first (or oldest); the detail has the viewer (painted frames first, then the extras) and below
  it the facts and checks. Text a submitter typed is shown as plain text.
- Drag the edge above the information to resize the picture; double-click resets; the height is kept.
- The selection is `AppModel.selectedSubmission`, which a notification click also sets. It is dropped when the
  submission leaves the list.
- A duplicate's "Show" link opens that sample in the Corpus section.
- Masks can be edited and saved: see "The mask editor".

## Deciding

- Below the submission: precision (the submitter's choice preselected, else none), tags, Approve (Command-Return) and
  Deny, which asks first: denying deletes the files on the NAS for good.
- A moving submission with more than one mask also has a scope switch: All frames sets every frame (where they differ
  it says "Mixed"), This frame follows the viewer. The strip marks approximate and changed frames. Approve needs a
  precision for every frame; the hint beside it shows the first that lacks one. `frames` is sent only when a frame
  differs from the others or from what was submitted. Changes are kept until decided or the submission changes;
  "Reset to submitted" undoes them.
- `DecisionQueue` runs `review.py decide --json` for one decision at a time, in the order they were made. A waiting one
  can be taken back. After a button the next undecided submission is selected.
- A failed one stays with its message and output until it is retried or dropped; nothing is retried by itself. A
  success refreshes the list and shows the command's message, which names the landing task.
- A decision holds the sha256 of the `submission.json` that was on screen; if the file differs when its turn comes,
  it fails with "changed since you decided". Retry takes the file as it is then.
- The queue is kept in `UserDefaults`. After a restart, what was unfinished comes back as "not finished: check and
  retry". Quitting with decisions waiting or running asks first.

## Watching

- `incoming/` is listed every two minutes, on wake and when the window opens (polling: FSEvents does not see changes
  made elsewhere on an NFS share). A submission counts when it is a real folder with a safe name and a
  `submission.json`, and is not in the corpus. The owner's `p0-*` drafts count.
- A scan with no answer in 10 seconds, or no `incoming/`, shows "Corpus unreachable" and keeps the last list. No
  other scan starts while one is stuck.
- Each id is announced once (remembered in `UserDefaults` until it leaves `incoming/`); more than three at once give
  one summary; the first run announces nothing. A notification says only the kind and frame count.
- The drain is warned about when `reports/drain-status.json` says `ok: false` or is over three hours old.
- "Check GitHub now" runs the main checkout's `horizon_corpus/drain.py`.

## The mask editor

"Edit mask" above the viewer edits the selected frame's mask. Corpus samples and submissions with a queued decision
cannot be edited.

- **Sky brush**, **Ground brush**: round, sized in screen points, `[` and `]` change it, Option swaps the two while
  held. **Line**: draw the horizon freehand; on release each column it crosses is sky above and ground below, the
  last pass winning.
- A drag is one undo step (Command-Z, Shift-Command-Z); "Revert to saved" is one too. Pan with Space-drag or a
  two-finger scroll. The edge as opened stays as a dashed line.
- Unsaved edits are kept per submission and mask file (frames that share a mask share the edit) while the app runs, marked in the strip. They disable Approve, and
  closing the window or quitting asks first. An approved or denied submission's edits are dropped.

- **Save mask** (Command-S) writes the selected frame's mask as a PNG into a private temporary folder and runs
  `review.py revise --json`, which replaces the mask on the NAS and runs the checks again. Editing and deciding are
  locked meanwhile. On success the mask is loaded again, the undo stack is gone and the new checks show; on failure
  the edits stay and the reason is shown.
- A mask saved earlier says "mask edited" and has **Restore submitted mask…**, which asks first.

`MaskSaver` (saving and restoring), `MaskEditModel` (the pixels and the undo tiles, no view code), `MaskEditStore` (the unsaved edits), `ViewerEditing`
(the gestures) and `EditLayer` (drawing, a tile at a time).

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
- Viewer: `ViewportTransform` (all view and image pixel geometry, also for a mask editor), `ViewerModel` (selection,
  loading, levels), `ViewerCanvas` (drawing and input) and `HorizonViewer` (controls and thumbnails).
- Corpus: `CorpusStore` (the listing and its cache), `CorpusFilter` (a plain value: search and facets),
  `CorpusBrowser` (the section's state) and the `Corpus*View` files. `ReviewListing` is how a `review.py` listing
  is run and read, for any store of one.
- The NAS is an NFS mount that can hang: never touch a file on it on the main thread.

## Tests

    swift test --package-path horizon_review

(suite `test-horizon_review`). They put nothing on screen: views are drawn with `cacheDisplay` in a window that is
never ordered in. Set `HORIZON_REVIEW_RENDERS` to a folder to keep the pictures.
