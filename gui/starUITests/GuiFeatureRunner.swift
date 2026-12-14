import Foundation
import StarGherkinKernel
import AppKit
import XCTest

/// Which way to scroll a lazy grid to build a cell that is not in the tree: towards the target's number from the cells that are built. The
/// grid builds only the cells in view, so the built numbers say where the view is; a target below them is up, a target above them down.
struct GridScrollPlan {
    enum Direction: Equatable { case up, down }

    /// The N of "grid.cell.N", or nil for any other identifier.
    static func cellNumber(_ identifier: String) -> Int? {
        let prefix = "grid.cell."
        guard identifier.hasPrefix(prefix) else { return nil }
        return Int(identifier.dropFirst(prefix.count))
    }

    /// The way to scroll for [target] given the identifiers of what is built; nil when [target] is not a grid cell. With no grid cell built
    /// (the grid is still coming up) there is nothing to go by and the answer is down.
    static func direction(towards target: String, built: [String]) -> Direction? {
        guard let wanted = cellNumber(target) else { return nil }
        guard let lowest = built.compactMap(cellNumber).min() else { return .down }
        return wanted < lowest ? .up : .down
    }
}

/// Runs a generated `Feature` against the real `Star.app` with XCUITest. The step vocabulary is
/// `StepAction`; every case has to appear in `methodMap` or the run fails naming what is implemented.
///
/// The app is opened on the sequence through its `-StarUITestOpenSequence <dir>` launch argument (the open
/// panel is the only other way in and cannot be driven), and every control a step touches carries an
/// accessibility identifier: `startup.*`, `prompt.pre.no` and `processing.progress`.
@MainActor
final class GuiFeatureRunner {
    struct RunnerError: Error, CustomStringConvertible {
        let description: String
        init(_ d: String) { description = d }
    }

    static let client = "mac-gui"

    let testCase: XCTestCase
    private let app = XCUIApplication()
    private let scratch: URL
    private var feature: Feature?
    private var sequenceCopy: URL?             // what the app was opened on: a sequence directory, or a video file
    private var sourceVideo: URL?
    private var inputFrames: URL?              // the frames Star processes (the decoded ones, for a video)
    private var completeFrames: Int?
    private var rendersVideo = false
    private var finishedReview = false
    private var pendingRightClick: String?     // the cell the last step right-clicked, until another click step
    private var pendingPostClick: (identifier: String, point: CGPoint?)?   // post-click probe, run only when a failure message is built
    private var lastCellClick = ""              // where the last click on a grid cell or the probe group landed, for the detail of a failed step
    /// What the step being run was given for its inline arguments (`I click "<id>"`).
    private var args: [String] = []
    private var settledOnce = false
    /// The video's frames are extracted while the run is going, not before it.
    private var backgroundImport = false

    // The setting steps, applied as the startup prompts when the sequence opens (the generator makes them precede the open step).
    private var horizon: Bool?
    private var moving: Bool?
    private var clean: String?                 // auto | selective | autoSelective, the validator's spelling

    /// The scratch is outside the runner's container (`ScratchLocation`): the unsandboxed app under test reads and writes it, and touching another
    /// app's container raises the macOS "access data from other apps" prompt.
    init(testCase: XCTestCase) throws {
        self.testCase = testCase
        let scratch = try ScratchLocation.make()
        try ScratchLocation.createRoot(scratch.deletingLastPathComponent())
        self.scratch = scratch
    }

    // MARK: dispatch table

    static let methodMap: [StepAction: (GuiFeatureRunner) throws -> Void] = [
        .horizonYes: { $0.horizon = true },
        .horizonNo: { $0.horizon = false },
        .cameraStatic: { $0.moving = false },
        .cameraMoving: { $0.moving = true },
        .cleanAuto: { $0.clean = "auto" },
        .cleanSelective: { $0.clean = "selective" },
        .cleanAutoSelective: { $0.clean = "autoSelective" },
        .openSequence: { try $0.openSequence() },
        .importVideo: { try $0.importVideo() },
        .importVideoBackground: { try $0.importVideo(inBackground: true) },
        .processEveryFrame: { try $0.processEveryFrame() },
        .renderOutputVideo: { try $0.renderOutputVideoStep() },
        .usedRequestedSettings: { try $0.usedRequestedSettings() },
        .everyFrameOutput: { try $0.everyFrameOutput() },
        .outputKeepsFormat: { try $0.outputKeepsFormat() },
        .processedAuto: { try $0.processedIn("auto") },
        .processedSelective: { try $0.processedIn("selective") },
        .processedAutoSelective: { try $0.processedIn("autoSelective") },
        .outputVideoMatches: { try $0.outputVideoMatches() },
        .noProblems: { try $0.noProblems() },
        .airplanesRemoved: { try $0.trailsRemoved(trailClass: "airplane") },
        .satellitesRemoved: { try $0.trailsRemoved(trailClass: "satellite") },
        .starsPreserved: { try $0.starsPreserved() },
        .nothingElseChanged: { try $0.nothingElseChanged() },
        // the @ui vocabulary
        .copySequence: { try $0.copySequenceStep() },
        .openCopied: { try $0.openCopiedSequence() },
        .openCopiedNoQuestions: { try $0.openCopiedSequence(askingTheStartupQuestions: false) },
        .clickId: { try $0.clickId($0.args[0]) },
        .commandClickId: { try $0.clickId($0.args[0], how: .command) },
        .shiftClickId: { try $0.clickId($0.args[0], how: .shift) },
        .rightClickId: { try $0.clickId($0.args[0], how: .right) },
        .processingFinishes: { try $0.waitForProcessingToFinish() },
        .processingStops: { try $0.waitForProcessingToStop() },
        .pressKey: { try $0.press($0.args[0]) },
        .idShown: { try $0.expectShown($0.args[0], shown: true) },
        .idShownAtEnd: { try $0.expectShownAtEndOfProcessing($0.args[0]) },
        .idNotShown: { try $0.expectShown($0.args[0], shown: false) },
        .idAbove: { try $0.expectAbove($0.args[0], above: $0.args[1]) },
        .idSelected: { try $0.expectSelected($0.args[0], selected: true) },
        .idNotSelected: { try $0.expectSelected($0.args[0], selected: false) },
        .idOn: { try $0.expectOn($0.args[0], on: true) },
        .idOff: { try $0.expectOn($0.args[0], on: false) },
        .idReads: { try $0.expectReads($0.args[0], key: $0.args[1]) },
        .idSays: { try $0.expectSays($0.args[0], text: $0.args[1]) },
        .typeInto: { try $0.typeInto($0.args[0], into: $0.args[1]) },
        .idHolds: { try $0.expectHolds($0.args[0], number: Int($0.args[1]) ?? -1) },
        .idEnabled: { try $0.expectEnabled($0.args[0], enabled: true) },
        .idDisabled: { try $0.expectEnabled($0.args[0], enabled: false) },
        .renderedVideoFrames: { try $0.renderedVideoHasEveryFrame(framesPerSecond: Int($0.args[0]) ?? -1) },
        .noVideoLeft: { try $0.noVideoLeft() },
        .slowEncoder: { try $0.slowEncoder() },
        .slowFrames: { try $0.slowFrames() },
        .plantGroups: { try $0.plantGroups(to: Int($0.args[0]) ?? -1, from: Int($0.args[1]) ?? -1) },
        .holdRun: { try $0.holdRun() },
        .releaseRun: { try $0.releaseRun() },
        .idFocused: { try $0.expectFocus($0.args[0], focused: true) },
        .idNotFocused: { try $0.expectFocus($0.args[0], focused: false) },
        .languageIs: { _ in },   // read by `language` when the app is launched
        .appNoSequence: { try $0.launch(arguments: []) },
        .prefsRecents: { try $0.seedRecents(Int($0.args[0]) ?? 0) },
        .prefsListRecents: { try $0.expectRecents(Int($0.args[0]) ?? -1) },
        .prefsFixture: { try $0.seedPreferences(fixture: $0.args[0]) },
        .prefsUnchanged: { try $0.expectPreferencesUnchanged(fixture: $0.args[0]) },
        .prefsHasKey: { try $0.expectPreferencesKey($0.args[0]) },
        .prefsKeepsCopy: { try $0.expectUndecodableCopy(fixture: $0.args[0]) },
        .menuChoose: { try $0.chooseMenuCommand($0.args[0]) },
        .menuEnabled: { try $0.expectMenuCommand($0.args[0], enabled: true) },
        .menuDisabled: { try $0.expectMenuCommand($0.args[0], enabled: false) },
        .menuThere: { try $0.expectMenu($0.args[0], there: true) },
        .menuNotThere: { try $0.expectMenu($0.args[0], there: false) },
        .dragAround: { try $0.drag(around: $0.args[0]) },
        .clickLabel: { try $0.click(label: $0.args[0]) },
        .wait: { try $0.wait(seconds: Int($0.args[0]) ?? 0) },
        .largeWindow: { try $0.makeWindowLarge() },
        .idStillSays: { try $0.expectStillSays($0.args[0], text: $0.args[1]) },
        .idStopsSaying: { try $0.expectStopsSaying($0.args[0], text: $0.args[1]) },
        .noteSays: { try $0.noteSays($0.args[0]) },
        .idSaysOneFewerThanNoted: { try $0.expectSaysOneFewer($0.args[0]) },
        .idStopsSayingNoted: { try $0.expectStopsSayingNoted($0.args[0]) },
        .idSaysSomethingWith: { try $0.expectSaysSomethingWith($0.args[0], text: $0.args[1]) },
        .processedCopy: { try $0.makeProcessedCopy() },
        .plantRunMarker: { try $0.plantRunMarker() },
        .openProcessed: { try $0.openProcessedCopy() },
        .confirmCloseIfAsked: { try $0.confirmClosingIfAsked() },
        .windowOpen: { try $0.expectWindow($0.args[0], open: true) },
        .windowNotOpen: { try $0.expectWindow($0.args[0], open: false) },
        .windowTitled: { try $0.expectWindowTitled($0.args[0], title: $0.args[1]) },
        .openPreferences: { try $0.openPreferences() },
        .openLocationQuestion: { try $0.openCopiedSequenceAtItsLocationQuestion() },
        .openVideoImport: { try $0.openVideoAtItsImportDialog() },
        .startLongVideoImport: { try $0.startLongVideoImport() },
        .videoFramesExtracting: { try $0.expectVideoFramesBeingExtracted() },
        .videoFramesGone: { try $0.expectVideoFramesGone() },
        .chooserAnswersProcessed: { try $0.chooserAnswersWithProcessedCopy() },
        .openVideoHeld: { try $0.openVideoWithExtractionHeld() },
        .releaseExtraction: { try $0.releaseExtraction() },
        .paintBand: { try $0.paintBand(across: $0.args[0]) },
        .saveScreenshot: { try $0.saveScreenshot(named: $0.args[0]) },
        .saveWindowScreenshot: { try $0.saveScreenshot(named: $0.args[1], ofWindow: $0.args[0]) },
    ]

    func run(_ feature: Feature) throws {
        guard !feature.steps.isEmpty else { throw RunnerError("feature \"\(feature.name)\" has no steps: refusing to pass vacuously") }
        testCase.continueAfterFailure = false
        self.feature = feature
        // The pre-processing prompt asks whether to render afterwards, which is where this client chooses it.
        rendersVideo = feature.steps.contains { $0.action == .renderOutputVideo }
        defer {
            saveArtifacts(of: feature)
            if app.state != .notRunning { app.terminate() }
            try? FileManager.default.removeItem(at: scratch)
        }
        // A @ui feature that fails where gherkin/ui/known-gaps.json says it does passes, and says so; one that passes there fails until the
        // entry is removed (the parity backlog is that file, and it only shrinks).
        let gap = feature.tags.contains("@ui") ? Self.knownGap(feature.id) : nil
        do {
            for step in feature.steps {
                guard let method = Self.methodMap[step.action] else {
                    throw RunnerError("no method for step \"\(step.description)\". Implemented steps:\n"
                                      + Self.methodMap.keys.map { "  \($0.rawValue)" }.sorted().joined(separator: "\n"))
                }
                args = step.args
                try XCTContext.runActivity(named: step.description) { _ in
                    do { try method(self) } catch {
                        // said here as well: the cleanup that follows can raise issues of its own and bury this one
                        print("STEP FAILED: \(step.description): \(error)")
                        // and in the thrown error, so the failure line names the step and not only the app's debugDescription
                        throw RunnerError("step \"\(step.description)\" failed: \(error)")
                    }
                }
            }
        } catch {
            if let gap {
                print("KNOWN GAP \(feature.id) on \(Self.client): \(gap)\n  it failed with: \(error)")
                return
            }
            throw error
        }
        if let gap {
            throw RunnerError("\(feature.id) passes on \(Self.client), and gherkin/ui/known-gaps.json still lists it as a gap (\(gap)): remove the entry")
        }
    }

    /// Why `feature` is a known gap of this client, from gherkin/ui/known-gaps.json; nil when it is not one.
    static func knownGap(_ feature: String) -> String? {
        let url = repoRoot.appendingPathComponent("gherkin/ui/known-gaps.json")
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let gaps = object["gaps"] as? [String: Any],
              let entry = gaps[feature] as? [String: String] else { return nil }
        return entry[client]
    }

    // MARK: placeholders

    private func param(_ name: String) throws -> String {
        // xcodebuild forwards TEST_RUNNER_STAR_GHERKIN_<NAME> to the runner as STAR_GHERKIN_<NAME>.
        guard let v = Params.resolve(name, client: Self.client, feature: feature?.id, environment: ProcessInfo.processInfo.environment) else {
            throw RunnerError("no value for {\(name)}")
        }
        return v
    }

    /// The repository root, from this file's own path: gui/starUITests/GuiFeatureRunner.swift.
    static let repoRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    // MARK: element lookup

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func tap(_ identifier: String, timeout: TimeInterval = 120) throws {
        let e = element(identifier)
        guard e.waitForExistence(timeout: timeout) else {
            throw RunnerError("\(identifier) did not appear within \(Int(timeout))s\n\(app.debugDescription)")
        }
        e.click()
    }

    /// Drags a small box around the element: from a point up and to the left of its centre to one down and to the right, held a moment first so
    /// that it is a drag and not a click. What is under the pointer gets it: the frame's canvas, for a group's probe.
    private func drag(around identifier: String, timeout: TimeInterval = 120) throws {
        let e = element(identifier)
        guard e.waitForExistence(timeout: timeout) else {
            throw RunnerError("\(identifier) did not appear within \(Int(timeout))s\n\(app.debugDescription)")
        }
        let centre = e.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let probe = identifier == "outlier.first"
        pendingPostClick = nil
        if probe { lastCellClick = describeProbeClick(e, identifier) }
        let dragPoint = probe && e.exists ? CGPoint(x: e.frame.midX, y: e.frame.midY) : nil
        centre.withOffset(CGVector(dx: -40, dy: -40)).press(forDuration: 0.2, thenDragTo: centre.withOffset(CGVector(dx: 40, dy: 40)), withVelocity: .slow, thenHoldForDuration: 0.2)
        if probe { pendingPostClick = (identifier, dragPoint) }
    }

