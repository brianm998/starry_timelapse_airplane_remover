# gherkin/ui

The shared expectations for the macOS gui and the desktop client (see `plans/GUI_CLIENT_PARITY_PLAN.md`, §6).

* `commands.json` — the menu commands both clients offer, by the catalogue key of their label. Layer 0 of the plan: each client has a
  unit test (`CommandTableTests` in `gui/starTests`, `CommandTableTest` in `star-desktop/src/test`) that reads this file and checks its
  own menu code uses every key, so a command added to one client only is a failing test in the other. `knownGaps` lists, per client,
  what that client does not offer yet and why; an entry that is no longer true fails the test, so it has to be removed.

* `ids.json` — the identifiers a UI step may use (`accessibilityIdentifier` in the gui, `testTag` in the desktop client). `IdRegistryTests` and
  `IdRegistryTest` scan each client's source: every id both carry is in `ids`, every id one client lacks is in that client's `knownGaps`
  with the reason, and an id found that is in neither list, or a gap that has been closed, fails. A control added on one side only is
  therefore a failing test until the other side has it or the gap is written down.

* `vectors/` — small tables of expected answers that both clients are held to, for the logic one of them had to copy by hand (the desktop
  copies StarCore's), or that one of them hides inside a view. Each file says in its `comment` what it pins; each has a test on both sides.

  | file | what it pins | gui / StarCore test | desktop test |
  |---|---|---|---|
  | `constants.json` | disk-space ratio, keypoint divisor choices, custom frame rate rule, playback speeds, the neighbour-frame bound, the clean method choice and its texts | `SharedConstantsTests` | `SharedConstantsTest` |
  | `processingHeadline.json` | the processing screen's headline, overall and duration texts (record with `STAR_VECTORS_RECORD=1` under `swift test` in StarCore) | `ProcessingHeadlineVectorsTests` | `ProcessingHeadlineVectorsTest` |
  | `numberInput.json` | how a typed number is read (decimal comma, stray characters invalid) and a double shown plain | StarCore `NumberInputVectorTests`, `SharedConstantsTests` (the Speed vs. Sharpness field) | `NumberInputVectorTest` |
  | `stepRates.json` | the "about N left" per step | StarCore `StepRateVectorTests` | `StepRateVectorTest` |
  | `byteFormat.json` | a byte count as a user reads it | StarCore `ByteFormattingTests` | `SharedConstantsTest` |
| `releases.json` | the update check: drafts and prereleases are not offered; one malformed release element does not hide a valid newer one | StarCore `ReleaseManagerTests` | `ReleaseCheckTest` |
  | `outlierColumns.json` | the outlier table's columns, order, defaults and header keys | `OutlierTableTests` | `OutlierColumnsTest` |
  | `clickRules.json` | what a click on an outlier group does (the decision it leaves; apply the tool or open the multi-choice sheet) | `ClickRuleTests` | `ClickRulesVectorTest` |
  | `startScreen.json` | the start screen's controls, in order, with their labels and hover texts | `StartScreenTests` | `StartScreenTest` |
  | `multiSheets.json` | the two multi-frame sheets' titles, the area sheet's Trash switch and the inline "the next [N] frames" count | `MultiSheetLayoutTests` | `MultiSheetLayoutTest` |
  | `dropResolution.json` | what dropping files on the start screen opens: the first path decides; images open their parent folder (spaces, non-ASCII), several videos or a missing first file do not open as a sequence | `DroppedImageTests` | `ResolveDropTest` |

  A vector that changes on purpose is changed in the same commit as both clients. Gradle's `test` task declares `gherkin/ui` and the
  catalogue as inputs, so a changed file reruns the desktop tests; an Xcode run reads them from the source tree.

* `known-gaps.json` — the parity backlog. A `@ui` feature that fails on a client where it is listed here passes, and says `KNOWN GAP`; one that
  fails where it is not listed fails; one that is listed and now passes fails until the entry is removed. `{"gaps": {"<feature>": {"mac-gui": "<why>", "desktop": "<why>"}}}`.
  Both runners read it (`GuiFeatureRunner.knownGap`, `DesktopFeatureRunner.knownGap`). It is empty. It held four features for the desktop for a while, which were gaps of the *test host*, not of the app
  (the desktop has the same menu, windows, start screen and recents button, but the Compose test host has no AWT menu bar or window, and the start screen's ffmpeg video is turned off for a `@ui` feature); they closed when
  the runner learned to work on what the app draws those from (below). It then held one real difference, the decision-tree menu items, until the owner chose the gui's behaviour. A feature of the gui's that fails on the desktop for a real
  difference goes here with that difference as the reason.

## The `@ui` features

`gherkin/features/ui*.feature`, run by the same two runners as the processing features (`GuiFeatureRunner` with XCUITest, `DesktopFeatureRunner` with
the Compose test host over a real `stard`). A `@ui` feature carries `@mac-gui` and `@desktop` both, never `@cli`, and needs no settings steps or
sequence of its own; `@ui-mac-gui-only` or `@ui-desktop-only` (with `@ui`, and the reason in the text under the `Feature:` line) is the way to
say that one client is deliberate. The generator checks all of that, and that every `"<id>"` a step names is in `ids.json` and every `"<key>"` of `reads` is in
the English catalogue, so a feature cannot name a control nobody has.

**Rules** (plan §6.1). A runner may differ from the other in how it clicks, types and waits, never in what the user does. A step asserts what
the user can see (an element by its id) or what lands on disk. Features are short, and one is one launch of the app.

**Inline arguments.** A step in `steps.json` can hold `"<name>"` (a double-quoted string in the feature) or `<name:int>` (a bare integer):
`I click "<id>"` matches `I click "startup.horizon.no"`. The generated `Step` carries `args` (Swift) / `args` (Kotlin), in order. `{placeholder}`s
are different: they stay literal in the feature and the runner supplies their values.

**The vocabulary so far** (`gherkin/steps.json`; ids are those of `ids.json`):

| step | does |
|---|---|
| `a fresh copy of the sequence {sequence}` | copies it, as `I open the sequence` does |
| `I open the copied sequence` | opens it, and stops at the first startup question |
| `I open the copied sequence without its startup questions` | opens it on the sequence screen (gui: `-StarUITestSkipStartupQuestions YES`, which the seam in `ViewModel` reads; desktop: the view model's `autoMode` hook) |
| `I click "<id>"` | clicks the control with that id |
| `I press "<key>"` | `return`, `escape`, `tab`, `space`, an arrow, or one character, with modifiers before it (`cmd+w`) (desktop: a key that is an enabled menu command's accelerator, with the same modifiers, runs that command, as the AWT menu bar would in a real window, since the test host has none; a disabled command's key goes to Compose. Features that rely on it: `uiOutlierClickUndecided` ("2"), `uiOutlierInformationClick` ("8"), `uiMultiSelectSheet`, `uiMultiSheetChoices`, `uiGalleryMultiSelect` ("7"); `uiOutlierClicks` must still act once) |
| `I drag around "<id>"` | drags a small box around the element's centre (24 points square in the gui, 48 pixels on the desktop), held a moment first so that it is a drag; what is under the pointer gets it, which for a group's probe (`outlier.first`) is the frame, so the chosen tool acts on the box: the Multi tool opens its area sheet |
| `I command-click "<id>"` | a click with the command key held (control off a Mac): adds a grid cell to the selection (gui: `XCUIElement.perform(withKeyModifiers:)`; desktop: the key held through the key scope around a pointer click) |
| `I shift-click "<id>"` | a click with shift held: selects the grid cells from the one last plainly clicked (the anchor) to this one (gui: `XCUIElement.perform(withKeyModifiers: .shift)`; desktop: the shift key held through the key scope around a pointer click) |
| `I right-click "<id>"` | opens the control's context menu, whose items `I click the label "<key>"` then presses (gui: the app's menu items; desktop: the popup's) |
| `I click the label "<key>"` | clicks the control that shows the catalogue's text for the key (the one in a sheet or dialog when one is up, else the last one drawn): for the choices of a picker that has no id of its own (gui: a radio button, button or menu item by its label; desktop: the last enabled control with that text, pressed through its own action) |
| `I wait <n> seconds` | does nothing for that long with the app running: for what shows only after a timer in the app or the daemon has gone off, which no condition can wait for (a frame saved ten seconds after an edit). Not for waiting for the app: every other step does that |
| `I wait for processing to finish` | waits (up to 20 minutes) for a run that has begun: the progress line (`processing.progress`, in the left panel of the edit and scrub screens only) says every frame is complete and the run idle, after it has said running. The feature sees the processing screen come up first, presses Return (Preview) to look away from it, and goes to edit mode, where the line is |
| `I wait for processing to stop` | waits (up to 20 minutes) for the run to be idle, whether or not every frame is complete: for a run that another start put an end to, which leaves the frames it had cleared unfinished. The progress line must stay idle for three seconds, so the moment between a run being stopped and the next one starting is not taken for the end. Like the step above, from edit or scrub mode, after the processing screen has come up |
| `I make the window large` | the gui zooms its main window through the Window menu (it opens at 900 by 450 points, where the grid is one cell tall and its lower rows are not built); the desktop's test window is large already |
| `"<id>" is still saying "<text>"` | the element says it now, with no waiting for it to: for a state that must have been there all along, which `says` would let a frame pass by getting there late |
| `"<id>" stops saying "<text>"` | waits (up to 90 s) until the element says something else: for a count that moves off a value it is known to start on, without the feature pinning the new one |
| `I note what "<id>" says` | remembers the element's text now, for the next step |
| `"<id>" stops saying what I noted` | waits (up to 90 s) until the element says something other than the noted text: for a count that moves to another frame's, whatever either platform's numbers are |
| `"<id>" says one fewer than I noted` | waits (up to 90 s) until the element says the noted text with its leading whole number one lower: for a count a click takes one off, whatever the platform's own total |
| `"<id>" says something with "<text>"` | waits (up to 90 s) until the element's text has the words in it: for a line whose rest the feature does not pin, such as the processing headline's "Working on" |
| `"<id>" is shown` / `is not shown` | the id is in the window (waited for, in both directions; the desktop looks in the unmerged semantics tree, so a control a merging parent takes in, such as the badge on a grid cell, has its own id) |
| `"<id>" is above "<id>"` | the first element's top edge is higher on the screen than the second's: the order of a list (gui: `frame.minY`; desktop: `boundsInRoot.top`) |
| `"<id>" is selected` / `is not selected` | a radio choice (gui: the selected trait; desktop: `selectable`) |
| `"<id>" is on` / `is off` | a switch or check box |
| `"<id>" reads "<key>"` | the control's text is the English catalogue's text for the key (`STAR_LANG=en` in both runners) |
| `"<id>" says "<text>"` | the control's text is exactly that (for a text with a number in it, such as `frame 2`) |
| `I type "<text>" into "<id>"` | clicks the field (which opens a tap-to-edit one), replaces what it holds with the text and leaves it focused |
| `"<id>" holds the number <n:int>` | the first whole number in the control's text is that: `7` in an open field, `merge with 7 static neighbors` in one that is not |
| `"<id>" is enabled` / `is disabled` | a control takes clicks (a button not greyed out; gui: `isEnabled`, desktop: no `Disabled` semantics) |
| `the rendered video has one frame per frame of the sequence at <n:int> frames per second` | the one video in the processed copy's `outputPath` (the config's) has as many frames as the copy's sequence has images, at that rate; read with `external_binaries/bin/ffprobe`, as the `@ui` shard builds no `star-output-verify` |
| `the processed copy renders with a slow encoder` | sets the processed copy's `config.json` video settings to VP9 in Matroska (`codec` vp9, `encoder` libvpx-vp9, `pixelFormat` yuv420p, `muxer` matroska) before it is opened, so a render outlasts the time a slow runner takes to click Cancel; the dialog starts from the config (L12) |
| `the processed copy processes one frame at a time` | sets the processed copy's `config.json` to the Custom resource profile with a pipeline depth of 1 and a CPU gate width of 1 (`resourceProfile` custom, `numberOfFramesToProcessConcurrently` 1, `customResources.cpuWidth` 1) before it is opened, so a run over the sequence's frames takes about the sum of their times, long enough to outlast the UI steps a feature takes before it acts on the run |
| `the processed copy's run is held after its first frame` | writes `merge.hold` (text `1`) into the processed copy's working folder (the folder of its `config.json`, which is its `tempOutputPath`): StarCore's `MergeOp` parks the merge of every frame from index 1 on while the file exists (rechecked every 0.25 s, dropped when the op is cancelled), so a run over several frames stays in progress for as long as the scenario likes, however slow its steps are. Alignment and outliers still run. Before the app is launched |
| `the held run is released` | deletes `merge.hold`, so the parked merges go on and the run can finish (desktop: then waits for the UI to be idle). An error if the hold step has not run |
| `the processed copy's frame <to:int> has the outlier groups of frame <from:int>` | replaces `outliers/<to>` in the copy's working folder (the folder of its config.json) with a copy of `outliers/<from>`, so the two frames hold groups at the same pixels. An error if the copy has not been made, the frames are the same, or frame `<from>` has no groups (its `outliers.bin` blob count is 0). Run it before `I open the processed copy`: frames read the files when they load |
| `no video is left in the output folder` | the processed copy's `outputPath` holds no video, waited for up to 30 s (a cancelled render's partial file goes when its process has ended) |
| `"<id>" has the keyboard` / `does not have the keyboard` | the control is the one being typed into (gui: `hasKeyboardFocus`, desktop: `Focused`) |
| `the language is "<code>"` | the run is in that language of the catalogue (default `en`): gui `STAR_LANG`, desktop the `language` preference (the view model applies it when it starts, so an override set before it did is undone); `reads` and the menu steps then use that catalogue; the generator checks the code |
| `a processed copy of the sequence {sequence}` | a copy, in the scratch directory, of the processed sequence the cli made once (`make-processed-fixture.sh`, below), its json files' absolute paths rewritten to the copy |
| `a run was interrupted on the processed copy` | plants a run marker for the processed copy (a pid no process has, an old heartbeat, `resumeConfigPath` its config.json), so the app's next start finds an abandoned run and offers Restart Now. Plant it before the app starts. The gui writes it to `scratch/run-markers` (its STAR_RUN_MARKER_DIR); the desktop to the STAR_RUN_MARKER_DIR the Gradle task sets, and deletes it when the feature ends |
| `I open the processed copy` | opens it as Load Config does (gui `-StarUITestOpenConfig`, with `-StarUITestProbes YES`; desktop `openConfig`); the reopened sequence says where it left off, which the feature closes (`sequenceprogress.close`) |
| `I confirm closing if it is asked` | presses the red button of the work-in-progress question if it comes up within six seconds; not being asked is fine |
| `the app is started with no sequence` | launches on the start screen |
| `the preferences have <n:int> recent sequences` / `the preferences file lists <n:int> recent sequences` | seeds, and then reads, the recents in the scratch `$HOME`'s preferences file |
| `the preferences file is the fixture "<fixture>"` | puts a file of `gherkin/ui/fixtures/prefs/` (`unreadable`: truncated JSON; `foreignKey`: a key only the desktop writes) in the scratch `$HOME` before the app starts; the generator checks the name |
| `the preferences file is still the fixture "<fixture>"` | the file is those bytes now and stays so for four seconds (longer than the app takes to write one it means to) |
| `the preferences file still has the key "<key>"` | the file parses and has that top-level key |
| `the preferences file has an undecodable copy of the fixture "<fixture>"` | `<prefs file>.undecodable` holds those bytes |
| `I choose the menu command "<command>"` / `the menu command "<command>" is enabled` / `is disabled` | by a `commands.json` id: its menu title and label come from that file and the English catalogue (gui: the menu bar; desktop: the menus as data, see below) |
| `the menu "<menu>" is there` / `is not there` | the menu is in the menu bar, by a `commands.json` menu (`file`, `actions`, `tools`, `window`): its title comes from that file and the catalogue; the generator checks the name |
| `the "<window>" window is open` / `is not open` | `debug` or `outlier` (gui: a window with that title; desktop: the view model's flag `Main.kt` shows the window for) |
| `the "<window>" window is titled "<text>"` | the window's title is that text, waited for (only `outlier` on the desktop, whose `Main.kt` titles the window with `outlierWindowTitle`, which the runner calls with the same state; gui: an app window with exactly that title). A feature with this step also has the desktop runner compose the outlier window's content (zero size, no pointer input) while the window is open, so `outlier.window.count` can be read |
| `I open the preferences` | the Preferences sheet or dialog, as the app menu's item (Command-comma) opens it (gui: the key; desktop: what the AWT preferences handler of `Main.kt` calls, `openPreferences`, as the test host has no menu bar) |
| `I open the copied sequence at its location question` | the start screen with the question that asks where a chosen image sequence's files go (gui: `-StarUITestSequenceLocation <dir>`; desktop: `requestSequence`); the open panel that leads to it cannot be driven |
| `I open a video of the copied sequence at its import dialog` | makes a short video from the copy's frames with the bundled ffmpeg and opens it as Load Video does, which raises the import dialog (gui: `-StarUITestOpenVideo`; desktop: `openVideo`) |
| `I start importing a long video of the copied sequence` | makes a video of 1900 frames from the copy's frames (3840 wide, so that extracting it takes longer than a click does, the 19 frames looped, the bundled ffmpeg), opens it as Load Video does and presses Import with JPEG chosen and "extract in the background" off, so the loading screen with its Cancel (`loading.cancel`) is what is up while the frames are extracted (gui: `-StarUITestOpenVideo`, then Return; desktop: `openVideo`, then the Import button) |
| `the video's frames are being extracted` | waits until frame files are in `<video dir>/long-video/`, so a later "gone" cannot pass because the folder was never made |
| `the video's frames folder is gone` | waits (up to 30 s) until that folder does not exist |
| `the file chooser answers with the processed copy` | what File ▸ Open's chooser (an `NSOpenPanel`, an AWT `FileDialog`) answers with, since neither can be driven: the processed copy's folder, which leads to the location question (`sequencelocation.open`). A Given, after `a processed copy of the sequence` and before the app is launched (gui: `-StarUITestChoosePath`, read by `ViewModel.chooseSourceToOpen`; desktop: the `star.ui.choosePath` system property, read by `chooseDirectory` / `chooseFile`). Neither is set outside a test |
| `I open a video of the copied sequence with its extraction held` | the same video, imported in the background and opened on the sequence screen without the startup questions, with every frame but the first held back: a file `<video>.hold` beside the video (its text is the first held frame, `1` here) that StarCore's `VideoFrameSource` watches and a client cannot tell from a slow disk |
| `the video's extraction is released` | removes that file: the held frames come into the frames folder and are announced as extracted |
| `I paint a band across "<id>"` | one drag across the element, from its left edge to its right at 80% of its height (higher if the painter's toolbar covers that on a small window): the horizon painter's band selection (`painter.canvas`), which is complete when it spans the width and then looks for the horizon in it (gui: if that drag leaves the painter with no stroke, Reset still disabled, it paints the same band as a slower drag in the middle of the canvas, then as a row of clicks, and says what each left and the app trace if none takes; the way that took is tried first for the next band in the scenario) |
| `I save a screenshot named "<name>"` | writes the main window as `<dir>/<client>/<name>.png` for the parity gallery (below); `<name>` is letters, digits, `-` and `_`, and one name is used once in a feature |
| `I save a screenshot of the "<window>" window named "<name>"` | the same for a secondary window (`debug`, `outlier`, `alignment`, `blob`) at its own size: the gui photographs the window; the desktop draws `SecondaryWindowContent`, which `Main.kt` puts in its `Window` too, at the size the window opens at |

The features so far (all pass on both clients): `uiStartupDefaults`, `uiStartupReturnStarts`, `uiStartupHorizonQuestion`, `uiStartupMovingHorizonQuestion`,
`uiStartupNoHorizonSkips`, `uiStartupBackToHorizon`, `uiStartupBackFromRemoval`, `uiRemovalSelectiveChoice`, `uiSettingsFromStartup`, `uiSettingsTabs`,
`uiSettingsProcessNow`, then `uiSecondaryWindowToggles`, `uiSecondaryWindowsNeedASequence`, `uiSequenceWindowsGoWithIt` (M11) and `uiRecentsRemove` (D12), and, on the sequence screen reached without the startup questions, `uiModePickers` (Q8), `uiViewPickerNeedsAnImage` (Q1) and `uiFrameKeys`, and on the same screen the menu's state, `uiMenusNeedASequence`, `uiMenuCommandsIdle`, `uiMenuCommandsWhilePainting` and `uiDecisionTreeCommandsIdle` (M12: Actions and Tools are in the menu bar only while a sequence is open; which items are on with a sequence open and nothing running, and while the horizon painter is open; the gui's rules are the reference, `MenuState` is the desktop's copy and `MenuStateTest` also holds the states a feature cannot reach: the processing screen up, a run going, a video rendering). Then `uiPainterOpensInEditMode` (M7: Paint Reference Horizon from scrub or grid switches to edit) and `uiKeysWhilePainting` (M4: under the painter the arrow keys move the frame and a mode key does nothing), `uiNumberFields` (Q9, P3: a number field commits on Return, puts the old number back on Esc, and gives the keyboard back either way), `uiTranslatedScreen` (I1: in German the startup question, the settings sheet and the pickers read what de.json says), `uiSheetsInEveryMode` (from the processed sequence: processing, render and settings commands show their sheet in scrub and grid mode, and so does the end-of-run question), and, from the processed sequence, `uiOutlierClicks` and `uiOutlierClickKeeps` (E1: a click on a group flips its decision, either way, whichever tool is chosen) and `uiGridShowList` (Q2, Q12, Q13: the grid's Show list in the gui's order with the modes the processed sequence has, no badge `grid.badge.<frame>` on a finished cell, and the right panel's `grid.panel.outliers` and `grid.panel.positive` for a frame whose outliers are loaded), and `uiDecisionsSurviveClose` (L3: a decision made just before Close is there when the sequence is opened again), and `uiOutlierWindowRows` (E6: the window opened from the menu lists the current frame's groups over 40 pixels, `outlier.window.count` holding the heading's count, and follows the frame: its title and count change on a key), and the two that put a preferences file under the app, `uiCorruptPreferences` (M1: a file that does not parse is left as it is and a `.undecodable` copy is kept) and `uiSharedPreferences` (M2: a key the client does not know is still there after it saves; opening a sequence is the save). Then `uiVideoRender` (P12, P14, L12: the Render Video dialog opens at the config's rate, a custom rate outside 0.01 to 1000 shows the message and disables Render, and a render writes a video with a frame per image) and `uiVideoRenderCancel` (P12: Cancel removes the partial file, and both clients put the dialog away). Then the two that start a real run on the committed sequence: `uiRenderAllFrames` (L4: Actions > Render All Frames asks the render question and then starts a run, reached by its menu command because the desktop's menu item cannot be tagged) and `uiAutoSelectiveEnds` (L5: a run in Automatic with Selective Auto Clean ends with every frame complete; the whole sequence runs, the slowest `@ui` feature). Then `uiVideoImportCancel` (S1, S7: Cancel on the loading screen of a video import puts the start screen back, with no error and no frames folder left) and `uiOpenWhileProcessing` (M3: File ▸ Open Image Sequence with a run going asks, with Stop and Open; Cancel keeps the run, Stop and Open goes on to the chooser). The settings sheet is reached through the Advanced gear on a startup question, which both clients have, so no seam is needed. `uiSettingsFromScrub` opens it from the menu in scrub mode, on a sequence reached without the startup questions.

`uiMultiSheetChoices` (E4/E5) drives the area sheet, from the processed sequence: "all after" gives the "from frame N to the end" sentence, "some frames" shows `multiselect.count` on 50 and no sentence, "all before" and the Remove overlaying action change the sentence, and after Cancel a second box opens the sheet on the range and action it was left on (the generator allows one scenario per feature, so the second opening is the second half of the one). The choices carry ids in both clients: `multiselect.action.<remove|keep|removeOverlaps|keepOverlaps>`, `multiselect.range.<all|allAfter|allBefore|someAfter|someBefore>`, `multiselect.count`, and the multi-choice sheet's `multichoice.paint.<remove|keep>`, `multichoice.range.*`, `multichoice.count` (no feature opens that sheet yet). The gui's stock `Picker`s are buttons now (`ChoiceButton`), because the segments of a stock picker are AppKit radio buttons that an identifier cannot be relied on to reach; the desktop's rows are `selectable` (so `is selected` works) and tagged with the merging tag.

Then `uiProcessingModalPlanning` (P1, P13: Process All's processing screen has a headline that moves on from the planning line once the plan is built, and Return on it is Preview; the planning line itself is too brief to catch on ten frames, so it is held by unit tests) and `uiUpdateSettingsMidRun` (P4, P11: over a live re-process run, a changed setting, Update and No stop the run and ask the pre-render question again; the restart is the run Process All started, so the post-render prompt comes at its end; the first run is held live over frames 0 to 7, `cancelProcessing` enabled is checked before Update, and no key is pressed after the restart, where Return would be Render Now). A number typed in a settings field is taken on Return, and the Update button is waited for by its label since the daemon's change preview is debounced.

**What the desktop's runner does where the gui has an AWT menu bar, windows and a video.** The desktop's menu bar and secondary windows are AWT, which the Compose test host does not have, so those steps work on what the
app draws them from, and a test holds the drawing to that. The menus are data, `starMenus(app)` (titles, labels, enabled, handler), which `StarMenuBar` draws as the `MenuBar` and nothing else builds; the runner reads it
with `starMenusNow` (on the UI thread, without composing anything) and chooses an item by calling its handler (a disabled item cannot be chosen, as in a menu). A window is open when the flag in the view model that `Main.kt` shows its `Window` for says so, and
`SecondaryWindowsWiringTest` holds `Main.kt` to that. The start screen's ffmpeg video is off for a `@ui` feature (`-Dstar.ui.noIntroVideo`, `NO_INTRO_VIDEO_PROPERTY`; the gui has a video too and plays it), the
preferences are the scratch `user.home`'s, and where a list has a control per row (the recents' remove button) a click on the id takes the first.

**Two things about keys on the desktop's test host.** A click on a control with a hover tip (the neighbour field) leaves the tip up, and a tip is a second Compose root; the key step sends the pointer to a corner, which closes it, and then keys the first root, the window's. And a key sent after a number field gave up the keyboard (Return, Esc) did not reach the host's key handler, though the host held the focus (traced: no event arrived; cause not found), so `uiNumberFields` asks `has the keyboard` / `does not have the keyboard` and does not press an arrow after it.

A feature that presses a key (`uiFrameKeys`) runs on the desktop with the window's key handler (`handleGlobalKey`, which `Main.kt` hangs on the `Window`, outside `StarApp`) hosted on an
ancestor of `StarApp` by the runner (`KeyHost`), in the same bubble phase and with the focus on it: the handler is the real one, the host is the test's own.

**A loaded machine can lose a click or a key** sent while a screen is still being put up (seen with a load average of 10 to 14, from other builds): the gui runner waits for a control to be hittable and its frame to stop
moving, and the desktop runner for the Compose clock to be idle, and neither can be sure. A feature that fails once and passes on a rerun, with the same step and nothing changed, is that; the gui runner also ignores
the windows the last run left open (`-ApplePersistenceIgnoreState YES`), which a restored window used to make an order-dependent failure.

**The settings sheet that stayed on "Loading…" (found and fixed).** The desktop's `uiSettingsFromStartup`, `uiSettingsProcessNow` and `uiSettingsTabs` sometimes (1 run in 54 at first, then 4 to 7 in 21) waited out the 90 s on a sheet that never left "Loading…", with the engine's config already in (traced: `getConfig` answered in 6 ms). The sheet's `produceState` wrote its state after the reply, on whichever thread the reply arrived on; a test host's coroutines run where they are resumed, so it was a worker thread, and now and then composition never saw the write (a thread dump of a hang showed `stard` idle and the UI thread drawing; tracing the write made the race vanish). The sheet writes it on the UI thread now (`withContext(Dispatchers.Main)`, which is where the real app resumes it): 21 runs of the three features in a row. If another sheet ever sticks on "Loading…" in a test, look for a `produceState` or `LaunchedEffect` that writes state after a call that resumes on another thread.

Run one with `./gradlew gherkinTest -Pstar.stard.path=$PWD/../daemon/.build/debug/stard --tests '*.uiStartupDefaultsFeature'` in `star-desktop` (one feature
per Gradle run: a second in the same JVM trips over the first one's leftover coroutines) and with `xcodebuild test … -only-testing:starUITests/GeneratedFeatureUITests/testUiStartupDefaultsFeature`
(see `gherkin/README.md`).

**Groups at the same place in two frames.** The cli's static-sky frames share no group positions, so a feature about what a decision does to the *other* frames (`uiMultiChoiceOtherFrames`) cannot start from the processed sequence as it is. The step `the processed copy's frame <to> has the outlier groups of frame <from>` copies one frame's outlier folder over another's in the copy, so both hold real cli groups at identical pixels, which is what `groups(overlapping:)` matches on.

**The processed sequence** (`make-processed-fixture.sh`). The outlier-group features start from a sequence that has been processed: processing it inside each feature would take 100 s on the desktop and 12 minutes in the gui, so the cli does it once, selective, no horizon, a static camera, and the runners take a relocated copy. The script keeps it under `STAR_UI_FIXTURES` (default `.test-data/ui-processed`, which git ignores) in a directory named for the sequence and for the cli that made it, so a new cli makes a new one and a second feature of the same run finds the first's (about 180 MB, made in about 90 s once the cli is built). The cli is `STAR_CLI_PATH`, else `cli/.build/release/star`, and the runners ask the script to build it when it is missing (`STAR_CLI_BUILD=1`: `swift build -c release --package-path cli`, six minutes on this Mac). **A CI job that runs these features therefore needs a cli.** The `ui` shard of each of mac-gui and the three desktop legs in `gherkin.yml` has a step that runs when any of its features uses the step, and makes the fixture once, before the features: desktop-linux and desktop-windows build the release cli in a step of their own (`swift build -c release --package-path cli`, an `::error::` naming the leg if it cannot), and mac-gui and desktop-macos take the one `build-macos` built (if that fails the workflow is red, and the step says so if the binary is missing); in smoke mode the one `smoke-macos` job builds the release cli itself in its fixture step. Each step runs this script once and exports `STAR_CLI_PATH`, `STAR_UI_FIXTURES` and `STAR_CLI_BUILD=0` (and the `TEST_RUNNER_` twins for the gui, whose runner is sandboxed and cannot build anything) so that every feature's own call finds the same directory and its `READY`, and a missing cli is an error rather than a build inside the first feature. It is not cached: the fixture is about 180 MB a leg and its key would change with
nearly every push. The script prints the directory with `cygpath -m` where that exists (Git Bash), because the desktop runner's JVM copies from the printed path; whether the Windows leg works end to end is settled by a run, not by this note. One outlier group of the open frame is found by the id `outlier.first`, under `-StarUITestProbes YES` (gui) or `-Dstar.ui.probes` (desktop): the smallest box drawn on the frame, which is the one on top; clicking it is a click on the frame.

Not written yet, from §6.3: the snapshots and the other probes, and the rest of the outlier features (E2 to E6, L6 to L8, L10), and the fixture
`ui_small` (the in-repo `test_data/test_a7sii_10` stands in for it; the processed one is made by the cli, above).

## The parity gallery

The string- and id-level parity tests cannot see a drop zone that is a fraction of the other client's size. The `uiGallery*` features (`uiGalleryStart`,
`uiGalleryStartup`, `uiGalleryProcessing`, `uiGallerySequence`, `uiGalleryProcessed`, `uiGalleryMultiSelect`, `uiGalleryMultiChoice`, `uiGalleryPostRender`,
`uiGalleryWindows`, `uiGalleryPreferences`, `uiGalleryVideoImport`, `uiGalleryLocation`) visit each screen of both clients and save it with `I save a screenshot named
"<name>"`; `gherkin/ui/gallery.py` then lays the two folders side by side in one page. It is advisory: nothing compares pictures and no run fails on a difference.

* **Where.** `<dir>/<client>/<name>.png`, client `mac-gui` or `desktop`, `<dir>` being `STAR_GALLERY_DIR` (to xcodebuild as `TEST_RUNNER_STAR_GALLERY_DIR`), else `<repo>/.test-data/gallery/latest`.
  The gui's runner is sandboxed and on CI cannot write there (`Code=513`); when it cannot make that folder it saves into its container's tmp
  (`~/Library/Containers/com.star-guiUITests.xctrunner/Data/tmp/gallery/latest`), which the mac-gui job uploads as `gherkin-gui-shard-<shard>-gallery`.
  A run overwrites only the names it saves. The same name on both clients is the same screen; a name only one client saves is a gap in the page.
* **Size.** The desktop's test window is 1400 by 1100 pixels. The gui's is 1400 by 1100 points: XCUITest cannot size a window, so a feature that saves a screenshot launches the app with
  `-StarUITestWindowSize 1400x1100`, which `starApp.swift` applies to the main window (needs a display at least that tall). A gui PNG is Retina, twice the pixels; the page shows both at
  the same width and prints each file's own pixel size.
* **GPU merge is off.** A gallery feature can start a run (`uiGalleryProcessing`), and the GPU merge must not run on this Mac (CLAUDE.md), so both runners put `useGPUForMerge: false` in the scratch preferences.
* **Running.** One feature per Gradle run, as above, and one `xcodebuild` per gui feature (`-only-testing:starUITests/GeneratedFeatureUITests/testUiGalleryStartFeature`, with the display awake: `caffeinate -d -u`).
  The `uiGalleryProcessed`, `uiGalleryMultiSelect`, `uiGalleryMultiChoice` and `uiGalleryPostRender` features start from the processed sequence (below).
* **The page.** `gherkin/ui/gallery.sh [dir]` (that is `python3 gherkin/ui/gallery.py <dir>`) writes `<dir>/index.html`: a row per screen, gui left, desktop right.
* **Steps coverage.** `StepCoverageTests` (`gherkin/StarGherkin`) reads the three runners' dispatch tables and fails when a step a client's features use is not in its table, and when a client lacks the screenshot steps.
* A screen one client cannot reach in a feature is not faked: leave the step out on that side (or list the feature in `known-gaps.json` with the reason) and the page shows the gap.

## macOS-only check: the Dock icon brings the desktop's window back (M10)

A `@ui` feature cannot show this: the Compose test host has no AWT windows, so the window the Dock icon reopens does not exist there. `star-desktop/packaging/dock-reopen-check.sh`
runs the packaged app instead, on a Mac, and is not a feature: it is not generated, not in `known-gaps.json` and not in CI.

```
cd star-desktop
./gradlew createDistributable -Pstard=$PWD/../daemon/.build/debug/stard      # a packaged app: `./gradlew run` is a bare `java` with no bundle, which `open -a` cannot address
packaging/dock-reopen-check.sh build/compose/binaries/main/app [work-dir]
```

It starts `Star.app` with no sequence (its `HOME` is in the work dir, so your preferences are not touched), brings it forward as a launch from the Dock does, and prints one line per state:

| line | what it saw |
|---|---|
| `PASS 1/3` | the main window (layer 0, at least 200 by 200) is on screen and titled `Star`, the start screen's title |
| `PASS 2/3` | after a click on the window's red close button (what `onCloseRequest`, `AppViewModel.requestCloseWindow`, answers; there is no work in progress, so no "Close Anyway" question), the process is still running and has no window on screen |
| `PASS 3/3` | after `open -a Star.app` (what a Dock click sends: a reopen event, and the app is raised) the same process has its main window back, titled `Star`; if that brings nothing in 15 s the script tries a bare AppleScript `reopen` and says so |

Exit codes: `0` all three passed; `1` a state failed (`FAIL:` says which, and what was seen: whether the process is running, every on-screen window of it with its size, and the app's last output); `77` skipped,
with `SKIP: <why>` (not a Mac, no display or no GUI session on the console, no `Star.app` in the image, or System Events will not answer or cannot see the window, i.e. Automation or Accessibility is not granted to the terminal or runner).
A skip is not a pass: nothing was looked at. The guard is at the top of the script.

It does not tell the two listeners in `Main.kt` apart: `open -a` raises the app too, so `AppReopenedListener` (the Dock click) and `AppForegroundListener` (the app coming forward) could each have shown the window. The close is the
window's own button, not Cmd-W (that is the menu's Close, `requestCloseSession`). The start screen is known by its title only, and the check starts with no sequence open, so it does not show that a loaded sequence is unloaded by the close
(`MainWindowCloseTest` and `PendingWorkTest` hold the rule). It needs the packaged app to carry a `stard` and ffmpeg (`createDistributable` refuses otherwise), but the window does not depend on the engine.

**Running it somewhere else** needs a macOS runner with a logged-in desktop session (a display, and the user on the console: not ssh, not a headless VM), Automation and Accessibility granted to the shell or runner that runs it,
and the packaged app built first (`createDistributable`, with a built `stard`). System Events answers slowly under load (20 s a call seen here) and the app's
window can take a minute to appear in the accessibility tree, so the script waits up to 120 s for it and a run takes two to four minutes.
- Counts that come from the cli's own output are not pinned across platforms (each makes its own fixture); use `stops saying` for them.