    /// Clicks the control that shows the catalogue's text for [key]: the one in the sheet when a sheet is up (what is behind it is still in the
    /// tree), else the last one drawn. For the choices of a stock picker, whose rows carry no identifiers of their own.
    private func click(label key: String, timeout: TimeInterval = 20) throws {
        let text = try english(key)
        let predicate = NSPredicate(format: "label == %@ OR title == %@", text, text)
        let types: [XCUIElement.ElementType] = [.radioButton, .button, .checkBox, .menuItem, .staticText]
        func look() -> XCUIElement? {
            // An alert is modal, so a matching button on it is the only valid target. It must come before the sheet sweep: the settings sheet
            // holds a radio button called "No" (UseCannyEdgeDetectionForHorizon) that the radioButton-first order would pick over the Update
            // alert's No, leaving the alert unanswered (run 42976394931 ended with `action-button-2` "No" / `action-button-1` "Yes" unclicked).
            // SwiftUI's .alert buttons carry the identifiers `action-button-<n>` on macos-15.
            let alertButtons = self.app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'action-button-'"))
                .matching(predicate)
            if alertButtons.count > 0 { return alertButtons.element(boundBy: alertButtons.count - 1) }
            let scopes: [XCUIElement] = self.app.sheets.firstMatch.exists ? [self.app.sheets.firstMatch] : [self.app.windows.firstMatch]
            for scope in scopes {
                for type in types {
                    let matches = scope.descendants(matching: type).matching(predicate)
                    if matches.count > 0 { return matches.element(boundBy: matches.count - 1) }
                }
            }
            // a context menu belongs to no window
            let items = self.app.menuItems.matching(predicate)
            if items.count > 0 { return items.element(boundBy: items.count - 1) }
            return nil
        }
        // after a right-click the menu may not have opened (or a redraw closed it): look for a third of the time, and right-click again
        // before looking once more, up to three attempts
        let attempts = pendingRightClick == nil ? 1 : 3
        var found: XCUIElement?
        for attempt in 1...attempts {
            let last = attempt == attempts
            do {
                try waitFor("a control labelled \"\(text)\"", timeout: last ? timeout : 8, detail: { self.menuItemsDescription() + self.rightClickDescription() }) {
                    found = look()
                    return found != nil
                }
                break
            } catch {
                if last { throw error }
                try repeatPendingRightClick()
            }
        }
        pendingRightClick = nil
        found?.click()
    }

    /// What a failed wait for a label prints: the window's frame and the label of every menu item on screen (a context menu belongs to no window).
    private func menuItemsDescription() -> String {
        let window = app.windows.firstMatch
        let items = app.menuItems.allElementsBoundByIndex.prefix(60).map { "\($0.exists ? $0.label : "?")" }
        return "\nwindow \(window.exists ? "\(window.frame)" : "none"); menu items: \(items)"
    }

    /// Zooms the main window to what the screen allows: the grid in the window the app opens at (900 by 450 points) is one cell tall, with the
    /// rest below the fold of a lazy list, where a cell that has not been built cannot be clicked.
    private func makeWindowLarge() throws {
        // the Window menu's Zoom (the window shows no title bar buttons of its own to a test)
        let windowMenu = app.menuBars.menuBarItems[try english("ui.window")]
        guard windowMenu.waitForExistence(timeout: 30) else { throw RunnerError("there is no Window menu\n\(app.debugDescription)") }
        windowMenu.click()
        let zoom = app.menuBars.menuItems["Zoom"]
        guard zoom.waitForExistence(timeout: 10) else { throw RunnerError("the Window menu has no Zoom\n\(app.debugDescription)") }
        zoom.click()
        // the window takes a moment to arrive at its size
        var size = app.windows.firstMatch.frame.size
        var steady = 0
        while steady < 3 {
            _ = XCTWaiter.wait(for: [XCTestExpectation(description: "settle")], timeout: 0.5)
            let now = app.windows.firstMatch.frame.size
            steady = now == size ? steady + 1 : 0
            size = now
        }
    }

    /// Does nothing for [seconds], the app running. For what only shows after a timer in the app has gone off (a frame saved ten seconds after an
    /// edit), which no condition can wait for: the feature says how long and then looks.
    private func wait(seconds: Int) throws {
        let end = Date().addingTimeInterval(TimeInterval(seconds))
        try waitFor("\(seconds) seconds to pass", timeout: TimeInterval(seconds) + 10) { Date() >= end }
    }

    /// Clicks the element; if it exists but cannot be hit (on a small display the sheet's lower buttons can sit below the
    /// screen's edge, as on hosted runners), presses Return instead, which is that button's default action.
    private func activateDefault(_ identifier: String, timeout: TimeInterval = 120) throws {
        let e = element(identifier)
        guard e.waitForExistence(timeout: timeout) else {
            throw RunnerError("\(identifier) did not appear within \(Int(timeout))s\n\(app.debugDescription)")
        }
        if e.isHittable { e.click() } else { app.typeKey(.return, modifierFlags: []) }
    }

    /// The longest a processing wait may sit on one progress state before it fails (the desktop runner's STALL_LIMIT_MS).
    private let stallLimit: TimeInterval = 10 * 60

    /// Fails a processing wait whose progress state has stopped changing. One per wait: it times from when it is made, every change of the
    /// state (the progress node appearing included) restarts the time, and `observe` throws once the state has sat for `stallLimit`.
    private struct ProgressStall {
        let limit: TimeInterval
        private var state: String?
        private var changedAt = Date()
        init(limit: TimeInterval) { self.limit = limit }

        mutating func observe(_ current: String?) throws {
            if let current, current != state { state = current; changedAt = Date(); return }
            let stuck = Date().timeIntervalSince(changedAt)
            if stuck >= limit {
                throw RunnerError("processing made no progress for \(Int(stuck / 60)) min, stuck at \(state ?? "(no progress line)")")
            }
        }
    }

    /// Polls `condition` until it holds. Real-time waits only, never a fixed sleep.
    /// `interval`: a busy app (the horizon overlays, previews) can take longer than XCUITest's snapshot timeout to answer, which fails the
    /// test outright, so the long waits poll slowly.
    private func waitFor(_ what: String, timeout: TimeInterval, interval: TimeInterval = 1, detail: () -> String = { "" }, _ condition: () throws -> Bool) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !(try condition()) {
            if Date() > deadline { throw RunnerError("timed out after \(Int(timeout))s waiting for \(what) \(detail())") }
            _ = XCTWaiter.wait(for: [XCTestExpectation(description: "poll")], timeout: interval)
        }
    }

    /// The test-data cache, by the fetch tool's rule. Under xcodebuild it arrives as `TEST_RUNNER_STAR_TEST_DATA` (prefix stripped);
    /// otherwise `<repoRoot>/.test-data`.
    private func dataCache() -> URL {
        if let c = ProcessInfo.processInfo.environment["STAR_TEST_DATA"], !c.isEmpty { return URL(fileURLWithPath: c) }
        return Self.repoRoot.appendingPathComponent(".test-data")
    }

    // MARK: steps

    private func requireSettings() throws -> (horizon: Bool, moving: Bool, clean: String) {
        guard let h = horizon, let m = moving, let c = clean else {
            throw RunnerError("horizon, camera and clean method steps must all come before the open or import step")
        }
        return (h, m, c)
    }

    /// Launches the app with a fresh run-marker directory: a marker left by an earlier launch would raise the
    /// "previous run crashed" critical alert over the window.
    private func launch(arguments: [String]) throws {
        let markers = scratch.appendingPathComponent("run-markers")
        try FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
        app.launchEnvironment["STAR_RUN_MARKER_DIR"] = markers.path
        // a @ui feature may compare what the app says with the English catalogue
        if feature?.tags.contains("@ui") == true { app.launchEnvironment["STAR_LANG"] = language }
        if let floor = ProcessInfo.processInfo.environment["STAR_SYSTEM_FLOOR_MB"], !floor.isEmpty {
            app.launchEnvironment["STAR_SYSTEM_FLOOR_MB"] = floor
        }
        // The app keeps its preferences in $HOME/.star.userprefs.json. A test must neither read nor write the real one: a "don't ask me
        // again" answered on this machine once skipped the render prompt and with it the video the feature asked for.
        let home = scratch.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        app.launchEnvironment["HOME"] = home.path
        if savesScreenshots || startsRunsFromTheProcessedCopy || feature?.id == "uiRestartNow" { try keepGPUMergeOff() }
        // Ignore the windows the last run of the app left open (macOS restores them): a feature starts from the app as it opens, not from where an earlier one quit.
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"] + arguments
        // No "new release" sheet from the GitHub check: over the start screen it blocks the Preferences sheet and any other step (`ViewModel.uiTestNoReleaseCheck`).
        app.launchArguments += ["-StarUITestNoReleaseCheck", "YES"]
        // File ▸ Open's open panel cannot be driven: when the feature says what it answers with, the app is told (`ViewModel.uiTestChosenPath`).
        if let chosen = chosenPath { app.launchArguments += ["-StarUITestChoosePath", chosen] }
        // The parity gallery's window is 1400 by 1100 points, as the desktop client's test window is: XCUITest cannot size a window, so the app does (`ViewModel.uiTestWindowSize`).
        if savesScreenshots {
            app.launchArguments += ["-StarUITestWindowSize", "\(Self.galleryWindowSize)"]
        }
        app.launch()
    }

    // MARK: the @ui steps

    /// A fresh copy of the sequence, as `openSequence` makes one: star derives its temp and output paths from the input directory's name.
    private func copySequenceStep() throws {
        let given = try param("sequence")
        let source = try TestData.resolve(given, cache: dataCache())
            ?? (given.hasPrefix("/") ? URL(fileURLWithPath: given) : Self.repoRoot.appendingPathComponent(given))
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDir), isDir.boolValue else {
            throw RunnerError("sequence directory not found: \(source.path)")
        }
        let copy = scratch.appendingPathComponent(source.lastPathComponent)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: copy)
        sequenceCopy = copy
        inputFrames = copy
    }

    /// Opens the copy as the open panel would, and stops there: the startup questions are the feature's to answer.
    private func openCopiedSequence(askingTheStartupQuestions: Bool = true) throws {
        guard let copy = sequenceCopy else { throw RunnerError("\"a fresh copy of the sequence\" has not run") }
        // the probes also turn on the app's trace (`UITestTrace`), which a failed step reports
        try launch(arguments: ["-StarUITestOpenSequence", copy.path, "-StarUITestProbes", "YES"]
                   + (askingTheStartupQuestions ? [] : ["-StarUITestSkipStartupQuestions", "YES"]))
        if !askingTheStartupQuestions {
            // Without the questions the next step is a menu command; chosen while the sequence is still loading, it opened nothing
            // (uiGalleryWindows, CI run 43912477865: the outlier window never came). Land on the sequence screen first.
            try waitFor("the sequence screen", timeout: 120, detail: { self.app.debugDescription }) { self.element("frame.number").exists }
        }
    }

    /// Clicks the control once it can be hit: a control that is there for a moment while a screen is still being put up (the startup questions
    /// come up over the loading view) is not one to click, and a click on one that has gone fails the whole test.
    private enum Click { case plain, command, shift, right }

    /// What a failed wait for a click target prints before the tree: whether the element is there, how big it is on screen, whether it can be
    /// hit and what display it is on. (A group that was 0.9 x 0.3 pt was there for the whole wait and never hittable; the tree alone did not say.)
    private func whyNotClickable(_ e: XCUIElement, _ identifier: String) -> String {
        let window = app.windows.firstMatch
        let scale = NSScreen.main.map { "\($0.backingScaleFactor)" } ?? "unknown"
        // a frame read on an element that is not in the tree raises XCTest's snapshot error and hides the runner's own message
        let there = e.exists
        // the elements whose frame holds the target's centre (the smallest first) name whatever covers it
        var covering = "n/a"
        if there {
            let point = CGPoint(x: e.frame.midX, y: e.frame.midY)
            let hits = app.descendants(matching: .any).allElementsBoundByIndex.prefix(120).compactMap { el -> (CGFloat, String)? in
                guard el.exists else { return nil }
                let f = el.frame
                guard f.contains(point) else { return nil }
                return (f.width * f.height, "\(el.elementType.rawValue) id '\(el.identifier)' \(f)")
            }.sorted { $0.0 < $1.0 }.prefix(6).map { $0.1 }
            covering = "\(hits)"
        }
        return "\n\(identifier): exists \(there), hittable \(there && e.isHittable), frame \(there ? "\(e.frame)" : "none"), elements at its centre \(covering), window \(window.exists ? "\(window.frame)" : "none"), backingScaleFactor \(scale), screen \(NSScreen.main?.frame ?? .zero)\n\(app.debugDescription)"
    }

    private func clickId(_ identifier: String, how: Click = .plain) throws {
        let e = element(identifier)
        var scroller = Scroller()
        var centreSteps = 0
        let isCell = identifier.hasPrefix("grid.cell.")
        // a grid cell may have to be scrolled to a row at a time, each step taking the app seconds to settle
        let timeout: TimeInterval = isCell ? 120 : 60
        try waitFor("\(identifier) to be clickable", timeout: timeout, detail: { self.whyNotClickable(e, identifier) }) {
            // a cell scrolled into being or into reach is at the grid's edge (uiReprocessNonContiguous: cell 1 hittable 11 pt below the top of the
            // grid, "centred false after 0 steps", and the click on it did not move the frame): look again, so the centring below gets its turn
            if e.exists && !e.isHittable { self.scroll(towards: e, identifier, &scroller); if isCell { return false } }
            else if !e.exists && isCell { self.scrollGridToBuild(towards: identifier); return false }
            else if e.exists && isCell && centreSteps < 6 && !self.isCentredInGrid(e) {
                // best effort: a cell at either end of the grid cannot be brought to the middle
                centreSteps += 1
                self.scroll(towards: e, identifier, &scroller)
                return false
            }
            return e.exists && e.isHittable
        }
        // ...and one that is still moving into place takes a click that is lost: wait until its frame has stopped changing
        var frame = e.frame
        var steady = 0
        while steady < 2 {
            _ = XCTWaiter.wait(for: [XCTestExpectation(description: "settle")], timeout: 0.4)
            let now = e.frame
            steady = now == frame ? steady + 1 : 0
            frame = now
        }
        pendingRightClick = how == .right ? identifier : nil
        pendingPostClick = nil
        if identifier == "outlier.first" { lastCellClick = describeProbeClick(e, identifier) }
        if isCell { lastCellClick = describeCellClick(e, identifier, how: how, centreSteps: centreSteps) }
        let clickPoint = e.exists ? CGPoint(x: e.frame.midX, y: e.frame.midY) : nil
        defer { if identifier == "outlier.first" { pendingPostClick = (identifier, clickPoint) } }
        switch how {
        case .plain: e.click()
        case .command: XCUIElement.perform(withKeyModifiers: .command) { e.click() }
        case .shift: XCUIElement.perform(withKeyModifiers: .shift) { e.click() }
        case .right: e.rightClick()
        }
        // a cell holds its single tap back for the double-click interval, and only a selected cell has a context menu to open: let the
        // selection land before the next step clicks again
        if isCell && how != .right { _ = XCTWaiter.wait(for: [XCTestExpectation(description: "tap settles")], timeout: 1) }
    }

    /// Where a click on the probe group is about to land: its frame, whether it is hittable, the window's frame and the status counts.
    private func describeProbeClick(_ e: XCUIElement, _ identifier: String) -> String {
        let window = app.windows.firstMatch
        let counts = ["status.keep", "status.remove"].map { id -> String in
            let s = element(id)
            return "\(id)=\(s.exists ? s.label : "none")"
        }
        return "\nlast click: \(identifier), frame \(e.exists ? "\(e.frame)" : "none"), hittable \(e.exists && e.isHittable), window \(window.exists ? "\(window.frame)" : "none"), status \(counts)"
    }

    /// What a click on the probe group left: the status counts afterwards, how many `outlier.first` elements there are, and the elements whose
    /// frame holds the click point (the smallest first), which names whatever covers the group.
    /// The last click's description, with the post-click probe (slow: it walks the accessibility tree) run now, on failure only.
    private func lastClickDetail() -> String {
        var s = lastCellClick
        if let p = pendingPostClick { s += describePostClick(p.identifier, at: p.point) }
        return s
    }

    private func describePostClick(_ identifier: String, at point: CGPoint?) -> String {
        _ = XCTWaiter.wait(for: [XCTestExpectation(description: "click lands")], timeout: 1)
        let counts = ["status.keep", "status.remove"].map { id -> String in
            let s = element(id)
            return "\(id)=\(s.exists ? s.label : "none")"
        }
        var covering = "n/a"
        if let point {
            let hits = app.descendants(matching: .any).allElementsBoundByIndex.prefix(120).compactMap { el -> (CGFloat, String)? in
                guard el.exists else { return nil }
                let f = el.frame
                guard f.contains(point) else { return nil }
                return (f.width * f.height, "\(el.elementType.rawValue) id '\(el.identifier)' \(f)")
            }.sorted { $0.0 < $1.0 }.prefix(6).map { $0.1 }
            covering = "\(hits)"
        }
        let keep = element("status.keep")
        let raw = keep.exists ? "label '\(keep.label)' value '\(keep.value as? String ?? "nil")' title '\(keep.title)'" : "none"
        return "\nafter click: status.keep raw \(raw), status \(counts), outlier.first elements \(app.descendants(matching: .any).matching(identifier: identifier).count), elements at the click point \(covering)"
    }

    /// What the app says it did and what is on screen, for a failed step: ONE line starting `ui state: `, on lines of its own, which
    /// `gherkin/summarize-xctest-failures.sh` carries into the ticket and cuts at 600 characters, so the app's trace (`UITestTrace`, newest
    /// first) comes first. Only a failure builds it. A value is read only from an element that exists: reading a missing one records a
    /// failure of its own.
    private func uiState() -> String {
        let file = scratch.appendingPathComponent("home/star-ui-trace.log")
        let entries = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n")
        let trace = entries.isEmpty ? "(none)" : String(entries.suffix(8).reversed().joined(separator: "; ").prefix(360))
        let windows = app.windows.allElementsBoundByIndex.prefix(4).map { $0.exists ? $0.title : "?" }
        let status = ["status.keep", "status.remove"].map { id -> String in
            let e = element(id)
            guard e.exists else { return "\(id) absent" }
            let value = (e.value as? String) ?? ""
            return "\(id) '\(value.isEmpty ? e.label : value)'"
        }
        let painter = ["canvas", "computing", "band", "sky", "reset"].map { "\($0) \(element("painter.\($0)").exists)" }
        let line = "trace (newest first): \(trace) | windows \(windows), sheets \(app.sheets.count) | \(status.joined(separator: ", "))"
            + " | painter \(painter.joined(separator: ", "))"
        return "\nui state: \(line.replacingOccurrences(of: "\n", with: " "))\n"
    }

    /// Where a click on a grid cell is about to land: the element's frame (a cell's identifier is on a small text at its top-left, not the whole
    /// cell), the grid's scroll view and whether the cell had been brought to the middle, for a `says` wait that the click did not satisfy.
    private func describeCellClick(_ e: XCUIElement, _ identifier: String, how: Click, centreSteps: Int) -> String {
        let holder = app.scrollViews.containing(NSPredicate(format: "identifier BEGINSWITH %@", "grid.cell.")).firstMatch
        let grid = holder.exists ? "\(holder.frame)" : "none"
        return "\nlast cell click: \(how) on \(identifier), element frame \(e.exists ? "\(e.frame)" : "none"), grid scroll view \(grid), centred \(isCentredInGrid(e)) after \(centreSteps) steps"
    }

    /// Right-clicks the cell of the last right-click step again, scrolling to it if need be: for a menu that did not open, or was closed by a
    /// redraw of the app, before the label the step is waiting for was found.
    private func repeatPendingRightClick() throws {
        guard let identifier = pendingRightClick else { return }
        try clickId(identifier, how: .right)
    }

    /// What a failed wait for a menu item prints on top of the menu items: whether a non-empty context menu is open, and the cell that was
    /// right-clicked (its frame and whether it can be hit), so the next failure says whether the menu or the click is at fault.
    private func rightClickDescription() -> String {
        guard let identifier = pendingRightClick else { return "" }
        let cell = element(identifier)
        let there = cell.exists
        // the menu bar's menus are in app.menus too (the 36, 45, 5, 14 and 4 items of a failure were those), so say how many there are and print
        // the frame and the item titles of each, a context menu being the one whose frame is not in the menu bar
        let barMenus = app.menuBars.descendants(matching: .menu).count
        let menus = app.menus.allElementsBoundByIndex.prefix(12).map { menu -> String in
            guard menu.exists else { return "gone" }
            let titles = menu.menuItems.allElementsBoundByIndex.prefix(8).map { $0.exists ? ($0.title.isEmpty ? $0.label : $0.title) : "?" }
            return "\(menu.menuItems.count) items at \(menu.frame) \(titles)"
        }
        // an element's isSelected is false for a grid cell whatever the selection is (it carries no selected trait): not evidence of one
        return "\nright-clicked \(identifier): exists \(there), hittable \(there && cell.isHittable), frame \(there ? "\(cell.frame)" : "none"), selected \(there && cell.isSelected) (a cell never reports it); menu bar menus \(barMenus); menus open: \(menus)"
    }

    /// Waits for the run that has begun to end: the progress line says "<complete>/<total>/idle" with every frame complete, once it has said
    /// "running" (a run that has not begun reads the same, so the feature first sees the processing screen come up). The line is in the left panel
    /// of the edit and scrub screens, so the feature looks away from the processing screen (Preview) and to one of them first.
    private func waitForProcessingToFinish() throws {
        let progress = element("processing.progress")
        var sawRunning = false
        var last = "(none)"
        var stall = ProgressStall(limit: stallLimit)
        try waitFor("processing to finish", timeout: 20 * 60, interval: 3, detail: { "(last progress: \(last))" }) {
            try stall.observe(progress.exists ? progress.label : nil)
            guard progress.exists else { return false }
            let state = progress.label
            last = state
            let parts = state.split(separator: "/").map(String.init)
            guard parts.count == 3, let complete = Int(parts[0]), let total = Int(parts[1]) else { return false }
            if parts[2] == "running" { sawRunning = true }
            return sawRunning && parts[2] == "idle" && total > 0 && complete == total
        }
    }

    /// Waits for the element to come up while the run goes on: for the post-render prompt, which covers the progress line the moment the run ends,
    /// so the end cannot be read from it. Bounded by progress as the wait for processing to finish is: the progress line and the processing
    /// modal's overall and headline text are watched for change, and a run whose every one of them sits still for the stall limit fails.
    private func expectShownAtEndOfProcessing(_ identifier: String) throws {
        let target = element(identifier)
        let progress = element("processing.progress")
        let overall = element("processing.overall")
        let headline = element("processing.headline")
        var last = "(none)"
        var stall = ProgressStall(limit: stallLimit)
        try waitFor("\(identifier) at the end of processing", timeout: 20 * 60, interval: 3, detail: { "(last progress: \(last))" }) {
            if target.exists { return true }
            let text = { (e: XCUIElement) -> String in e.exists ? e.label : "(not shown)" }
            last = "progress \(text(progress)), overall \(text(overall)), headline \(text(headline))"
            try stall.observe(last)
            return false
        }
    }

    /// Waits for the run to be idle, whether or not every frame is complete (a run that another start put an end to leaves the frames it cleared
    /// unfinished). Idle has to be read twice, a poll apart, so the moment between a run being stopped and the next one starting is not taken
    /// for the end; the line is only in the left panel of the edit and scrub screens.
    private func waitForProcessingToStop() throws {
        let progress = element("processing.progress")
        var idleLooks = 0
        var last = "(none)"
        try waitFor("processing to stop", timeout: 20 * 60, interval: 3, detail: { "(last progress: \(last))" }) {
            guard progress.exists else { idleLooks = 0; return false }
            last = progress.label
            let parts = last.split(separator: "/").map(String.init)
            guard parts.count == 3, parts[2] == "idle" else { idleLooks = 0; return false }
            idleLooks += 1
            return idleLooks >= 2
        }
    }

    /// How a scroll towards a control has gone so far: which way a positive distance scrolls (found out by whether the last step got closer).
    private struct Scroller { var direction: CGFloat = 1; var lastGap: CGFloat? }

    /// One step of scrolling the scroll view that holds the element, by how far it is from the middle of the view, for a control below (or above)
    /// the fold of a panel in a small window; each step takes the app seconds to settle, so it is not taken in small ones.
    private func scroll(towards element: XCUIElement, _ identifier: String, _ scroller: inout Scroller) {
        let holder = app.scrollViews.containing(NSPredicate(format: "identifier == %@", identifier)).firstMatch
        // a scroll view with no hit point yet (the screen is still settling after a screenshot or a click) makes XCTest fail the whole test
        // ("Unable to find hit point for ScrollView"); skip this step and let the caller's wait try again
        guard holder.exists, holder.isHittable else { return }
        let gap = element.frame.midY - holder.frame.midY
        if let last = scroller.lastGap, abs(gap) >= abs(last) { scroller.direction = -scroller.direction }
        scroller.lastGap = gap
        holder.scroll(byDeltaX: 0, deltaY: (gap > 0 ? -1 : 1) * scroller.direction * min(abs(gap), 300))
    }

    /// A lazy grid builds only the cells in view, so a cell outside them is not in the tree and cannot be scrolled to by its own frame: scroll
    /// the grid's scroll view a step towards the target (up when it is below the lowest cell built, else down) until the row comes into being.
    /// The steps are big: on the hosted runner the grid is one column of cells about 350 pt tall, so a cell 17 is some 6000 pt down, and each
    /// step takes the app seconds to settle.
    private func scrollGridToBuild(towards identifier: String) {
        let holder = app.scrollViews.containing(NSPredicate(format: "identifier BEGINSWITH %@", "grid.cell.")).firstMatch
        guard holder.exists, holder.isHittable else { return }
        // one snapshot of the grid, not one accessibility request per built cell: the running first run redraws the grid, and a cell recycled
        // between requests made XCTest throw "No matches found" (run 42629928385); a failed snapshot is skipped and the caller's wait tries again
        guard let snapshot = try? holder.snapshot() else { return }
        var built: [String] = []
        var pending: [any XCUIElementSnapshot] = [snapshot]
        while let next = pending.popLast() {
            if next.identifier.hasPrefix("grid.cell.") { built.append(next.identifier) }
            pending.append(contentsOf: next.children)
        }
        let direction = GridScrollPlan.direction(towards: identifier, built: built) ?? .down
        holder.scroll(byDeltaX: 0, deltaY: direction == .down ? -300 : 300)
    }

    /// Whether the middle of the cell is in the middle third of the grid's scroll view, where a right-click on it cannot fall on the edge.
    private func isCentredInGrid(_ e: XCUIElement) -> Bool {
        let holder = app.scrollViews.containing(NSPredicate(format: "identifier BEGINSWITH %@", "grid.cell.")).firstMatch
        guard holder.exists, e.exists else { return true }
        let third = holder.frame.height / 3
        return abs(e.frame.midY - holder.frame.midY) <= third / 2
    }

    private func expectShown(_ identifier: String, shown: Bool) throws {
        if shown {
            guard element(identifier).waitForExistence(timeout: 60) else {
                throw RunnerError("\(identifier) is not shown\(lastClickDetail())\(uiState())\(app.debugDescription)")
            }
        } else {
            let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element(identifier))
            guard XCTWaiter.wait(for: [gone], timeout: 30) == .completed else {
                throw RunnerError("\(identifier) is still shown\n\(app.debugDescription)")
            }
        }
    }

    /// The element is higher on the screen than [other]: its top edge is above the other's (screen coordinates, y grows down), for the order of a list.
    private func expectAbove(_ identifier: String, above other: String) throws {
        try expectShown(identifier, shown: true)
        try expectShown(other, shown: true)
        let a = element(identifier), b = element(other)
        try waitFor("\(identifier) above \(other)", timeout: 20, detail: { "(tops \(a.frame.minY) and \(b.frame.minY))" }) { a.frame.minY < b.frame.minY }
    }

    private func expectSelected(_ identifier: String, selected: Bool) throws {
        try expectShown(identifier, shown: true)
        let e = element(identifier)
        try waitFor("\(identifier) \(selected ? "selected" : "not selected")", timeout: 20, detail: { "(isSelected \(e.isSelected))" }) { e.isSelected == selected }
    }

    /// The language a @ui feature runs in: English, unless it says `the language is "<code>"` (`STAR_LANG`).
    private var language: String {
        feature?.steps.first { $0.action == .languageIs }?.args.first ?? "en"
    }

    /// The text of a catalogue key in the feature's language: what the app shows for it.
    private func english(_ key: String) throws -> String {
        let url = Self.repoRoot.appendingPathComponent("StarCore/Sources/StarCore/Resources/Localizations/\(language).json")
        guard let table = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: String], let text = table[key] else {
            throw RunnerError("\(key) is not in the \(language) catalogue")
        }
        return text
    }

    /// The element's text is exactly [text] (English: the runs of a @ui feature are in English).
    /// Clicks the field (which opens a tap-to-edit one), replaces what it holds with [text] and leaves it focused, as a user does before pressing Return.
    private func typeInto(_ text: String, into identifier: String) throws {
        // A click can be lost or undone at once (the field stays a StaticText), and the typed keys would then go to the app.
        // Click again, up to 3 times, until the field has the keyboard; never throw here, the step's own expectation reports a failure.
        for _ in 1...3 {
            try clickId(identifier)
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline && !hasKeyboardFocus(element(identifier)) { Thread.sleep(forTimeInterval: 0.1) }
            if hasKeyboardFocus(element(identifier)) { break }
        }
        app.typeKey("a", modifierFlags: .command)
        app.typeText(text)
    }

    /// `hasKeyboardFocus` is the attribute the accessibility API reports for it; XCUIElement has no public property on macOS.
    private func hasKeyboardFocus(_ e: XCUIElement) -> Bool { e.exists && ((e.value(forKey: "hasKeyboardFocus") as? Bool) ?? false) }

    /// The control has the keyboard (a text field being typed into), or not.
    private func expectFocus(_ identifier: String, focused: Bool) throws {
        try expectShown(identifier, shown: true)
        let e = element(identifier)
        // elementType says whether a field never opened (StaticText) or opened but is unfocused (TextField).
        try waitFor("\(identifier) \(focused ? "to have" : "not to have") the keyboard", timeout: 20, detail: { "(hasKeyboardFocus: \(hasKeyboardFocus(e)), elementType: \(e.exists ? String(e.elementType.rawValue) : "absent"))" }) { hasKeyboardFocus(e) == focused }
    }

    /// The control takes clicks (a button that is not greyed out), or does not.
    private func expectEnabled(_ identifier: String, enabled: Bool) throws {
        try expectShown(identifier, shown: true)
        let e = element(identifier)
        try waitFor("\(identifier) \(enabled ? "enabled" : "disabled")", timeout: 20, detail: { "(isEnabled \(e.isEnabled))" }) { e.isEnabled == enabled }
    }

    /// The folder the processed copy's videos are written to: its config's `outputPath`.
    private func processedOutputFolder() throws -> URL {
        guard let config = processedConfig else { throw RunnerError("\"a processed copy of the sequence\" has not run") }
        guard let object = try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any], let path = object["outputPath"] as? String else {
            throw RunnerError("\(config.path) has no outputPath")
        }
        return URL(fileURLWithPath: path)
    }

    /// The processed copy's video settings become VP9 in Matroska, which the Render Video dialog starts from (L12). A ten-frame ProRes render is done in a
    /// few seconds, and a slow runner needs about that long to get from Render to Cancel; VP9 at this size takes far longer.
    private func slowEncoder() throws {
        guard let config = processedConfig else { throw RunnerError("\"a processed copy of the sequence\" has not run") }
        guard var object = try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any] else { throw RunnerError("\(config.path) is not a JSON object") }
        object["codec"] = "vp9"
        object["encoder"] = "libvpx-vp9"
        object["pixelFormat"] = "yuv420p"
        object["muxer"] = "matroska"
        try JSONSerialization.data(withJSONObject: object).write(to: config)
    }

    /// The processed copy's run takes one frame at a time: the Custom profile with a pipeline depth of 1 and a CPU gate width of 1 (`Config.resources`
    /// reads both only under Custom). A run over the 19-frame sequence is then about 19 serial frames, each with one native (OpenCV) operation at a time,
    /// which outlasts the UI steps between two starts on a slow runner and leaves the other cores to the UI, so those steps are quicker too.
    private func slowFrames() throws {
        guard let config = processedConfig else { throw RunnerError("\"a processed copy of the sequence\" has not run") }
        guard var object = try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any] else { throw RunnerError("\(config.path) is not a JSON object") }
        object["resourceProfile"] = "custom"
        object["numberOfFramesToProcessConcurrently"] = 1
        // CustomResourceLimits has six required keys, so keep the object's others and change only the width (Full's values if it is absent)
        var limits = object["customResources"] as? [String: Any] ?? [
            "qos": "userInitiated", "gpuWidth": 8, "gpuDutyCycle": 1.0, "diskStreamsPerVolume": 4, "ioPolicy": "default",
        ]
        limits["cpuWidth"] = 1
        object["customResources"] = limits
        try JSONSerialization.data(withJSONObject: object).write(to: config)
    }

    /// Frame [to] of the processed copy gets frame [from]'s outlier groups: its folder `<config folder>/outliers/<n>` (the config's `tempOutputPath` is the
    /// config's folder) is replaced by a copy of [from]'s, so the two frames hold groups at the same pixels, which is what the multi-choice sheet matches on.
    /// The cli's static-sky frames share no group positions. Throws when [from] has no groups, so the feature cannot pass without any. Runs before the
    /// copy is opened: frames read these files when they load.
    private func plantGroups(to: Int, from: Int) throws {
        guard let config = processedConfig else { throw RunnerError("\"a processed copy of the sequence\" has not run") }
        guard to != from, to >= 0, from >= 0 else { throw RunnerError("plantGroups needs two different frames, got \(to) and \(from)") }
        let outliers = config.deletingLastPathComponent().appendingPathComponent("outliers")
        let source = outliers.appendingPathComponent("\(from)")
        let target = outliers.appendingPathComponent("\(to)")
        let bin = source.appendingPathComponent("outliers.bin")
        guard let head = try? Data(contentsOf: bin), head.count >= 2 else { throw RunnerError("frame \(from) has no \(bin.path)") }
        if UInt16(head[0]) | (UInt16(head[1]) << 8) == 0 { throw RunnerError("frame \(from) has no outlier groups to plant") }
        if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
        try FileManager.default.copyItem(at: source, to: target)
    }

    /// The file in the processed copy's working folder that holds the merge of every frame but the first (StarCore's `MergeOp.heldFromFrame`).
    private var runHold: URL?

    /// The processed copy's run is held after its first frame: `merge.hold` (text `1`) in the folder of its config.json, which is the config's
    /// `tempOutputPath`, so the engine parks the merge of every frame from index 1 on until `releaseRun`. The run then cannot end however slow the
    /// UI steps are; frame 0 merges, the others wait.
    private func holdRun() throws {
        guard let config = processedConfig else { throw RunnerError("\"a processed copy of the sequence\" has not run") }
        let hold = config.deletingLastPathComponent().appendingPathComponent("merge.hold")
        try "1".write(to: hold, atomically: true, encoding: .utf8)
        runHold = hold
    }

    /// Lets the held run go on: removes the file that held it.
    private func releaseRun() throws {
        guard let hold = runHold else { throw RunnerError("\"the processed copy's run is held after its first frame\" has not run") }
        if FileManager.default.fileExists(atPath: hold.path) { try FileManager.default.removeItem(at: hold) }
    }

    /// The videos in [folder] (not its subfolders), by the containers a render writes.
    private func videos(in folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { ["mov", "mp4", "mkv", "avi"].contains($0.pathExtension.lowercased()) }
    }

    /// The one video the render wrote has a frame for each image of the processed copy's sequence, at [framesPerSecond]. Read with the bundled ffprobe
    /// (the @ui shard builds no star-output-verify).
    private func renderedVideoHasEveryFrame(framesPerSecond: Int) throws {
        guard let config = processedConfig else { throw RunnerError("\"a processed copy of the sequence\" has not run") }
        let folder = try processedOutputFolder()
        var found: [URL] = []
        try waitFor("a video in \(folder.path)", timeout: 60) { found = videos(in: folder); return !found.isEmpty }
        guard found.count == 1 else { throw RunnerError("expected one rendered video in \(folder.path), found \(found.map(\.lastPathComponent))") }
        // the frames: the sequence's images, beside its working folder (`input/<name>` for `input/star_temp_<name>`)
        let working = config.deletingLastPathComponent()
        let sequence = working.deletingLastPathComponent().appendingPathComponent(String(working.lastPathComponent.dropFirst("star_temp_".count)))
        let images = ((try? FileManager.default.contentsOfDirectory(at: sequence, includingPropertiesForKeys: nil)) ?? [])
            .filter { ["tif", "tiff", "jpg", "jpeg", "png"].contains($0.pathExtension.lowercased()) }
        guard !images.isEmpty else { throw RunnerError("no images in \(sequence.path)") }
        let ffprobe = Self.repoRoot.appendingPathComponent("external_binaries/bin/ffprobe")
        let process = Process()
        process.executableURL = ffprobe
        process.arguments = ["-v", "error", "-count_frames", "-select_streams", "v:0", "-show_entries", "stream=nb_read_frames,r_frame_rate",
                             "-of", "default=noprint_wrappers=1", found[0].path]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        try process.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw RunnerError("ffprobe failed on \(found[0].path):\n\(text)") }
        func value(_ key: String) -> String? {
            text.split(whereSeparator: \.isNewline).first { $0.hasPrefix("\(key)=") }.map { String($0.dropFirst(key.count + 1)) }
        }
        guard let frames = value("nb_read_frames").flatMap({ Int($0) }), let rate = value("r_frame_rate") else {
            throw RunnerError("ffprobe's answer has no frame count and rate:\n\(text)")
        }
        guard frames == images.count else { throw RunnerError("\(found[0].lastPathComponent) has \(frames) frames, the sequence \(images.count)") }
        guard rate == "\(framesPerSecond)/1" else { throw RunnerError("\(found[0].lastPathComponent) is at \(rate), expected \(framesPerSecond)/1") }
    }

    /// No video is in the output folder, now or soon (a cancelled render's partial file goes when its process has ended).
    private func noVideoLeft() throws {
        let folder = try processedOutputFolder()
        try waitFor("the output folder to hold no video", timeout: 30, detail: { "(\(self.videos(in: folder).map(\.lastPathComponent)))" }) { videos(in: folder).isEmpty }
    }

    /// The first whole number in the control's text is [number]: "7" in an open field, "merge with 7 static neighbors" in one that is not.
    private func expectHolds(_ identifier: String, number: Int) throws {
        try expectShown(identifier, shown: true)
        let e = element(identifier)
        func texts() -> [String] { [e.label, e.title, (e.value as? String) ?? ""] }
        func firstNumber(_ text: String) -> Int? { text.range(of: "[0-9]+", options: .regularExpression).flatMap { Int(text[$0]) } }
        try waitFor("\(identifier) to hold \(number)", timeout: 20, detail: { "(it says \(texts()))" }) { texts().contains { firstNumber($0) == number } }
    }

    private func expectSays(_ identifier: String, text expected: String) throws {
        try expectShown(identifier, shown: true)
        let e = element(identifier)
        func texts() -> [String] { [e.label, e.title, (e.value as? String) ?? ""] }
        try waitFor("\(identifier) to say \"\(expected)\"", timeout: 90, detail: { "(it says \(texts()))\(self.lastClickDetail())\(self.uiState())" }) { texts().contains(expected) }
    }

    /// The element says [expected] now, with no waiting for it to: for a state that must have been there all along, which a check that waits
    /// would let a frame pass by getting there late.
    private func expectStillSays(_ identifier: String, text expected: String) throws {
        let e = element(identifier)
        guard e.exists else { throw RunnerError("\(identifier) is not shown\n\(app.debugDescription)") }
        let texts = [e.label, e.title, (e.value as? String) ?? ""]
        guard texts.contains(expected) else { throw RunnerError("\(identifier) does not say \"\(expected)\" (it says \(texts))") }
    }

    /// The element says something other than [text] before long: for a count that is to move from a value it is known to start on.
    private func expectStopsSaying(_ identifier: String, text unwanted: String) throws {
        try expectShown(identifier, shown: true)
        let e = element(identifier)
        func texts() -> [String] { [e.label, e.title, (e.value as? String) ?? ""] }
        try waitFor("\(identifier) to stop saying \"\(unwanted)\"", timeout: 90, detail: { "(it says \(texts()))\(self.lastClickDetail())" }) { !texts().contains(unwanted) }
    }

    private var notedSays: String?

    /// Remembers what the element says now, for `expectSaysOneFewer`.
    private func noteSays(_ identifier: String) throws {
        try expectShown(identifier, shown: true)
        let e = element(identifier)
        guard let text = [e.label, e.title, (e.value as? String) ?? ""].first(where: { !$0.isEmpty }) else { throw RunnerError("\(identifier) says nothing to note") }
        notedSays = text
    }

    /// The element says something other than what `noteSays` noted before long: a count that moves off whatever the platform started on.
    private func expectStopsSayingNoted(_ identifier: String) throws {
        guard let noted = notedSays else { throw RunnerError("nothing noted: \"I note what \"\(identifier)\" says\" has to come first") }
        try expectStopsSaying(identifier, text: noted)
    }

    /// The element says what `noteSays` noted with its leading whole number one lower: a count that one click took one off.
    private func expectSaysOneFewer(_ identifier: String) throws {
        guard let noted = notedSays else { throw RunnerError("nothing noted: \"I note what \"\(identifier)\" says\" has to come first") }
        guard let range = noted.range(of: "^[0-9]+", options: .regularExpression), let number = Int(noted[range]) else {
            throw RunnerError("the noted text \"\(noted)\" does not start with a number")
        }
        try expectSays(identifier, text: "\(number - 1)" + noted[range.upperBound...])
    }

    /// The element says something with [part] in it before long: for a line whose rest the feature does not pin (the steps a run is working on).
    private func expectSaysSomethingWith(_ identifier: String, text part: String) throws {
        try expectShown(identifier, shown: true)
        let e = element(identifier)
        func texts() -> [String] { [e.label, e.title, (e.value as? String) ?? ""] }
        try waitFor("\(identifier) to say something with \"\(part)\"", timeout: 90, detail: { "(it says \(texts()))" }) { texts().contains { $0.contains(part) } }
    }

    /// The element's text is the catalogue's text for [key].
    private func expectReads(_ identifier: String, key: String) throws {
        try expectShown(identifier, shown: true)
        let expected = try english(key)
        let e = element(identifier)
        func texts() -> [String] { [e.label, e.title, (e.value as? String) ?? ""] }
        try waitFor("\(identifier) to read \"\(expected)\"", timeout: 20, detail: { "(it reads \(texts()))" }) { texts().contains(expected) }
    }

    // MARK: menus, windows and preferences

    /// The command's menu title and item label, in English: from `gherkin/ui/commands.json` and the catalogue.
    private func menuItem(_ command: String) throws -> (menu: String, label: String) {
        let url = Self.repoRoot.appendingPathComponent("gherkin/ui/commands.json")
        guard let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
              let commands = object["commands"] as? [[String: String]], let entry = commands.first(where: { $0["id"] == command }),
              let menus = object["menus"] as? [String: String], let titleKey = entry["menu"].flatMap({ menus[$0] }), let labelKey = entry["label"] else {
            throw RunnerError("\(command) is not a command of gherkin/ui/commands.json")
        }
        return (try english(titleKey), try english(labelKey))
    }

    /// The work-in-progress question, if it comes up within a few seconds: its red button is pressed. Not being asked is fine: whether a close right after
    /// an edit has anything left to wait for is the app's own business.
    private func confirmClosingIfAsked() throws {
        if element("closeconfirm.confirm").waitForExistence(timeout: 6) { try clickId("closeconfirm.confirm") }
    }

    /// The config.json of the processed copy the feature opens.
    private var processedConfig: URL?

    /// A relocated copy, in the scratch directory, of the processed sequence the cli made once (`gherkin/ui/make-processed-fixture.sh`: it runs the
    /// cli over the sequence the first time it is asked, which takes minutes, and finds it afterwards). The copy's files that hold the old
    /// absolute path (the config.json among them) are rewritten to hold the new one.
    private func makeProcessedCopy() throws {
        let given = try param("sequence")
        let source = try TestData.resolve(given, cache: dataCache())
            ?? (given.hasPrefix("/") ? URL(fileURLWithPath: given) : Self.repoRoot.appendingPathComponent(given))
        let script = Self.repoRoot.appendingPathComponent("gherkin/ui/make-processed-fixture.sh")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let errorLog = scratch.appendingPathComponent("processed-fixture.log")
        FileManager.default.createFile(atPath: errorLog.path, contents: nil)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path, source.path]
        // A machine without a built cli builds it (the script's STAR_CLI_BUILD): the first feature of a run that needs the processed sequence waits for that.
        process.environment = ProcessInfo.processInfo.environment.merging(["STAR_CLI_BUILD": "1"]) { current, _ in current }
        let out = Pipe()
        process.standardOutput = out
        process.standardError = try FileHandle(forWritingTo: errorLog)
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw RunnerError("could not make the processed sequence:\n" + ((try? String(contentsOf: errorLog, encoding: .utf8)) ?? ""))
        }
        guard let printed = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).last.map({ $0.trimmingCharacters(in: .whitespaces) }), !printed.isEmpty else {
            throw RunnerError("the processed-fixture script printed no directory")
        }
        let target = scratch.appendingPathComponent("processed")
        try FileManager.default.copyItem(atPath: printed, toPath: target.path)
        if let files = FileManager.default.enumerator(at: target, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let url as URL in files where url.pathExtension == "json" {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard size < 8_000_000, let text = try? String(contentsOf: url, encoding: .utf8), text.contains(printed) else { continue }
                try text.replacingOccurrences(of: printed, with: target.path).write(to: url, atomically: true, encoding: .utf8)
            }
        }
        processedConfig = target.appendingPathComponent("input/star_temp_\(source.lastPathComponent)/config.json")
    }

    /// A run marker for the processed copy, as a run that was killed leaves one: a pid no process has and a heartbeat long past, so the app's
    /// next start finds it abandoned, reports it, and offers Restart Now (its config.json exists). It goes in the directory `launch` hands the
    /// app as STAR_RUN_MARKER_DIR, which is under `scratch`: `run()` removes that whatever the result, and the app clears the marker at startup.
    private func plantRunMarker() throws {
        guard let config = processedConfig else { throw RunnerError("\"a processed copy of the sequence\" has not run") }
        let markers = scratch.appendingPathComponent("run-markers")
        try FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
        let marker: [String: Any] = [
            "formatVersion": 1, "id": "star-999999-uiRestartNow", "client": "Star", "starVersion": "1.0.0", "pid": 999999,
            "startedAt": "2026-10-13T10:00:00Z", "heartbeatAt": "2026-10-13T10:05:00Z", "hostPhysicalMemoryBytes": 17_179_869_184,
            "sequenceName": config.deletingLastPathComponent().lastPathComponent, "sequencePath": config.deletingLastPathComponent().path,
            "resumeConfigPath": config.path, "frameCount": 10, "framesCompleted": 4, "peakFootprintBytes": 0,
        ]
        try JSONSerialization.data(withJSONObject: marker).write(to: markers.appendingPathComponent("star-999999-uiRestartNow.json"))
    }

    /// Opens the processed copy as Load Config does, with the views a test finds one outlier group by labelled.
    private func openProcessedCopy() throws {
        guard let config = processedConfig else { throw RunnerError("\"a processed copy of the sequence\" has not run") }
        try launch(arguments: ["-StarUITestOpenConfig", config.path, "-StarUITestProbes", "YES"])
    }

    /// The menu's title in the feature's language: from `gherkin/ui/commands.json` (`menus`) and the catalogue.
    private func menuTitle(_ menu: String) throws -> String {
        let url = Self.repoRoot.appendingPathComponent("gherkin/ui/commands.json")
        guard let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
              let menus = object["menus"] as? [String: String], let titleKey = menus[menu] else {
            throw RunnerError("\(menu) is not a menu of gherkin/ui/commands.json")
        }
        return try english(titleKey)
    }

    /// The menu is in the menu bar, or not (the gui builds Actions and Tools for a sequence and has neither without one).
    private func expectMenu(_ menu: String, there: Bool) throws {
        let title = try menuTitle(menu)
        try waitFor("the \"\(title)\" menu to be \(there ? "in" : "out of") the menu bar", timeout: 20, interval: 1) {
            app.menuBars.menuBarItems[title].exists == there
        }
    }

    /// Clicks a menu-bar item once it is there: Actions and Tools are built only for a loaded sequence, so right after a load they can be missing.
    private func openMenu(_ item: (menu: String, label: String)) throws {
        let bar = app.menuBars.menuBarItems[item.menu]
        try waitFor("the \"\(item.menu)\" menu to be in the menu bar", timeout: 60, interval: 1) { bar.exists }
        bar.click()
    }

    private func chooseMenuCommand(_ command: String) throws {
        let item = try menuItem(command)
        try openMenu(item)
        let entry = app.menuBars.menuItems[item.label]
        guard entry.waitForExistence(timeout: 10) else { throw RunnerError("no menu item \"\(item.label)\" in \"\(item.menu)\"") }
        guard entry.isEnabled else {
            app.typeKey(.escape, modifierFlags: [])
            throw RunnerError("\"\(item.label)\" is disabled")
        }
        // A menu item can be listed before the menu has laid it out: its frame is infinite and a click on it fails the whole test
        // ("point.x != INFINITY"). Give it a moment to get a hit point; if it never does, use the command's shortcut instead.
        let ready = (try? waitFor("\(item.label) to be hittable", timeout: 10, interval: 0.5) {
            entry.isHittable && entry.frame.minX.isFinite && entry.frame.minY.isFinite && !entry.frame.isInfinite
        }) != nil
        // XCUIElement.click() re-resolves the element when it synthesises the event, after its own hover, and can land on a
        // transient infinite frame the wait above has already passed. So read the frame once, check it, and click a point
        // computed from it, relative to the menu bar's origin: nothing is resolved at synthesis time.
        let bar = app.menuBars.firstMatch
        let entryFrame = entry.frame
        let barFrame = bar.frame
        // The first item of a menu sits within one item height of the menu bar's bottom edge; the second is a full item lower.
        let isFirstItem = Self.isFinite(entryFrame) && Self.isFinite(barFrame) && entryFrame.minY - barFrame.maxY < entryFrame.height
        if ready, item.menu == fileMenuTitle || isFirstItem {
            // The File menu's items, and the first item of any menu, are clicked as XCUIElement does: a click at a point computed from the
            // item's frame opened nothing for File ▸ Open Image Sequence with a run going (the menu closed and no question came: 0 of 10 runs
            // of uiOpenWhileProcessing, 4 of 4 with this click). The same coordinate click on Actions ▸ Remove All, the first item of its
            // menu ("Hover over MenuBar ... -> (375.5, 41.0)", "Click MenuBar ... -> (375.5, 41.0)" in CI run 42557075209), changed nothing:
            // status.remove stayed "0 will remove". Items further down (Process All Frames, Find Outliers, the Window menu's) took it.
            entry.click()
        } else if ready, Self.isFinite(entryFrame), Self.isFinite(barFrame) {
            let origin = bar.coordinate(withNormalizedOffset: .zero)
            let point = origin.withOffset(CGVector(dx: entryFrame.midX - barFrame.minX, dy: entryFrame.midY - barFrame.minY))
            // XCUIElement.click() hovers the item first (the log says "Hover menu item"), which is what highlights it
            point.hover()
            _ = XCTWaiter.wait(for: [XCTestExpectation(description: "highlight")], timeout: 0.3)
            point.click()
        } else {
            app.typeKey(.escape, modifierFlags: [])
            guard let shortcut = try commandShortcut(command) else { throw RunnerError("\"\(item.label)\" never got a hit point and has no shortcut") }
            try press(shortcut)
        }
    }

    private var fileMenuTitle: String { (try? menuTitle("file")) ?? "File" }

    /// A frame with real coordinates: not null, not infinite, not empty.
    private static func isFinite(_ frame: CGRect) -> Bool {
        !frame.isNull && !frame.isInfinite && !frame.isEmpty
            && frame.minX.isFinite && frame.minY.isFinite && frame.width.isFinite && frame.height.isFinite
    }

    /// The command's shortcut from `gherkin/ui/commands.json` ("option+o"), if it has one.
    private func commandShortcut(_ command: String) throws -> String? {
        let url = Self.repoRoot.appendingPathComponent("gherkin/ui/commands.json")
        guard let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
              let commands = object["commands"] as? [[String: String]] else { return nil }
        return commands.first(where: { $0["id"] == command })?["shortcut"]
    }

    private func expectMenuCommand(_ command: String, enabled: Bool) throws {
        let item = try menuItem(command)
        try openMenu(item)
        let entry = app.menuBars.menuItems[item.label]
        defer { app.typeKey(.escape, modifierFlags: []) }
        guard entry.waitForExistence(timeout: 10) else { throw RunnerError("no menu item \"\(item.label)\" in \"\(item.menu)\"") }
        guard entry.isEnabled == enabled else { throw RunnerError("\"\(item.label)\" is \(entry.isEnabled ? "enabled" : "disabled"), not \(enabled ? "enabled" : "disabled")") }
    }

    /// What the secondary windows' titles look like: the exact titles, and the beginnings of the ones that carry a number.
    private func windowTitles(_ name: String) throws -> (exact: [String], prefixes: [String]) {
        switch name {
        case "debug": return ([try english("ui.star_debug")], [])
        case "outlier":
            // the window sets its own title (its view's, not the scene's): the generic one until it lists a frame, then "Outliers for frame N"
            let forFrame = try english("ui.outliers_for_frame")
            return ([try english("ui.outlier_group_information")], [String(forFrame.prefix { $0 != "{" })])
        case "alignment": return ([try english("ui.star_alignment_info")], [])
        case "blob": return ([try english("ui.star_blob_processing")], [])
        default: throw RunnerError("no window called \"\(name)\" (debug, outlier, alignment or blob)")
        }
    }

    // MARK: the parity gallery

    /// The Preferences item of the app menu (Command-comma), as a user opens them.
    private func openPreferences() throws {
        guard app.state != .notRunning else { throw RunnerError("the app is not running") }
        app.typeKey(",", modifierFlags: .command)
    }

    /// Launches on the start screen with the question that asks where a chosen image sequence's files go up (what the open panel leads to).
    private func openCopiedSequenceAtItsLocationQuestion() throws {
        guard let copy = sequenceCopy else { throw RunnerError("\"a fresh copy of the sequence\" has not run") }
        try launch(arguments: ["-StarUITestSequenceLocation", copy.path])
    }

    /// A short video made from the copied sequence's frames with the bundled ffmpeg.
    private func makeVideoOfCopiedSequence() throws -> URL {
        guard let copy = sequenceCopy else { throw RunnerError("\"a fresh copy of the sequence\" has not run") }
        let ffmpeg = Self.repoRoot.appendingPathComponent("external_binaries/bin/ffmpeg")
        let video = scratch.appendingPathComponent("gallery-video.mp4")
        let process = Process()
        process.executableURL = ffmpeg
        process.arguments = ["-y", "-loglevel", "error", "-framerate", "5", "-pattern_type", "glob", "-i", copy.appendingPathComponent("*.jpg").path,
                             "-vf", "scale=1280:-2", "-c:v", "libx264", "-pix_fmt", "yuv420p", video.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0, FileManager.default.fileExists(atPath: video.path) else { throw RunnerError("could not make a video from \(copy.path)") }
        return video
    }

    /// A short video made from the copied sequence's frames, opened as "Load Video" opens one: the import sheet comes up.
    private func openVideoAtItsImportDialog() throws {
        try launch(arguments: ["-StarUITestOpenVideo", try makeVideoOfCopiedSequence().path])
    }

    /// The file beside the video that holds its frames back from the second one on (StarCore's `VideoFrameSource.heldFromFrame`).
    private var extractionHold: URL?

    /// The video of the copied sequence, imported in the background with every frame but the first held back (a file beside the video, which
    /// StarCore's extraction watches), landing on the sequence screen without the startup questions.
    private func openVideoWithExtractionHeld() throws {
        let video = try makeVideoOfCopiedSequence()
        let hold = URL(fileURLWithPath: video.path + ".hold")
        try "1".write(to: hold, atomically: true, encoding: .utf8)
        extractionHold = hold
        try launch(arguments: ["-StarUITestOpenVideo", video.path, "-StarUITestSkipStartupQuestions", "YES"])
        let importButton = element("videoimport.import")
        guard importButton.waitForExistence(timeout: 120) else { throw RunnerError("the video import sheet did not appear\n\(app.debugDescription)") }
        // "Extract video in background" is on or off by what the video's packets say, which arrives a moment after the sheet: put it on whichever way it starts
        let background = element("videoimport.background")
        guard background.waitForExistence(timeout: 30) else { throw RunnerError("the import sheet has no background choice\n\(app.debugDescription)") }
        func isOn() -> Bool { (background.value as? String) == "1" || (background.value as? Int) == 1 }
        if !isOn() { background.click() }
        try waitFor("\"videoimport.background\" on", timeout: 20, detail: { "(value \(String(describing: background.value)))" }) { isOn() }
        // Return is Import's default action: the button can sit under the Dock on a small screen
        app.typeKey(.return, modifierFlags: [])
        try waitFor("the sequence screen", timeout: 300, detail: { self.app.debugDescription }) { self.element("frame.number").exists }
    }

    /// Lets the held frames come out: removes the file that held them.
    private func releaseExtraction() throws {
        guard let hold = extractionHold else { throw RunnerError("\"I open a video of the copied sequence with its extraction held\" has not run") }
        try FileManager.default.removeItem(at: hold)
    }

    /// The index of the way `paintBand` painted a band that took, which the next band in the scenario tries first.
    private var paintMethodThatTookTheBand: Int?

    /// Paints a band across the element: one drag from its left edge to its right, at 80% of its height (higher if the painter's toolbar covers
    /// that), where the horizon of a frame is. The band is complete when it spans the width, and the painter then starts looking for the horizon in it.
    /// If that drag leaves no stroke in the painter, two other ways of painting the same band follow it (below).
    private func paintBand(across identifier: String, timeout: TimeInterval = 120) throws {
        let e = element(identifier)
        guard e.waitForExistence(timeout: timeout) else {
            throw RunnerError("\(identifier) did not appear within \(Int(timeout))s\n\(app.debugDescription)")
        }
        // 80% of the height, unless the painter's toolbar (an overlay at the bottom of the frame area) covers that on a small window: then the
        // drag goes above it, as a user's would. The band label is the toolbar's top row; the toolbar pads 12pt above it.
        var dy: CGFloat = 0.8
        let label = element("painter.band")
        let frame = e.frame
        if label.exists, frame.height > 0 {
            let clearOfToolbar = (label.frame.minY - 12 - 8 - frame.minY) / frame.height
            dy = max(0.1, min(dy, clearOfToolbar))
        }
        // the canvas is still laying out when the painter opens, and a drag on one that is moving paints nothing: wait for its frame to be steady
        var last = frame
        var steady = 0
        while steady < 2 {
            _ = XCTWaiter.wait(for: [XCTestExpectation(description: "settle")], timeout: 0.4)
            let now = e.frame
            steady = now == last ? steady + 1 : 0
            last = now
        }
        let bandY = dy
        func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { e.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }

        // What the painter shows once a stroke has registered: Reset (disabled until there is one), or, when the stroke completed the band,
        // the computing toolbar and then the Sky choice of the refinement.
        func strokeRegistered() -> Bool {
            element("painter.sky").exists || element("painter.computing").exists
                || (element("painter.reset").exists && element("painter.reset").isEnabled)
        }
        func bandTaken() -> Bool { element("painter.sky").exists || element("painter.computing").exists }
        func settle(_ seconds: TimeInterval, _ done: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while !done() {
                if Date() > deadline { return false }
                _ = XCTWaiter.wait(for: [XCTestExpectation(description: "poll")], timeout: 0.5)
            }
            return true
        }
        func state() -> String {
            // an element that is gone has no value to read: the query would record a test failure of its own (the band label is gone once
            // the band is complete and the painter has left band selection)
            let reset = element("painter.reset"), band = element("painter.band")
            let bandText = band.exists ? "band label \"\(band.value as? String ?? band.label)\" at \(band.frame)" : "band label gone"
            let resetText = reset.exists ? "reset exists true enabled \(reset.isEnabled)" : "reset absent"
            return "canvas \(e.frame), \(bandText), \(resetText), sky \(element("painter.sky").exists), computing \(element("painter.computing").exists)"
        }

        // The band is one drag across the canvas. A drag has not always reached the painter on the mac gui's CI runners (the first one, at
        // `bandY`, left Reset disabled and no Sky choice in uiPainterOpens), so a drag that leaves no stroke is tried again a different way,
        // and what each try left is in the error if none takes, which is what says why: a drag in the middle of the canvas, away from the
        // toolbar and the edges; then the same stroke as a row of clicks, each of which is a stroke of its own on the same band.
        let attempts: [(name: String, run: () -> Void)] = [
            ("a drag at \(bandY), up to 3 times", {
                // Reset is enabled once a stroke is there: if the drag did not register, drag again
                let reset = self.element("painter.reset")
                for _ in 0..<3 {
                    let start = e.coordinate(withNormalizedOffset: CGVector(dx: 0.002, dy: dy))
                    let end = e.coordinate(withNormalizedOffset: CGVector(dx: 0.998, dy: dy))
                    start.press(forDuration: 0.2, thenDragTo: end)
                    let painted = (try? self.waitFor("a stroke on \(identifier)", timeout: 5, interval: 0.5) { reset.exists && reset.isEnabled }) != nil
                    if painted { return }
                }
            }),
            ("a slow drag at 0.4", {
                at(0.002, 0.4).press(forDuration: 0.2, thenDragTo: at(0.998, 0.4), withVelocity: .slow, thenHoldForDuration: 0.3)
            }),
            ("a row of clicks at 0.4", {
                let steps = 24 // 19 points apart on a 460 point canvas, where the brush is 27 points in radius
                for i in 0...steps { at(0.002 + 0.996 * CGFloat(i) / CGFloat(steps), 0.4).click() }
            }),
            // the hook's keyboard shortcut: keys go through the key window, as menu commands do, with no hit-testing
            ("the test hook key", {
                self.app.typeKey("b", modifierFlags: [.command, .option, .control])
            }),
            // the test hook button, present under -StarUITestProbes: the same strokes added through the painter's state, for a runner whose
            // synthesized mouse events do not reach the canvas's gesture
            ("the test hook button", {
                let button = self.element("painter.testpaint")
                if button.waitForExistence(timeout: 5) { button.click() }
            }),
        ]
        var tried: [String] = []
        // the way that took the band last time goes first: a scenario that paints a band twice should not spend the failed ways again
        var order = Array(attempts.indices)
        if let worked = paintMethodThatTookTheBand, let position = order.firstIndex(of: worked) { order.remove(at: position); order.insert(worked, at: 0) }
        for index in order {
            let attempt = attempts[index]
            attempt.run()
            let registered = settle(5) { strokeRegistered() }
            tried.append("\(attempt.name): \(registered ? "stroke registered" : "no stroke"); \(state())")
            // a stroke that did not complete the band gets the next attempt on top of it: the band is the union of all of them
            if registered, settle(10, { bandTaken() }) {
                paintMethodThatTookTheBand = index
                return
            }
        }
        throw RunnerError("the band painted across \(identifier) did not take. Tried:\n" + tried.joined(separator: "\n") + "\napp trace (newest first):\n" + uiState() + "\n\(app.debugDescription)")
    }

    /// A feature from the processed sequence starts runs, and this Mac must never run the GPU merge (CLAUDE.md).
    private var startsRunsFromTheProcessedCopy: Bool {
        feature?.steps.contains(where: { $0.action == .processedCopy }) == true
    }

    /// What File ▸ Open's panel answers with, when the feature says (`-StarUITestChoosePath`).
    private var chosenPath: String?

    /// What File ▸ Open's panel answers: the processed copy's folder, which leads to the question of where its files go.
    private func chooserAnswersWithProcessedCopy() throws {
        guard processedConfig != nil else { throw RunnerError("\"a processed copy of the sequence\" has not run") }
        chosenPath = scratch.appendingPathComponent("processed").path
    }

    /// The folder the long video's frames are extracted into: beside the video, named for it (as `importVideo` finds them).
    private var longVideoFrames: URL { scratch.appendingPathComponent("long-video") }

    /// How many times the sequence's frames are played over again in the long video: 19 frames make 1900.
    private static let longVideoLoops = 99

    /// A video of 1900 frames (4K, about 13 s to extract on this Mac, where a click lands within 2 s), made from the copied sequence's frames with the bundled ffmpeg (scaled to 3840 wide, the frames looped), imported in
    /// the foreground as a user does (JPEG, "extract in the background" off), so that the loading screen with its Cancel is what is on screen while
    /// the frames are extracted. Stops once Import has been pressed.
    private func startLongVideoImport() throws {
        guard let copy = sequenceCopy else { throw RunnerError("\"a fresh copy of the sequence\" has not run") }
        let frames = try FileManager.default.contentsOfDirectory(atPath: copy.path).filter { $0.lowercased().hasSuffix(".jpg") }.count
        guard frames > 0 else { throw RunnerError("no jpg frames in \(copy.path) to make a video from") }
        let ffmpeg = Self.repoRoot.appendingPathComponent("external_binaries/bin/ffmpeg")
        let video = scratch.appendingPathComponent("long-video.mp4")
        let process = Process()
        process.executableURL = ffmpeg
        process.arguments = ["-y", "-loglevel", "error", "-framerate", "5", "-pattern_type", "glob", "-i", copy.appendingPathComponent("*.jpg").path,
                             "-vf", "scale=3840:-2,loop=loop=\(Self.longVideoLoops):size=\(frames):start=0",
                             "-c:v", "libx264", "-preset", "ultrafast", "-crf", "40", "-pix_fmt", "yuv420p", video.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0, FileManager.default.fileExists(atPath: video.path) else { throw RunnerError("could not make a video from \(copy.path)") }
        try launch(arguments: ["-StarUITestOpenVideo", video.path])
        guard element("videoimport.import").waitForExistence(timeout: 120) else {
            throw RunnerError("the video import sheet did not appear\n\(app.debugDescription)")
        }
        let radio = element("videoimport.format.jpeg")
        if radio.exists { radio.click() } else { app.radioGroups.firstMatch.radioButtons.element(boundBy: 2).click() }
        // "Extract video in background" is on for a video the probe finds cheap to reach: off, so that the whole extraction is the loading screen.
        let background = element("videoimport.background")
        if background.waitForExistence(timeout: 30) {
            let isOn = (background.value as? String) == "1" || (background.value as? Int) == 1
            if isOn { background.click() }
        }
        // Return is Import's default action (see `importVideo`: the button can be where a click is lost).
        app.typeKey(.return, modifierFlags: [])
    }

    /// Frames of the long video are on disk: the extraction has begun (so a folder found gone later was taken back, not never made).
    private func expectVideoFramesBeingExtracted() throws {
        var count = 0
        try waitFor("frames to be extracted into \(longVideoFrames.path)", timeout: 120, interval: 0.25, detail: { "(\(count) files)" }) {
            count = (try? FileManager.default.contentsOfDirectory(atPath: longVideoFrames.path).count) ?? 0
            return count >= 5
        }
    }

    private func expectVideoFramesGone() throws {
        try waitFor("\(longVideoFrames.path) to be gone", timeout: 30, interval: 0.5, detail: {
            let left = ((try? FileManager.default.contentsOfDirectory(atPath: longVideoFrames.path)) ?? []).sorted()
            return "(left: \(left.prefix(8)) of \(left.count))"
        }) {
            !FileManager.default.fileExists(atPath: longVideoFrames.path)
        }
    }

    private var savesScreenshots: Bool {
        feature?.steps.contains(where: { $0.action == .saveScreenshot || $0.action == .saveWindowScreenshot }) == true
    }

    /// A gallery feature can start a run (the processing modal), and this Mac must never run the GPU merge (CLAUDE.md): the scratch preferences
    /// say so, whatever else they hold (a `recent sequences` seed is kept).
    private func keepGPUMergeOff() throws {
        var object = ((try? Data(contentsOf: preferencesFile)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
        object["useGPUForMerge"] = false
        try JSONSerialization.data(withJSONObject: object).write(to: preferencesFile)
    }

    /// The main window's content size the gallery is taken at (points), which is the desktop client's test window in pixels.
    static let galleryWindowSize = "1400x1100"

    /// `<dir>/<client>/<name>.png`, where dir is `STAR_GALLERY_DIR` (`TEST_RUNNER_STAR_GALLERY_DIR` under xcodebuild; the desktop's runner reads the
    /// same), else `<repo>/.test-data/gallery/latest`. The runner is sandboxed and on CI cannot write into the workspace (Code=513), so when that
    /// directory cannot be made the gallery goes to the runner container's tmp (`NSTemporaryDirectory()/gallery/latest`, as `saveArtifacts` does).
    /// Only the runner and CI touch that fallback, never the app, so it is no container crossing (unlike the scratch, which is outside it).
    /// Returns the file, with its directory made.
    private func galleryFile(_ name: String) throws -> URL {
        let wanted: URL
        if let d = ProcessInfo.processInfo.environment["STAR_GALLERY_DIR"], !d.isEmpty { wanted = URL(fileURLWithPath: d) }
        else { wanted = Self.repoRoot.appendingPathComponent(".test-data/gallery/latest") }
        let fallback = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("gallery/latest")
        var firstError: Error?
        for dir in [wanted, fallback] {
            let folder = dir.appendingPathComponent(Self.client)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                return folder.appendingPathComponent("\(name).png")
            } catch {
                firstError = firstError ?? error
                print("GALLERY cannot use \(folder.path): \(error)")
            }
        }
        throw firstError!
    }

    /// The window to photograph: the secondary window of that name, or the main window, which is the one that is none of the secondary ones.
    private func galleryWindow(_ secondary: String?) throws -> XCUIElement {
        func matches(_ w: XCUIElement, _ name: String) throws -> Bool {
            let (titles, prefixes) = try windowTitles(name)
            return titles.contains(w.title) || prefixes.contains { w.title.hasPrefix($0) }
        }
        var found: XCUIElement?
        try waitFor("the \(secondary.map { "\($0) window" } ?? "main window") to be there", timeout: 30) {
            for w in self.app.windows.allElementsBoundByIndex where w.exists {
                if let secondary {
                    if (try? matches(w, secondary)) == true { found = w; return true }
                } else if !(["debug", "outlier", "alignment", "blob"].contains { (try? matches(w, $0)) == true }) {
                    found = w; return true
                }
            }
            return false
        }
        return found!
    }

    /// Saves a screenshot of the window as `<name>.png` in the gallery. A screen is put up over a few frames (sheets slide, thumbnails and the daemon's
    /// answers arrive later), so the window is photographed until two in a row are the same picture, up to ten seconds.
    private func saveScreenshot(named name: String, ofWindow secondary: String? = nil) throws {
        let window = try galleryWindow(secondary)
        var last: Data?
        var steady = 0
        var shot = Data()
        let deadline = Date().addingTimeInterval(10)
        while steady < 2 && Date() < deadline {
            shot = window.screenshot().pngRepresentation
            steady = (shot == last) ? steady + 1 : 0
            last = shot
            _ = XCTWaiter.wait(for: [XCTestExpectation(description: "settle")], timeout: 0.4)
        }
        let file = try galleryFile(name)
        try shot.write(to: file)
        print("SCREENSHOT \(name) -> \(file.path) (window \(window.frame.size), \(shot.count) bytes)")
        guard shot.count > 1000 else { throw RunnerError("the screenshot \"\(name)\" is empty (\(shot.count) bytes)") }
    }

    private func expectWindow(_ name: String, open: Bool) throws {
        let (titles, prefixes) = try windowTitles(name)
        func count() -> Int {
            app.windows.allElementsBoundByIndex.filter { w in titles.contains(w.title) || prefixes.contains { w.title.hasPrefix($0) } }.count
        }
        try waitFor("the \(name) window to be \(open ? "open" : "closed")", timeout: 15,
                    detail: { "(windows: \(self.app.windows.allElementsBoundByIndex.map { $0.title }))\(self.lastClickDetail())\(self.uiState())" }) { count() == (open ? 1 : 0) }
    }

    /// One window of the app is titled exactly [title] (waited for). The window is named so a misspelt name fails as it does for `expectWindow`.
    private func expectWindowTitled(_ name: String, title: String) throws {
        _ = try windowTitles(name)
        func titles() -> [String] { app.windows.allElementsBoundByIndex.map { $0.title } }
        try waitFor("the \(name) window to be titled \"\(title)\"", timeout: 15,
                    detail: { "(windows: \(titles()))" }) { titles().contains(title) }
    }

    private var preferencesFile: URL { scratch.appendingPathComponent("home/.star.userprefs.json") }

    /// `n` recently opened sequences in the preferences the app will start from (each a config.json that exists: one that does not is dropped).
    private func seedRecents(_ n: Int) throws {
        try FileManager.default.createDirectory(at: scratch.appendingPathComponent("home"), withIntermediateDirectories: true)
        var entries: [String: Double] = [:]
        for i in 1...max(n, 1) where i <= n {
            let dir = scratch.appendingPathComponent("recent\(i)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let config = dir.appendingPathComponent("config.json")
            try "{}".write(to: config, atomically: true, encoding: .utf8)
            entries[config.path] = Double(10 * i)
        }
        try JSONSerialization.data(withJSONObject: ["recentlyOpenedSequencelist": entries]).write(to: preferencesFile)
    }

    /// The bytes of a file of `gherkin/ui/fixtures/prefs/`.
    private func fixtureData(_ name: String) throws -> Data {
        try Data(contentsOf: Self.repoRoot.appendingPathComponent("gherkin/ui/fixtures/prefs/\(name).json"))
    }

    /// The preferences the app will start from are this file, as it is.
    private func seedPreferences(fixture: String) throws {
        try FileManager.default.createDirectory(at: scratch.appendingPathComponent("home"), withIntermediateDirectories: true)
        try fixtureData(fixture).write(to: preferencesFile)
    }

    /// The file has not been touched for a few seconds, which is longer than the app takes to write one it means to write.
    private func expectPreferencesUnchanged(fixture: String) throws {
        let expected = try fixtureData(fixture)
        let deadline = Date().addingTimeInterval(4)
        repeat {
            guard let now = try? Data(contentsOf: preferencesFile), now == expected else {
                throw RunnerError("the preferences file is not the fixture \"\(fixture)\" any more")
            }
            Thread.sleep(forTimeInterval: 0.5)
        } while Date() < deadline
    }

    private func expectPreferencesKey(_ key: String) throws {
        func has() -> Bool {
            guard let data = try? Data(contentsOf: preferencesFile),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
            return object[key] != nil
        }
        try waitFor("the preferences file to have the key \"\(key)\"", timeout: 15) { has() }
    }

    private func expectUndecodableCopy(fixture: String) throws {
        let copy = URL(fileURLWithPath: preferencesFile.path + ".undecodable")
        let expected = try fixtureData(fixture)
        try waitFor("a copy of the unreadable preferences file beside it", timeout: 15) { (try? Data(contentsOf: copy)) == expected }
    }

    private func recentCount() -> Int? {
        guard let data = try? Data(contentsOf: preferencesFile),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return ((object["recentlyOpenedSequencelist"] as? [String: Any]) ?? [:]).count
    }

    private func expectRecents(_ n: Int) throws {
        try waitFor("the preferences file to list \(n) recent sequences", timeout: 15, detail: { "(it lists \(String(describing: self.recentCount())))" }) { recentCount() == n }
    }

    /// A switch or check box: its value is 1 when it is on.
    private func expectOn(_ identifier: String, on: Bool) throws {
        try expectShown(identifier, shown: true)
        let e = element(identifier)
        func isOn() -> Bool {
            if let v = e.value as? String { return v == "1" || v.lowercased() == "on" || v.lowercased() == "true" }
            if let v = e.value as? Int { return v == 1 }
            if let v = e.value as? Bool { return v }
            return false
        }
        try waitFor("\(identifier) \(on ? "on" : "off")", timeout: 20, detail: { "(value \(String(describing: e.value)))" }) { isOn() == on }
    }

    /// `return`, `escape`, `tab`, `space`, an arrow, or one character, with modifiers before it: `cmd+w`, `shift+cmd+,`.
    private func press(_ spec: String) throws {
        let parts = spec.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        guard let name = parts.last, !name.isEmpty else { throw RunnerError("\"\(spec)\" is not a key") }
        var flags: XCUIElement.KeyModifierFlags = []
        for m in parts.dropLast() {
            switch m {
            case "cmd", "command": flags.insert(.command)
            case "shift": flags.insert(.shift)
            case "alt", "option": flags.insert(.option)
            case "ctrl", "control": flags.insert(.control)
            default: throw RunnerError("\"\(m)\" is not a modifier (in \"\(spec)\")")
            }
        }
        switch name {
        case "return", "enter": app.typeKey(.return, modifierFlags: flags)
        case "escape", "esc": app.typeKey(.escape, modifierFlags: flags)
        case "tab": app.typeKey(.tab, modifierFlags: flags)
        case "space": app.typeKey(" ", modifierFlags: flags)
        case "left": app.typeKey(.leftArrow, modifierFlags: flags)
        case "right": app.typeKey(.rightArrow, modifierFlags: flags)
        case "up": app.typeKey(.upArrow, modifierFlags: flags)
        case "down": app.typeKey(.downArrow, modifierFlags: flags)
        default:
            guard name.count == 1 else { throw RunnerError("\"\(name)\" is not a key I know (in \"\(spec)\")") }
            app.typeKey(name, modifierFlags: flags)
        }
    }

    /// Copies the sequence into a fresh temp dir (star derives its temp and output paths from the input
    /// directory's name), then launches the app on the copy and waits for the sequence screen.
    private func openSequence() throws {
        _ = try requireSettings()
        let given = try param("sequence")
        let source = try TestData.resolve(given, cache: dataCache())
            ?? (given.hasPrefix("/") ? URL(fileURLWithPath: given) : Self.repoRoot.appendingPathComponent(given))
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDir), isDir.boolValue else {
            throw RunnerError("sequence directory not found: \(source.path)")
        }
        let copy = scratch.appendingPathComponent(source.lastPathComponent)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: copy)
        sequenceCopy = copy
        inputFrames = copy
        try launch(arguments: ["-StarUITestOpenSequence", copy.path])
        try answerStartupPrompts()
    }

    /// Opens the video through the import sheet (`-StarUITestOpenVideo` raises it as the open panel would), choosing the
    /// frame format the feature asks for.
    private func importVideo(inBackground: Bool = false) throws {
        backgroundImport = inBackground
        _ = try requireSettings()
        let given = try param("video")
        let source = try TestData.resolve(given, cache: dataCache())
            ?? (given.hasPrefix("/") ? URL(fileURLWithPath: given) : Self.repoRoot.appendingPathComponent(given))
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDir) else { throw RunnerError("video not found: \(source.path)") }
        let file: URL
        if isDir.boolValue {
            let videos = try FileManager.default.contentsOfDirectory(atPath: source.path).filter {
                ["mov", "mp4", "m4v", "avi", "mkv", "mpg", "mpeg"].contains(($0 as NSString).pathExtension.lowercased())
            }
            guard videos.count == 1 else { throw RunnerError("expected exactly one video in \(source.path), found \(videos)") }
            file = source.appendingPathComponent(videos[0])
        } else {
            file = source
        }
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let copy = scratch.appendingPathComponent(file.lastPathComponent)
        try FileManager.default.copyItem(at: file, to: copy)
        sequenceCopy = copy
        sourceVideo = copy
        // decodeVideo writes <video dir>/<name>/image_%04d.<ext>
        inputFrames = scratch.appendingPathComponent(copy.deletingPathExtension().lastPathComponent)
        try launch(arguments: ["-StarUITestOpenVideo", copy.path])

        let format = try param("frame_format").lowercased()
        let formats = ["tiff16", "tiff8", "jpeg"]
        guard let index = formats.firstIndex(of: format) else { throw RunnerError("{frame_format} must be one of \(formats), not \(format)") }
        guard element("videoimport.import").waitForExistence(timeout: 120) else {
            throw RunnerError("the video import sheet did not appear\n\(app.debugDescription)")
        }
        // A radio group's items do not always expose the identifier of the Text they were made from, so fall back to position.
        let radio = element("videoimport.format.\(format)")
        if radio.exists { radio.click() } else { app.radioGroups.firstMatch.radioButtons.element(boundBy: index).click() }
        // "Extract video in background": on by default for a video any frame of which is cheap to reach (the probe decides), so it is
        // put the way the step asks rather than clicked blindly.
        let background = element("videoimport.background")
        if background.waitForExistence(timeout: 30) {
            let isOn = (background.value as? String) == "1" || (background.value as? Int) == 1
            if isOn != inBackground { background.click() }
        }
        // The sheet now also asks where the working files go, so it is 665pt tall: on a hosted runner's 1024x768 screen its Import button
        // is at y 733-753, in the Dock's zone. A click there raises no error (the point is on the screen) and is lost, and the sheet stays
        // up until the wait for the first startup prompt gives up 600s later. `activateDefault` would click too if the button counts as
        // hittable; Return is Import's default action, the sheet has the keyboard focus, and it does not care where the button is.
        app.typeKey(.return, modifierFlags: [])
        try answerStartupPrompts()
    }

    /// Horizon → camera → (select horizon: No) → what to remove → Start, as a user answers them.
    private func answerStartupPrompts() throws {
        let s = try requireSettings()
        // The sequence screen is up once the first startup question is (decoding a video comes first).
        try tap(s.horizon ? "startup.horizon.yes" : "startup.horizon.no", timeout: 600)
        try tap(s.moving ? "startup.moving.moving" : "startup.moving.static")
        if s.horizon { try tap(s.moving ? "startup.selectmovinghorizons.no" : "startup.selecthorizon.no") }

        // Mode choice defaults to automatic; the auto-selective toggle under it makes it auto selective; the selective row is selective.
        guard element("startup.removal.start").waitForExistence(timeout: 120) else { throw RunnerError("the removal prompt did not appear") }
        switch s.clean {
        case "auto": break
        case "autoSelective": try tap("startup.removal.autoselective")
        case "selective": try tap("startup.removal.selective")
        default: throw RunnerError("unknown clean method \(s.clean)")
        }
    }

    /// Start Processing, "render a video afterwards?" per the feature, then wait for the run (and the render) to finish.
    private func processEveryFrame() throws {
        guard sequenceCopy != nil else { throw RunnerError("neither \"I open the sequence\" nor \"I import the video\" has run") }
        try activateDefault("startup.removal.start")
        // A user who chose "don't ask again" skips this prompt; the run is simply already going then.
        let prompt = rendersVideo ? "prompt.pre.yes" : "prompt.pre.no"
        if element(prompt).waitForExistence(timeout: 30) {
            element(prompt).click()
            // Yes leads to the render options, which "Use These Settings" confirms with what they start at.
            if rendersVideo {
                let confirm = element("prompt.options.confirm")
                guard confirm.waitForExistence(timeout: 30) else { throw RunnerError("the render options did not appear after Yes") }
                confirm.click()
            }
        }

        // XCUITest queries are answered by the app's own main thread, which is the thread the horizon overlays and previews keep busy:
        // measured, the runner's polling was about half of it, and a query that waits too long fails the test. So the long waits watch the
        // disk, and the UI is asked once the disk says the run is over. Auto selective has no such file to watch (its frames wait for
        // review), so it asks the UI, slowly.
        // A video extracted in the background is still arriving: the count to wait for is the whole video's, which its extraction.json
        // says is complete once every frame is out.
        if backgroundImport { try waitForExtraction() }
        let expected = try frameFiles(in: inputFrames).count
        if clean == "autoSelective" { try finishAutoSelective(expected: expected); return }

        let progress = element("processing.progress")
        var last = "(none)"
        var stall = ProgressStall(limit: stallLimit)
        try waitFor("processing to finish", timeout: 45 * 60, interval: 5, detail: { "(last progress: \(last))" }) {
            let onDisk = (try? outputFrames()).flatMap { try? frameFiles(in: $0).count } ?? 0
            // Until every frame is on disk the progress line is not read (a busy app answers slowly), so the frames written are the progress
            // that is watched: a run stuck at 0 of N fails at the stall limit, and each new frame restarts it. Once the line is read it counts too.
            guard onDisk >= expected else { try stall.observe("\(onDisk)/\(expected) frames on disk"); return false }
            // With a render afterwards the render sheet covers the window the moment the run ends, and the progress line is no longer in
            // reach: the frames all being on disk (and still so a poll later) is the end of processing.
            if rendersVideo {
                defer { settledOnce = true }
                if settledOnce { completeFrames = expected }
                return settledOnce
            }
            try stall.observe("\(onDisk)/\(expected) frames on disk, progress \(progress.exists ? progress.label : "(not shown)")")
            guard progress.exists else { return false }
            let state = progress.label
            if state != last { print("progress: \(state)") }
            last = state
            let parts = state.split(separator: "/").map(String.init)
            guard parts.count == 3, let complete = Int(parts[0]), let total = Int(parts[1]) else { return false }
            let done = total > 0 && complete == total && parts[2] == "idle"
            if done { completeFrames = complete }
            return done
        }
    }

    /// Auto selective in the GUI writes the final frames by itself, as the cli does, and each frame is complete once its final is written
    /// (L5: it used to stay short of complete, so the progress line never read N/N). The run is still watched on the disk, its outlier data
    /// and then the finals: XCUITest queries are answered by a busy app's main thread and time out.
    private func finishAutoSelective(expected: Int) throws {
        func tempDir() -> URL? {
            (try? FileManager.default.contentsOfDirectory(atPath: scratch.path))?.first { $0.hasPrefix("star_temp_") }
                .map { scratch.appendingPathComponent($0) }
        }
        try waitFor("every frame's outlier data and final image", timeout: 45 * 60, interval: 10) {
            guard let t = tempDir(), let out = try? outputFrames() else { return false }
            return ((try? frameFiles(in: t.appendingPathComponent("auto-selective-processed")).count) ?? 0) >= expected
              && ((try? frameFiles(in: out).count) ?? 0) >= expected
        }
        // let the last frame's write land
        _ = XCTWaiter.wait(for: [XCTestExpectation(description: "settle")], timeout: 10)
        completeFrames = expected
    }

    /// Waits until the video's frames are all extracted: the folder's `extraction.json` says `"complete" : true`.
    private func waitForExtraction() throws {
        guard let dir = inputFrames else { return }
        let sidecar = dir.appendingPathComponent("extraction.json")
        let deadline = Date().addingTimeInterval(600)
        while Date() < deadline {
            if let data = try? Data(contentsOf: sidecar),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               json["complete"] as? Bool == true { return }
            Thread.sleep(forTimeInterval: 0.5)
        }
        throw RunnerError("the video's frames were still being extracted after 10 minutes: \(sidecar.path)")
    }

    private func frameFiles(in dir: URL?) throws -> [String] {
        guard let dir else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: dir.path).filter {
            !$0.hasPrefix(".") && ["tif", "tiff", "jpg", "jpeg", "png"].contains(($0 as NSString).pathExtension.lowercased())
        }
    }

    /// The video's path, once the render has written it: `<outputPath>/<name>.<container>`, beside the output frames.
    private func renderedVideoFile() throws -> URL? {
        let base = try outputFrames().lastPathComponent
        return try FileManager.default.contentsOfDirectory(atPath: scratch.path)
            .first { $0.hasPrefix(base) && ["mov", "mp4", "mkv", "avi"].contains(($0 as NSString).pathExtension.lowercased()) }
            .map { scratch.appendingPathComponent($0) }
    }

    /// Processing answered Yes to the render prompt, so the render sheet opens and starts by itself with the default settings.
    /// Watched on the disk, like processing: the video exists and has stopped growing.
    private func renderOutputVideoStep() throws {
        guard rendersVideo else { throw RunnerError("the render prompt was answered No") }
        var lastSize = -1
        do {
            try waitFor("the video render to finish", timeout: 10 * 60, interval: 5) {
                guard let video = try? renderedVideoFile(),
                      let size = (try? FileManager.default.attributesOfItem(atPath: video.path))?[.size] as? Int, size > 0 else { return false }
                defer { lastSize = size }
                return size == lastSize
            }
        } catch {
            // The screenshot is the only evidence of what the sheet was showing.
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.lifetime = .keepAlways
            testCase.add(shot)
            throw error
        }
    }

    /// Copies the validator's reports and the run's config.json to `$STAR_GHERKIN_ARTIFACTS/<feature>` for CI to upload.
    private func saveArtifacts(of feature: Feature) {
        // Default: the runner's own container tmp (`~/Library/Containers/com.star-guiUITests.xctrunner/Data/tmp/gherkin-artifacts`), the only
        // place a sandboxed runner can write by default; CI uploads that directory. Only the runner writes it (the app never sees it), so it is no
        // container crossing; the scratch the app does use is outside the container (`ScratchLocation`).
        let dir = ProcessInfo.processInfo.environment["STAR_GHERKIN_ARTIFACTS"].flatMap { $0.isEmpty ? nil : $0 }
            ?? (NSTemporaryDirectory() as NSString).appendingPathComponent("gherkin-artifacts")
        let fm = FileManager.default
        let dest = URL(fileURLWithPath: dir).appendingPathComponent(feature.id)
        // The UI-test runner is sandboxed: besides its container it can write only where starUITests.entitlements allows (/private/tmp/), so a
        // directory elsewhere is skipped, not failed.
        // (CI uploads the container's tmp directory instead; see the workflow.)
        do { try fm.createDirectory(at: dest, withIntermediateDirectories: true) } catch { print("artifacts: cannot write \(dest.path): \(error)"); return }
        for name in (try? fm.contentsOfDirectory(atPath: scratch.path)) ?? [] {
            if name.hasPrefix("report-") { if fm.fileExists(atPath: dest.appendingPathComponent(name).path) { try? fm.removeItem(at: dest.appendingPathComponent(name)) }; try? fm.copyItem(at: scratch.appendingPathComponent(name), to: dest.appendingPathComponent(name)) }
            if name.hasPrefix("star_temp_"), fm.fileExists(atPath: scratch.appendingPathComponent(name).appendingPathComponent("config.json").path) {
                if fm.fileExists(atPath: dest.appendingPathComponent("config.json").path) { try? fm.removeItem(at: dest.appendingPathComponent("config.json")) }
                try? fm.copyItem(at: scratch.appendingPathComponent(name).appendingPathComponent("config.json"), to: dest.appendingPathComponent("config.json"))
            }
        }
    }

    /// The clean method the feature asked for, in the removal verifier's spelling.
    private var cleanMethod: String? {
        switch clean {
        case "auto": return "automatic:false"
        case "autoSelective": return "automatic:true"
        case "selective": return "selective"
        default: return nil
        }
    }

    // MARK: removal checks (star-removal-verify)

    /// Reports and crops go in the scratch directory as `report-removal-*`: the UI-test runner is sandboxed and cannot write into the
    /// repository (the scratch is /private/tmp/star-gherkin-<uid>/<run>, which its entitlements allow), and `saveArtifacts` copies every `report-*` entry out to the container's artifacts directory, which CI uploads.
    private func reportsDirectory() -> URL { scratch }

    private func verifierBinary() throws -> URL {
        #if os(Windows)
        let exe = "star-removal-verify.exe"
        #else
        let exe = "star-removal-verify"
        #endif
        // On Windows SwiftPM builds into .build/<triple>/release, so CI sets STAR_REMOVAL_VERIFY; this default is for local runs.
        let path = ProcessInfo.processInfo.environment["STAR_REMOVAL_VERIFY"].flatMap { $0.isEmpty ? nil : $0 }
            ?? Self.repoRoot.appendingPathComponent("trail_tools/.build/release/\(exe)").path
        guard FileManager.default.isExecutableFile(atPath: path) else {
            throw RunnerError("no star-removal-verify at \(path): run `swift build -c release --package-path trail_tools`, or set STAR_REMOVAL_VERIFY")
        }
        return URL(fileURLWithPath: path)
    }

    private func labelsFile() throws -> URL {
        guard let input = sequenceCopy else { throw RunnerError("\"I open the sequence\" has not run") }
        let labels = input.appendingPathComponent("labels.json")
        guard FileManager.default.fileExists(atPath: labels.path) else { throw RunnerError("no labels.json in the sequence: \(labels.path)") }
        return labels
    }

    /// Runs the verifier. A failing exit status fails the step with its summary and the report and crop paths.
    private func runVerifier(_ extra: [String], reportName: String) throws -> [String: Any] {
        guard let input = sequenceCopy else { throw RunnerError("\"I open the sequence\" has not run") }
        guard completeFrames != nil else { throw RunnerError("\"I process every frame\" has not run") }
        let reports = reportsDirectory()
        let crops = reports.appendingPathComponent("report-removal-\(reportName)-crops")
        let report = reports.appendingPathComponent("report-removal-\(reportName).json")
        try FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
        guard let method = cleanMethod else { throw RunnerError("no clean method step ran before the open step") }

        var args = ["--input", input.path, "--output", try outputFrames().path, "--labels", try labelsFile().path,
                    "--thresholds", Self.repoRoot.appendingPathComponent("gherkin/removal-thresholds.json").path,
                    "--clean-method", method, "--dataset", input.lastPathComponent,
                    "--skip-unmeasurable", "--report", report.path, "--crops", crops.path]
        args += extra

        let p = Process()
        p.executableURL = try verifierBinary()
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        print(text.split(separator: "\n").suffix(12).joined(separator: "\n"))
        guard p.terminationStatus == 0 else {
            throw RunnerError("star-removal-verify exited \(p.terminationStatus) for \"\((feature?.id ?? "feature"))\"\n"
                              + text.split(separator: "\n").suffix(30).joined(separator: "\n")
                              + "\nreport: \(report.path)\ncrops: \(crops.path)")
        }
        guard let json = try JSONSerialization.jsonObject(with: Data(contentsOf: report)) as? [String: Any] else {
            throw RunnerError("unreadable report \(report.path)")
        }
        return json
    }

    private func confirmedObjectCount(trailClass: String) throws -> Int {
        let data = try Data(contentsOf: try labelsFile())
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let frames = root["frames"] as? [String: [[String: Any]]] else { throw RunnerError("labels.json is not a label set") }
        return frames.values.joined().filter { ($0["class"] as? String) == trailClass && ($0["confirmed"] as? Bool) == true }.count
    }

    private func pinCount() throws -> Int {
        let data = try Data(contentsOf: Self.repoRoot.appendingPathComponent("gherkin/removal-pins.json"))
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any], let pins = root["pins"] as? [Any] else {
            throw RunnerError("removal-pins.json is not a pin list")
        }
        return pins.count
    }

    private func trailsRemoved(trailClass: String) throws {
        let expected = try confirmedObjectCount(trailClass: trailClass)
        // Per-object verdicts differ between platforms, and selective leaves most faint labelled streaks alone by design
        // (BUGS.md BUG-004, and the measurements in the result notes). automatic:true is judged by the fraction removed plus
        // pinned objects; the fraction cannot see the 1b2cb327 bug (0.78 broken vs 0.83 fixed), the pins can (43 of 43 come back).
        let pins = ["--pins", Self.repoRoot.appendingPathComponent("gherkin/removal-pins.json").path]
        var extra = ["--expect", "\(trailClass)=removed"]
        switch cleanMethod {
        case "selective": extra += ["--pins-only"] + pins
        case "automatic:true": extra += ["--aggregate"] + pins
        default: break
        }
        let report = try runVerifier(extra, reportName: "\(trailClass)s-removed")
        // not vacuous: the verifier must have looked at every confirmed object of this class
        let summary = report["summary"] as? [String: Any]
        let objects = (summary?["objects"] as? Int) ?? -1
        guard expected > 0 else { throw RunnerError("labels.json has no confirmed \(trailClass) objects: the step would check nothing") }
        guard objects == expected else {
            throw RunnerError("the verifier checked \(objects) \(trailClass) objects, labels.json has \(expected) confirmed: refusing to pass")
        }
        if cleanMethod == "automatic:true" || cleanMethod == "selective" {
            let pinned = try pinCount()
            let checked = (summary?["pinsChecked"] as? Int) ?? -1
            guard checked == pinned else { throw RunnerError("the verifier checked \(checked) pinned objects, removal-pins.json has \(pinned): refusing to pass") }
        }
        let measured = (summary?["passed"] as? Int ?? 0) + (summary?["failed"] as? Int ?? 0)
        guard measured > 0 else { throw RunnerError("no \(trailClass) object was measurable: refusing to pass") }
    }

    private func nothingElseChanged() throws {
        guard cleanMethod == "selective" else { throw RunnerError("\"nothing outside the labelled trails changed\" is only valid with the selective clean method") }
        let report = try runVerifier(["--unchanged-outside"], reportName: "unchanged-outside")
        let frames = (try frameFiles(in: try outputFrames())).count
        let covered = (report["collateral"] as? [String: Any])?.count ?? 0
        guard covered == frames, frames > 0 else { throw RunnerError("the unchanged-outside check covered \(covered) frames, Star wrote \(frames): refusing to pass") }
        guard (report["collateralStatus"] as? String) == "pass" else { throw RunnerError("the unchanged-outside check did not pass (status \(String(describing: report["collateralStatus"])))") }
    }

    private func starsPreserved() throws {
        let report = try runVerifier(["--stars"], reportName: "stars")
        let frames = (try frameFiles(in: try outputFrames())).count
        let stars = (report["stars"] as? [String: Any])?.count ?? 0
        guard stars == frames, frames > 0 else { throw RunnerError("the star check covered \(stars) frames, Star wrote \(frames): refusing to pass") }
    }

    // MARK: validation: removal_tools/star-output-verify, the one tool every client uses

    private func verifyBinary() throws -> URL {
        if let p = ProcessInfo.processInfo.environment["STAR_OUTPUT_VERIFY_PATH"], !p.isEmpty {
            guard FileManager.default.isExecutableFile(atPath: p) else { throw RunnerError("STAR_OUTPUT_VERIFY_PATH is not an executable: \(p)") }
            return URL(fileURLWithPath: p)
        }
        let exe = Self.repoRoot.appendingPathComponent("removal_tools/.build/release/star-output-verify")
        guard FileManager.default.isExecutableFile(atPath: exe.path) else {
            throw RunnerError("no validator at \(exe.path): run `swift build -c release --package-path removal_tools`, or set STAR_OUTPUT_VERIFY_PATH")
        }
        return exe
    }

    private func verify(_ args: [String]) throws {
        let p = Process()
        p.executableURL = try verifyBinary()
        p.arguments = args + ["--report", scratch.appendingPathComponent("report-\(args[0]).json").path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        let lines = text.split(separator: "\n")
        print(lines.count > 40 ? (lines.prefix(10) + ["…"] + lines.suffix(10)).joined(separator: "\n") : text)
        guard p.terminationStatus == 0 else { throw RunnerError("star-output-verify \(args[0]) failed:\n\(text)") }
    }

    /// The directory processing wrote the final frames to: `<outputPath>/<sequence name>-star-v-<version>`, beside the copy.
    private func outputFrames() throws -> URL {
        guard let input = inputFrames else { throw RunnerError("nothing has been opened") }
        let siblings = try FileManager.default.contentsOfDirectory(atPath: scratch.path)
        // directories only: the rendered video is a sibling with the same prefix
        let outDirs = siblings.filter {
            var isDir: ObjCBool = false
            return $0.hasPrefix("\(input.lastPathComponent)-star-v-")
              && FileManager.default.fileExists(atPath: scratch.appendingPathComponent($0).path, isDirectory: &isDir) && isDir.boolValue
        }
        guard outDirs.count == 1 else { throw RunnerError("expected one output directory in \(scratch.path), found \(siblings)") }
        return scratch.appendingPathComponent(outDirs[0])
    }

    /// The run's saved config.json: in the `star_temp_<name>` directory beside the input, as for the cli.
    private func configJSON() throws -> URL {
        let found = try FileManager.default.contentsOfDirectory(atPath: scratch.path)
            .filter { $0.hasPrefix("star_temp_") }
            .map { scratch.appendingPathComponent($0).appendingPathComponent("config.json") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard found.count == 1 else { throw RunnerError("expected one star_temp_*/config.json in \(scratch.path), found \(found.map(\.path))") }
        return found[0]
    }

    private func usedRequestedSettings() throws {
        let s = try requireSettings()
        try verify(["settings", "--config", try configJSON().path, "--horizon", s.horizon ? "yes" : "no",
                    "--camera", s.moving ? "moving" : "static", "--clean", s.clean])
    }

    private func everyFrameOutput() throws {
        guard let input = inputFrames, completeFrames != nil else { throw RunnerError("\"I process every frame\" has not run") }
        var args = ["frames", "--input-dir", input.path, "--output-dir", try outputFrames().path]
        if let v = sourceVideo { args += ["--video", v.path] }
        try verify(args)
    }

    private func outputKeepsFormat() throws {
        guard let input = inputFrames else { throw RunnerError("nothing has been opened") }
        try verify(["format", "--input-dir", input.path, "--output-dir", try outputFrames().path])
    }

    private func processedIn(_ mode: String) throws {
        guard let input = inputFrames else { throw RunnerError("nothing has been opened") }
        var args = ["mode", "--mode", mode, "--input-dir", input.path, "--output-dir", try outputFrames().path,
                    "--thresholds", Self.repoRoot.appendingPathComponent("removal_tools/thresholds.json").path]
        if mode == "autoSelective" { args += ["--config", try configJSON().path] }
        if ProcessInfo.processInfo.environment["STAR_GHERKIN_REPORT_ONLY"] != nil { args.append("--report-only") }
        try verify(args)
    }

    private func outputVideoMatches() throws {
        // The video is written beside the output frames, as `<outputPath>/<name>.<container>`, in the imported video's
        // settings, else Config's defaults (ProRes, 30 fps).
        let frames = try outputFrames()
        let base = frames.lastPathComponent
        let candidates = try FileManager.default.contentsOfDirectory(atPath: scratch.path).filter {
            $0.hasPrefix(base) && ["mov", "mp4", "mkv", "avi"].contains(($0 as NSString).pathExtension.lowercased())
        }
        guard candidates.count == 1 else { throw RunnerError("expected one rendered video named \(base).* in \(scratch.path), found \(candidates)") }
        try verify(["video", "--video", scratch.appendingPathComponent(candidates[0]).path, "--output-dir", frames.path,
                    "--frame-rate", "30/1", "--codec", sourceVideo == nil ? "prores" : "h264"])
    }

    /// Star's critical warnings are alerts: none may be on screen at the end.
    private func noProblems() throws {
        XCTAssertFalse(app.alerts.firstMatch.exists, "an alert is on screen: \(app.alerts.firstMatch.debugDescription)")
    }
}
