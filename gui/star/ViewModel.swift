import Foundation
import SwiftUI
import Cocoa
import StarCore
import logging


enum CursorStackItem {
    case literal(NSCursor)
    case method(() -> NSCursor)
}

@MainActor @Observable
public final class LoggingViewModel {
    var logs: [GUILogHandler.LogLine] = [] {
        didSet {
            if logs.count > maxGUILogLines {
                logs = Array(logs.suffix(maxGUILogLines))
            }
        }
    }

    var maxGUILogLines = 1000 // guess
    var maxGUILogLinesString = "100000" // guess
    
    // level for what is shown in the gui
    var level: Log.Level = .info

    var fileLogEnabled = false
    // level for what is written to file
    var fileLogLevel: Log.Level = .info
    
    func clearLogs() { logs = [] }

    // all current logs as one log per line in a big string
    var rawLogs: String {
        var ret: String = ""
        for log in logs {
            ret += log.logLine
            ret += "\n"
        }
        return ret
    }
}

// the overall view model
@MainActor @Observable
public final class ViewModel {

    /// How the last run ended, shown on the menu-bar wand until the menu is opened or a run starts.
    var menuBarOutcome = MenuBarOutcome()

    /// A view onto the one live copy, not a copy of it — see `UserPreferencesStore`.
    var userPreferences: UserPreferences {
        get { UserPreferencesStore.shared.preferences }
        set { UserPreferencesStore.shared.preferences = newValue }
    }

    /// The gate the horizon submission prompt is offered through, and the one-time question `ContentView` shows for it.
    let horizonSubmissionQuestion = HorizonSubmissionQuestion()

    /// Horizon submissions being packaged and uploaded, which outlive the sequence they came from.
    let horizonUploads = HorizonSubmissionUploads()

    /// The language every window is currently drawn in.
    ///
    /// Observable so that changing it redraws the UI immediately, with no relaunch. The
    /// strings themselves come from `localized(...)`, which is a plain function call and so
    /// invisible to SwiftUI's dependency tracking — the window roots hang `.id(languageCode)`
    /// off this instead, which rebuilds them wholesale. Blunt, but a language change is a rare
    /// event and this way no view can forget to observe it.
    var languageCode: String = StarLocalization.shared.currentCode

    /// Every language the Language menu offers.
    var availableLanguages: [StarLanguage] { StarLocalization.shared.languages }

    /// True when the user has not picked a language and star is following the system.
    var isFollowingSystemLanguage: Bool { userPreferences.language == nil }

    /// Switch languages. `nil` means "go back to following the system".
    func setLanguage(_ language: StarLanguage?) {
        userPreferences.language = language?.code     // persists, and sets the override
        languageCode = StarLocalization.shared.currentCode
    }

    init() {
        if let newPrefs = UserPreferences.initialize() {
            userPreferences = newPrefs
        }

        // A UI test must not meet a "new release" sheet that depends on what GitHub says today: a sheet over the start screen
        // blocks the Preferences sheet (Cmd-comma), so the gallery's preferences step never saw `preferences.close`.
        guard Self.uiTestOpenSequencePath == nil, !Self.uiTestNoReleaseCheck else { return }

        Task.detached {
            if let newRelease = await StarCore.newRelease() {
                Log.i("new release is available: \(newRelease)")
                Task { @MainActor in
                    self.newRelease = newRelease
                    self.newReleaseSheetShowing = true
                }
            }
        }
    }
    
    /// The UserDefaults key the XCUITest Gherkin runner passes (`-StarUITestOpenSequence <dir>` as a
    /// launch argument lands in the argument domain, so `UserDefaults.standard` sees it).
    static let uiTestOpenSequenceKey = "StarUITestOpenSequence"

    /// The sequence directory to open at launch, when run by the UI tests; nil in every other launch.
    static var uiTestOpenSequencePath: String? {
        UserDefaults.standard.string(forKey: uiTestOpenSequenceKey).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// `-StarUITestNoReleaseCheck YES`: no GitHub release check at launch (the runner passes it on every launch; the desktop test host's `releaseCheck = { null }`).
    static var uiTestNoReleaseCheck: Bool {
        UserDefaults.standard.bool(forKey: "StarUITestNoReleaseCheck")
    }

    /// `-StarUITestSkipStartupQuestions YES`: the opened sequence is not asked the startup questions, so a test can look at the sequence screen
    /// without processing it (the desktop client's `autoMode` does the same).
    static var uiTestSkipStartupQuestions: Bool {
        UserDefaults.standard.bool(forKey: "StarUITestSkipStartupQuestions")
    }

    /// `-StarUITestWindowSize 1400x1100`: the main window's content size in points, for the parity gallery (XCUITest cannot size a window, and the
    /// desktop client's test window is always 1400 by 1100). nil in every other launch.
    static var uiTestWindowSize: CGSize? {
        guard let text = UserDefaults.standard.string(forKey: "StarUITestWindowSize") else { return nil }
        let parts = text.split(separator: "x").compactMap { Double($0) }
        guard parts.count == 2, parts[0] > 0, parts[1] > 0 else { return nil }
        return CGSize(width: parts[0], height: parts[1])
    }

    /// `-StarUITestOpenConfig <config.json>`: a processed sequence to open at launch, as Load Config does (nil in every other launch).
    static var uiTestOpenConfigPath: String? {
        UserDefaults.standard.string(forKey: "StarUITestOpenConfig").flatMap { $0.isEmpty ? nil : $0 }
    }

    /// `-StarUITestProbes YES`: the views a test needs to find (one outlier group of the open frame) carry an identifier, which they do not otherwise.
    /// The app also traces what it did with clicks and drags (`UITestTrace`).
    static var uiTestProbes: Bool {
        UserDefaults.standard.bool(forKey: "StarUITestProbes")
    }

    /// Test seam: opens `-StarUITestOpenConfig <config.json>` the way Load Config does (`InitialView.loadConfig`), which the open panel the user
    /// picks it in is the only other way to. Does nothing without the argument, or once a sequence is open or loading.
    func openConfigFromUITestArgument() {
        guard let path = Self.uiTestOpenConfigPath, imageSequence == nil, !isLoadingImageSequence else { return }
        Log.i("UI test: opening config \(path)")
        eraserTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                try await self.startup(withConfigFile: path)
                await MainActor.run { self.imageSequence?.initialLoadInProgress = true }
            } catch {
                Log.e("\(error)")   // `openFailed` has dealt with it
            }
        }
    }

    /// Test seam: opens `-StarUITestOpenSequence <dir>` the way picking it in the open panel does
    /// (`InitialView.startupWithSequenceDir`), which puts it in `.edit` mode with the startup
    /// questions showing. The open panel is the only other way in, and an XCUITest cannot drive it.
    /// Does nothing without the argument, or once a sequence is open or loading.
    func openSequenceFromUITestArgument() {
        guard let path = Self.uiTestOpenSequencePath, imageSequence == nil, !isLoadingImageSequence else { return }
        Log.i("UI test: opening sequence \(path)")
        eraserTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                try await self.startup(withNewImageSequence: path)
                await MainActor.run {
                    self.imageSequence?.initialLoadInProgress = true
                    if Self.uiTestSkipStartupQuestions { self.imageSequence?.shouldShowInitialInstructions = false }
                }
            } catch {
                Log.e("\(error)")   // `openFailed` has dealt with it
            }
        }
    }

    /// The video to open at launch, when run by the UI tests; nil in every other launch.
    static var uiTestOpenVideoPath: String? {
        UserDefaults.standard.string(forKey: "StarUITestOpenVideo").flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Test seam: `-StarUITestSequenceLocation <dir>` does what picking the directory in "Load Image Sequence"'s open panel does
    /// (`InitialView.loadImageSequence`): raises the sheet that asks where the output and working files go.
    func openSequenceLocationFromUITestArgument() {
        guard let path = UserDefaults.standard.string(forKey: "StarUITestSequenceLocation"), !path.isEmpty,
              imageSequence == nil, !isLoadingImageSequence else { return }
        pendingSequenceOpen = PendingSequenceOpen(path: path)
    }

    /// Test seam: `-StarUITestOpenVideo <file>` does what picking the file in "Load Video"'s open panel does
    /// (`InitialView.startupWithVideoToProcess`): raises the import sheet, which asks how the frames are written.
    func openVideoFromUITestArgument() {
        guard let path = Self.uiTestOpenVideoPath, imageSequence == nil, !isLoadingImageSequence else { return }
        Log.i("UI test: opening video \(path)")
        pendingVideoImport = PendingVideoImport(path: path)
    }

//    @Environment(\.openWindow) private var openWindow
    
    func report(error: String) {
        self.showErrorAlert = true
        self.errorMessage = "\(error)"
    }

    var showErrorAlert = false
    var errorMessage: String = ""

    /// An open refused because another star has the sequence: the alert that names it and offers to open anyway.
    struct SequenceInUseNotice {
        let refusal: SequenceInUse
        let retry: @MainActor () -> Void
    }
    var sequenceInUse: SequenceInUseNotice? = nil

    /// The working folder the user chose to open anyway; used up by the claim on it.
    @ObservationIgnored private var openAnywayFolder: String?

    /// Takes a sequence's working folder for this app, before anything of it is written.
    func claimSequence(folder: String) throws -> SequenceClaim {
        let anyway = openAnywayFolder == SequenceOwnership.key(folder)
        if anyway { openAnywayFolder = nil }
        return try SequenceOwnership.claim(folder: folder, client: .gui, openAnyway: anyway)
    }

    /// The alert hands over what it was showing: by the time a button's action runs the alert may already have cleared it.
    func openSequenceAnyway(_ notice: SequenceInUseNotice) {
        sequenceInUse = nil
        openAnywayFolder = notice.refusal.folder
        notice.retry()
    }

    /// Runs a refused open again, as whoever began it would have.
    private func retryOpen(_ open: @escaping @MainActor (ViewModel) async throws -> Void) -> @MainActor () -> Void {
        { [weak self] in
            guard let self else { return }
            self.eraserTask = Task { @MainActor in
                do {
                    try await open(self)
                    self.imageSequence?.initialLoadInProgress = true
                } catch {
                    Log.e("\(error)")   // `openFailed` has dealt with it
                }
            }
        }
    }

    // MARK: - Machine warnings

    /// The most recent `StarWarning` of any severity, whether or not it was shown anywhere.
    /// The banner below is what the user actually sees for the ones that do not interrupt.
    var latestWarning: StarWarning?

    var showWarningAlert = false
    var warningTitle: String = ""
    var warningMessage: String = ""
    var warningSuggestion: String?

    /// The message and the suggestion as one block of text, for the system alert — which
    /// takes a single body string.  The suggestion gets its own paragraph because, unlike
    /// an error, there is usually something the user can actually do about it.
    var warningAlertText: String {
        guard let warningSuggestion else { return warningMessage }
        return "\(warningMessage)\n\n\(warningSuggestion)"
    }

    /// Whether the warning is up as the system alert: any with nothing to restart.
    var showSystemWarningAlert: Bool {
        get { showWarningAlert && restartableRunConfigPath == nil }
        // A dismissal arriving after a stopped run's report took this alert's place is not
        // about that report.
        set { if !newValue, restartableRunConfigPath == nil { showWarningAlert = false } }
    }

    /// Whether the warning is up as `StoppedRunSheetView`: a run that can be restarted.
    var showStoppedRunSheet: Bool {
        get { showWarningAlert && restartableRunConfigPath != nil }
        // Likewise: once another warning has replaced the report, the sheet going away must
        // not acknowledge that one unread.
        set { if !newValue, restartableRunConfigPath != nil { acknowledgeWarning() } }
    }

    /// What the alert currently on screen is about, so acknowledging it silences that
    /// condition rather than whatever happened to be reported since.
    private var alertingWarningKind: StarWarning.Kind?

    /// The `config.json` the alert's "Restart Now" button would re-open and process, when
    /// what is being reported is a run that stopped and left one behind.
    ///
    /// Lives exactly as long as the alert does: set only on the path that raises it, and
    /// cleared by `acknowledgeWarning()`.  The same alert also carries machine warnings —
    /// memory pressure, a failed write — which have no run to restart, and the button must
    /// not linger on those.
    private(set) var restartableRunConfigPath: String?

    /// Conditions the user has already been interrupted about and dismissed.
    ///
    /// These conditions are sampled for as long as they last, and `StarWarnings` re-delivers
    /// the same kind every 30 seconds, so without this the modal comes straight back after
    /// the user presses OK.  Saying it once is the whole of what a modal can usefully do; a
    /// repeat goes to the banner, the log and the run marker instead.
    private var acknowledgedWarningKinds: Set<StarWarning.Kind> = []

    // MARK: - the banner

    /// The warning the banner is showing, if any.
    ///
    /// The banner is where every warning that deliberately did *not* interrupt goes: the
    /// `warning`-severity ones, and repeats of a `critical` condition the user has already
    /// acknowledged.  Without it those only reached the log, which in a gui means nobody sees
    /// them — the whole point of a severity that does not interrupt is that there is somewhere
    /// quieter for it to go.
    private(set) var bannerWarning: StarWarning?

    /// How long the banner stays up for a condition that passes on its own.
    ///
    /// Longer than the 30 seconds `StarWarnings` waits before re-delivering the same kind, so
    /// a condition that is still happening keeps the banner alive and one that has stopped
    /// takes it down shortly afterwards.  A property rather than a constant so tests do not
    /// have to wait a minute.
    var bannerLifetime: TimeInterval = 60

    /// How the banner waits out its lifetime.  A seam for tests, which hand in a sleeper they
    /// release by hand so the restart behaviour does not depend on wall-clock timing.
    var bannerSleep: @Sendable (TimeInterval) async -> Void = { seconds in
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private var bannerExpiry: Task<Void, Never>?

    /// Show a warning in the banner, replacing whatever was there.
    ///
    /// The newest report wins: these arrive at most every 30 seconds per kind, and a banner
    /// that queued them would be showing the user a condition from several minutes ago.
    private func show(inBanner warning: StarWarning) {
        bannerWarning = warning
        bannerExpiry?.cancel()
        bannerExpiry = nil

        // A fact about the run — output that could not be written, a disk that will run out —
        // stays until the user takes it down.  It does not stop being true, and it is posted
        // once, so a banner that expired could take it away before anyone read it.
        guard warning.describesAPassingCondition, bannerLifetime > 0 else { return }

        let lifetime = bannerLifetime
        let sleep = bannerSleep
        bannerExpiry = Task { [weak self] in
            await sleep(lifetime)
            guard !Task.isCancelled else { return }
            guard let self, self.bannerWarning?.time == warning.time else { return }
            self.bannerWarning = nil
            self.bannerExpiry = nil
        }
    }

    /// The banner's Dismiss button.
    func dismissBanner() {
        bannerExpiry?.cancel()
        bannerExpiry = nil
        bannerWarning = nil
    }

    /// Route a warning to the user.
    ///
    /// Only `critical` interrupts.  A `warning` — star pausing work because the machine is
    /// busy, or the system asking for memory back — is something the user may want to know
    /// but does not need to act on, and a modal for it would train them to dismiss the modal
    /// that matters, so it goes to the banner instead.  The critical ones are memory pressure
    /// at the level where the system is about to start killing processes, and the report of a
    /// previous run that was killed.
    /// - Parameter restartableConfigPath: for a `previousRunDied` report, the config the
    ///   stopped run can be picked back up from.  Offers the alert a "Restart Now" button;
    ///   see `restartAbandonedRun()`.
    func report(warning: StarWarning, restartableConfigPath: String? = nil) {
        self.latestWarning = warning
        guard warning.severity == .critical else {
            show(inBanner: warning)
            return
        }
        guard !acknowledgedWarningKinds.contains(warning.kind) else {
            Log.i("not interrupting again for \(warning.kind.rawValue): already acknowledged")
            // Still worth saying, quietly: the condition the user acknowledged is happening
            // again, or still happening.
            show(inBanner: warning)
            return
        }
        self.warningTitle = warning.title
        self.warningMessage = warning.message
        self.warningSuggestion = warning.suggestion
        self.alertingWarningKind = warning.kind
        self.restartableRunConfigPath = restartableConfigPath
        self.showWarningAlert = true
    }

    /// Report the runs a previous session left unfinished, one critical `previousRunDied` each.
    ///
    /// For one that died inside a GPU merge, also turn GPU merge off — the machine-wide
    /// choice the Processing Settings toggle edits, so the user can turn it back on — and say
    /// so in the banner.  `turnOffGPUMerge` is a parameter so a test does not write the real
    /// preferences file.
    func reportAbandonedRuns(_ markers: [RunMarker],
                             turnOffGPUMerge: () -> Void = {
                                 UserPreferencesStore.shared.preferences.useGPUForMerge = false
                             }) {
        for marker in markers {
            Log.w("previous run did not finish: \(marker.report)")
            // The config, when the run left one star can still find, is what puts a
            // "Restart Now" button on the alert instead of only an OK.
            report(warning: marker.asWarning, restartableConfigPath: marker.restartableConfigPath)
            if marker.diedDuringGPUMerge {
                Log.w("the previous run died during a GPU merge: turning GPU merge off")
                turnOffGPUMerge()
                report(warning: marker.asGPUMergeWarning)
            }
        }
    }

    /// The alert's "Restart Now" button: re-open the sequence the stopped run was working on
    /// and carry on processing it.
    ///
    /// Everything a resume needs is already in the config that run wrote — which frames are
    /// finished is read off disk by `FrameGraphBuilder`, not remembered — so this is the
    /// ordinary re-open path with the button press that follows it made for the user.
    ///
    /// Acknowledges first: the user has acted on the report, and leaving the alert's
    /// condition unacknowledged would let a second abandoned marker put the same alert back
    /// up over the sequence that is now loading.
    func restartAbandonedRun() {
        guard let path = restartableRunConfigPath else { return }
        acknowledgeWarning()

        Log.i("restarting the run that stopped, from \(path)")

        // Detached and held in `eraserTask` for the same reason opening a config from the
        // initial view is: loading a sequence reads every frame's header and must not run on
        // the main actor, and the task has to outlive the view that started it.
        eraserTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                // false: something else was opened meanwhile, and it is not the run to restart
                guard try await self.startup(withConfigFile: path) else { return }
                await MainActor.run {
                    guard let sequence = self.imageSequence else { return }
                    // A run stopped part way through hand painting horizons resumes there
                    // instead: the open above has already put the painter back up, and
                    // processing now would run without the horizons the user asked to
                    // define.  They start it themselves once the selection is finished.
                    guard !sequence.isShowingHorizonPainter else { return }
                    sequence.restartProcessing()
                }
            } catch {
                Log.e("cannot restart \(path): \(error)")   // `openFailed` has dealt with it
            }
        }
    }

    /// The alert's OK button.  Closes it, and remembers the condition so the same one cannot
    /// put the same alert straight back up.
    ///
    /// Deliberately does not leave the same warning behind in the banner: the user has just
    /// read it and said so, and making them dismiss the same sentence twice is how a banner
    /// becomes something to click past.  A *later* report of the condition does go there.
    func acknowledgeWarning() {
        self.showWarningAlert = false
        self.restartableRunConfigPath = nil
        if let kind = alertingWarningKind {
            acknowledgedWarningKinds.insert(kind)
            alertingWarningKind = nil
        }
    }

    var showCloseConfirmation = false
    var closeConfirmationMessage: String = ""
    var closeConfirmationAction: (() -> Void)?
    /// The label of the question's confirm button: "Stop and Close", or "Stop and Open" when it is File ▸ Open that would interrupt.
    var closeConfirmationConfirmKey = "ui.stop_and_close"

    /// What File ▸ Open can open.
    enum OpenKind { case imageSequence, video, config }

    /// File ▸ Open Image Sequence…, Open Video…, Resume from config.json…: ask what to open, behind the same work-in-progress question
    /// as Close, since opening replaces the sequence that is open (M3 of the parity plan; the desktop client has always had these items,
    /// and now asks too).  Asked before the file chooser, so no one picks a file to be refused.
    func requestOpen(_ kind: OpenKind) {
        guard let seq = imageSequence, seq.hasPendingWork else {
            chooseSourceToOpen(kind)
            return
        }
        closeConfirmationMessage = localized("ui.work_in_progress.opening", seq.pendingWorkDescription)
        closeConfirmationConfirmKey = "ui.stop_and_open"
        closeConfirmationAction = { [weak self] in self?.chooseSourceToOpen(kind) }
        showCloseConfirmation = true
    }

    /// Test seam: `-StarUITestChoosePath <path>` is what File ▸ Open's panel answers with, since an open panel cannot be driven; nil in
    /// every other launch.
    static var uiTestChosenPath: String? {
        UserDefaults.standard.string(forKey: "StarUITestChoosePath").flatMap { $0.isEmpty ? nil : $0 }
    }

    private func chooseSourceToOpen(_ kind: OpenKind) {
        if let path = Self.uiTestChosenPath {
            openChosen(kind, path: path)
            return
        }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        switch kind {
        case .imageSequence:
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
        case .video:
            panel.canChooseDirectories = false
            panel.canChooseFiles = true
        case .config:
            panel.allowedContentTypes = [.json]
            panel.canChooseDirectories = false
            panel.canChooseFiles = true
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        FolderAccess.remember(url)
        openChosen(kind, path: url.path)
    }

    func openChosen(_ kind: OpenKind, path: String) {
        // What is chosen replaces the open sequence: close it the way File ▸ Close does, back to the start screen, which is
        // where the sheets that ask about a video or a sequence are shown.  So does giving up on one still loading.
        abandonOpenSource()
        switch kind {
        case .imageSequence:
            pendingSequenceOpen = PendingSequenceOpen(path: path)
        case .video:
            pendingVideoImport = PendingVideoImport(path: path)
        case .config:
            eraserTask = Task.detached(priority: .userInitiated) { [weak self] in
                guard let self else { return }
                do {
                    try await self.startup(withConfigFile: path)
                    await MainActor.run { self.imageSequence?.initialLoadInProgress = true }
                } catch {
                    Log.e("\(error)")   // `openFailed` has dealt with it
                }
            }
        }
    }
    
    var showInfoDialog = false
    var currentInfoType: InfoType = .about

    var isLoadingImageSequence = false

    /// Which load is the current one. Every load takes the next number and Cancel takes one too, so
    /// a load that finishes under an older number was cancelled (or replaced) while it ran and its
    /// result is dropped instead of being made the open sequence. The load itself cannot be
    /// interrupted part way - it is reading frames - but nothing it produces is used afterwards.
    private var loadGeneration = 0

    private func beginLoad() -> Int {
        loadGeneration += 1
        isProbingImageSequence = false
        isExtractingImageSequence = false
        return loadGeneration
    }

    /// The one way an open fails: back to the start screen with the error.  A load that was cancelled or replaced while it ran
    /// (an older `generation`) is only logged, so that it cannot touch whatever was opened after it.
    private func openFailed(_ error: Error, generation: Int, retry: @escaping @MainActor () -> Void) {
        guard generation == loadGeneration else {
            Log.i("a cancelled sequence load failed; ignoring it: \(error)")
            return
        }
        if let refusal = error as? SequenceInUse {
            sequenceInUse = SequenceInUseNotice(refusal: refusal, retry: retry)
        } else {
            report(error: "\(error)")
        }
        // one that got as far as being the open sequence (or was open underneath) is stopped, not just dropped
        if imageSequence != nil { unloadSequence() }
        isLoadingImageSequence = false
        loadingImageSequenceFilename = nil
    }

    /// Stops the video import in flight, if there is one.  StarCore's `decodeVideo` and `startVideoExtraction` stop
    /// ffmpeg and take back the frames folder they made when their task is cancelled, so cancelling the task is all it
    /// takes: without it the decode ran on to the end and left the folder behind (the daemon behind the Kotlin client
    /// has always cancelled it).
    private var cancelVideoImport: (() -> Void)?
    /// Counts the video imports begun, so that one that has been replaced leaves the newer one's state alone.
    private var videoImportNumber = 0

    /// The Cancel button of the loading view.
    func cancelLoading() {
        loadGeneration += 1
        cancelVideoImport?()
        cancelVideoImport = nil
        isProbingImageSequence = false
        isExtractingImageSequence = false
        isLoadingImageSequence = false
        loadingImageSequenceFilename = nil
        imageSequence = nil
    }

    /// Another source replaces the one that is open or still loading: close the first, and Cancel the second.
    private func abandonOpenSource() {
        if imageSequence != nil { unloadSequence() }
        if isLoadingImageSequence { cancelLoading() }
    }

    /// Whether a load that began as `generation` has been cancelled or superseded; if so, what it
    /// built is stopped and discarded.
    private func discardIfCancelled(_ generation: Int, _ built: ImageSequenceViewModel) -> Bool {
        guard generation != loadGeneration else { return false }
        Log.i("a cancelled sequence load finished; discarding it")
        built.stopProcessing()
        built.stopVideo()
        built.disable()
        built.sequenceClaim?.release()
        return true
    }
    var isProbingImageSequence = false
    var isExtractingImageSequence = false
    var loadingImageSequenceFilename: String?

    var numberLoaded = 0
    var amountLoaded = 0.0      // 0.0...1.0

    var numberExtracted = 0
    var amountExtracted = 0.0 // 0.0...1.0
    
    //var backgroundColor = Color(red: 0.4, green: 0.4, blue: 0.4)
    var backgroundColor = ViewModel.defaultBackgroundColor

    static let defaultBackgroundColor = Color(red: 0.1, green: 0.1, blue: 0.1)

    //var backgroundColor: Color = .gray
    //var backgroundColor: Color = .black

    var imageSequence: ImageSequenceViewModel?

    /// Which secondary windows are open (D11): the Window menu opens or closes each.
    var secondaryWindows = SecondaryWindowState()

    var eraserTask: Task<(),Never>?
    
    var cursor: NSCursor = .arrow

    var cursorStack: [CursorStackItem] = []

    var newRelease: GitHubRelease? = nil
    var newReleaseSheetShowing = false
    /// The "Load Video from URL…" sheet on the start screen.
    var downloadVideoModel: DownloadVideoModel? = nil

    /// Raises the download sheet, on the folder last saved into or `~/Movies`.  A finished download closes it and goes into the import
    /// flow as a chosen file would.  A test passes its own `downloader`, so no network is used.
    func openVideoDownload(downloader: @escaping VideoDownloader = { link, folder, progress in
        try await VideoDownload.download(from: link, toDirectory: folder, progress: progress)
    }) {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first?.path ?? NSHomeDirectory()
        downloadVideoModel = DownloadVideoModel(
          folder: userPreferences.lastDownloadFolder ?? movies,
          downloader: downloader,
          onFinished: { [weak self] path in
              guard let self else { return }
              self.userPreferences.lastDownloadFolder = (path as NSString).deletingLastPathComponent
              self.downloadVideoModel = nil
              self.startupWithVideoToProcess(path)
          })
    }

    /// A video has been chosen: raise the sheet that asks how its frames are to be written.
    func startupWithVideoToProcess(_ path: String) {
        pendingVideoImport = PendingVideoImport(path: path)
    }

    /// "Get help with a problem": its dialog while it is open, a sheet on the window itself so it shows in every mode.
    var helpRequest: HelpRequestViewModel? = nil

    func openHelpRequest() {
        guard helpRequest == nil else { return }
        helpRequest = HelpRequestViewModel(onClose: { [weak self] in self?.helpRequest = nil })
    }

    /// A sequence whose frames were deleted after a render, shown over the start screen in place of opening it (`CleanedUpSequenceView`).
    var cleanedUpSequence: CleanedUpSequence? = nil

    /// The render sheet was closed after a Delete: the sequence is closed and the plain start screen shows.  No panel: the user just finished.
    func sequenceWasCleanedUp() {
        // the frames were saved before the delete: saving again would write back into the emptied folders
        unloadSequence(flushingSaves: false)
    }

    /// The cleaned-up panel's Close.
    func closeCleanedUpSequence() { cleanedUpSequence = nil }

    /// The cleaned-up panel's Reveal Video: the video the frames were extracted from.
    func revealCleanedUpVideo() {
        guard let video = cleanedUpSequence?.sourceVideoPath else { return }
        revealInFinder(path: video)
    }

    /// The cleaned-up panel's Import Video Again: the same sheet File ▸ Open Video… raises.
    func reimportCleanedUpVideo() {
        guard let sequence = cleanedUpSequence, sequence.canImportAgain, let video = sequence.sourceVideoPath else { return }
        cleanedUpSequence = nil
        pendingVideoImport = PendingVideoImport(path: video)
    }

    /// Whether a saved config is one whose frames were deleted after a render; if so, puts its panel up and says the open is done.
    /// Reading the config is all it takes, and nothing of the sequence is opened: `FrameSourceFactory.open` would fail on the missing folder.
    private func showCleanedUpPanel(ifConfigAt path: String) -> Bool {
        guard let config = try? Config.read(fromJsonFilename: path),
              let cleaned = CleanedUpSequence.of(config: config, configPath: path) else { return false }
        abandonOpenSource()
        cleanedUpSequence = cleaned
        return true
    }

    /// A video the user has chosen but not yet said how to decode; the initial view asks.
    var pendingVideoImport: PendingVideoImport? = nil

    /// An image sequence waiting on the sheet that asks where its output and working files go.
    var pendingSequenceOpen: PendingSequenceOpen? = nil

    var showUserPreferencesSheet = false

    /// One of the dialogs `ContentView` shows over the sequence is up.  The banner and the upload
    /// indicator are not dialogs.
    var isAppDialogUp: Bool {
        showUserPreferencesSheet || helpRequest != nil || horizonSubmissionQuestion.isShowing
          || showInfoDialog || showErrorAlert || showCloseConfirmation
          || showSystemWarningAlert || showStoppedRunSheet || sequenceInUse != nil
    }

    func pushCursor(_ cursor: NSCursor) {
        cursorStack.append(.literal(cursor))
        self.cursor = cursor
    }

    func pushCursor(_ cursorMethod: @escaping () -> NSCursor) {
        cursorStack.append(.method(cursorMethod))
        self.cursor = cursorMethod()
    }

    // makes sure the showing cursor is still valid after any kind of change happens
    func refreshCursor() {
        if let lastCursor = cursorStack.last {
            switch lastCursor {
            case .literal(let cursor):
                self.cursor = cursor
            case .method(let cursorMethod):
                self.cursor = cursorMethod()
            }
        } else {
            // fallback
            self.cursor = .arrow
        }
    }

    func popCursor() {
        if cursorStack.count > 0 {
            cursorStack.removeLast()
        }
        refreshCursor()
    }

    /// The last closed sequence's writing out, after which another star may have it.
    @ObservationIgnored private(set) var closingSequence: Task<Void, Never>?

    // prepare for another sequence
    func unloadSequence(flushingSaves: Bool = true) {
        // the closed sequence's cached reference statistics are not the next one's
        Task { await ReferenceHorizonStatsRegistry.shared.removeAll() }
        // Dropping the view model is not stopping it: a run in flight kept going against the
        // shared frame-graph builder (and wrote into the closed sequence's folders), video playback
        // kept its task and its prefetched frames, and the App Nap activity that keeps the Mac
        // awake for a run was never ended, because `deinit` is not reliably called.
        if let closing = imageSequence {
            closing.stopProcessing()
            closing.cancelVideoRender()
            closing.stopVideo()
            closing.disable()
            // What the user changed in the last few seconds is still waiting for its save: write it out in the
            // background, so the window is gone at once and the edits are not (they were lost here before).
            // Then let go of its homography.db connection (3 descriptors); a straggler reopens it.
            closingSequence = Task {
                if flushingSaves { await closing.flushSaves() }
                do { try await closing.config.flush() } catch { Log.e("could not save the config: \(error)") }
                await closing.config.homographyDatabase.close()
                // only now that nothing of it is left to write
                closing.sequenceClaim?.release()
            }
        }
        imageSequence = nil
        // A submission still being packaged reads the sequence's files: access is given up when it has them.
        if horizonUploads.packaging == 0 {
            FolderAccess.releaseAll()
        } else {
            horizonUploads.packagingEnded = { [weak self] in
                if self?.imageSequence == nil { FolderAccess.releaseAll() }
            }
        }
        cursorStack = []
        cursor = .arrow
        frameGraphViewModel.reset()
        // A condition the user acknowledged about the sequence they just closed should not
        // stay acknowledged for the next one, and a banner about it should not still be up.
        acknowledgedWarningKinds = []
        alertingWarningKind = nil
        dismissBanner()
    }

    /// Open a sequence from a config file star wrote on an earlier run — Load Config, Open
    /// Recent, or a dropped `.json`.
    ///
    /// This and `startup(withConfig:)` are the two ways a sequence is *re*-opened, and both
    /// go through `raiseReopenStep`: the config already carries the answers the startup
    /// questionnaire asks for, so what there is left to tell the user is how far the last
    /// run got and what to do about it — unless it also carries a hand-painted horizon
    /// selection that was never finished, which comes first.
    /// `startup(withNewImageSequence:)` deliberately does neither — it builds a fresh
    /// config, so it has the questionnaire's questions to ask instead.
    /// - Returns: whether this config's sequence became the open one (false for a cleaned-up sequence, or a load cancelled or replaced).
    @discardableResult
    func startup(withConfigFile jsonConfigFilename: String) async throws -> Bool {
        if showCleanedUpPanel(ifConfigAt: jsonConfigFilename) { return false }
        isLoadingImageSequence = true
        loadingImageSequenceFilename = jsonConfigFilename
        let generation = beginLoad()

        do {
            // Under the sandbox the config.json alone is not enough: the images and the output folder it names have to be reachable
            // too (a bookmark from the launch that made them, or a panel).  Nothing here when not sandboxed.
            try FolderAccess.ensureAccess(forConfigFile: jsonConfigFilename)

            numberLoaded = 0
            amountLoaded = 0.0

            let imageSequenceViewModel = try await ImageSequenceViewModel(
              viewModel: self, 
              withConfig: jsonConfigFilename
            ) { [weak self]
                numberLoaded,
                amountLoaded in
            
                guard let self else { return }
            
                Task { @MainActor in
                    guard generation == self.loadGeneration else { return }
                    if amountLoaded != 0 {
                        self.amountLoaded = amountLoaded
                    }
                    if numberLoaded != 0 {
                        self.numberLoaded = numberLoaded
                    }
                }
            }
            if discardIfCancelled(generation, imageSequenceViewModel) { return false }
            imageSequence = imageSequenceViewModel
            imageSequenceViewModel.applyUserPreferences()
            raiseReopenStep(for: imageSequenceViewModel)
            isLoadingImageSequence = false
            loadingImageSequenceFilename = nil
            self.userPreferences.justOpened(filename: jsonConfigFilename)
            return true
        } catch {
            openFailed(error, generation: generation,
                       retry: retryOpen { try await $0.startup(withConfigFile: jsonConfigFilename) })
            throw error
        }
    }

    /// What a re-opened sequence shows first.
    ///
    /// Normally the progress panel — how far the last run got, and the one thing left to do
    /// about it.  But a sequence whose hand-painted horizon selection was never finished has
    /// something to do *before* that: the frames the user asked to paint are still waiting,
    /// and a run started now would quietly fall back to the automatic horizon detection they
    /// declined.  So that picks up where it stopped instead, and the progress panel waits
    /// until the selection is done and the startup flow reaches its own removal step.
    private func raiseReopenStep(for sequence: ImageSequenceViewModel) {
        if sequence.resumeStartupHorizonSelectionIfUnfinished() { return }
        sequence.sequenceProgressModalShowing = true
    }

    /// Open a sequence from a config file that has already been parsed.  See
    /// `startup(withConfigFile:)` for why this takes the same re-open step too.
    func startup(withConfig config: ConfigManager) async throws {
        if let cleaned = CleanedUpSequence.of(config: config.config(), configPath: config.config().jsonPath(named: config.jsonFilename())) {
            abandonOpenSource()
            cleanedUpSequence = cleaned
            return
        }
        isLoadingImageSequence = true
        loadingImageSequenceFilename = config.config().imageSequenceDirname
        let generation = beginLoad()

        do {
            numberLoaded = 0
            amountLoaded = 0.0
        
            let imageSequenceViewModel = try await ImageSequenceViewModel(
              viewModel: self, 
              with: config
            ) { [weak self] numberLoaded, amountLoaded in
                guard let self else { return }
                Task { @MainActor in
                    guard generation == self.loadGeneration else { return }
                    if amountLoaded != 0 {
                        self.amountLoaded = amountLoaded
                    }
                    if numberLoaded != 0 {
                        self.numberLoaded = numberLoaded
                    }
                }
            }
            if discardIfCancelled(generation, imageSequenceViewModel) { return }
            imageSequence = imageSequenceViewModel
            imageSequenceViewModel.applyUserPreferences()
            raiseReopenStep(for: imageSequenceViewModel)
            loadingImageSequenceFilename = nil
            isLoadingImageSequence = false
            // listed as soon as the load began (`recordRecent`); InitialView records it again once it is over
        } catch {
            openFailed(error, generation: generation, retry: retryOpen { try await $0.startup(withConfig: config) })
            throw error
        }
    }

    /// Put a sequence's config.json on Open Recent.  Called as soon as there is one on disk, before the frames are loaded, so that a
    /// sequence whose load is stopped, or quit during, is still listed.  Recording it again only moves when it was last opened.
    /// Nothing is recorded while there is no file.
    func recordRecent(_ configManager: ConfigManager) {
        let filename = configManager.jsonFilename()
        // A bare name lives in the sequence's temp output directory; anything else already says where it is.
        let path = filename.contains("/") ? filename : configManager.config().jsonPath(named: filename)
        guard FileManager.default.fileExists(atPath: path) else { return }
        userPreferences.justOpened(filename: path)
    }

    func startup(withNewImageSequence imageSequenceDirname: String,
                 and videoInfo: VideoInfo? = nil,
                 frameSource: FrameSource? = nil,
                 outputDir: String? = nil) async throws
    {
        isLoadingImageSequence = true
        loadingImageSequenceFilename = imageSequenceDirname
        let generation = beginLoad()

        do {
            // XXX check to see if we should create previews here
            numberLoaded = 0
            amountLoaded = 0.0
        
            let imageSequenceViewModel =
              try await ImageSequenceViewModel(
                viewModel: self, 
                withNewImageSequence: imageSequenceDirname,
                and: videoInfo,
                frameSource: frameSource,
                outputDir: outputDir
              ) { numberLoaded, amountLoaded in
                Task { @MainActor in
                    guard generation == self.loadGeneration else { return }
                    if amountLoaded != 0 {
                        self.amountLoaded = amountLoaded
                    }
                    if numberLoaded != 0 {
                        self.numberLoaded = numberLoaded
                    }
                }
            }
            if discardIfCancelled(generation, imageSequenceViewModel) { return }
            imageSequence = imageSequenceViewModel
            imageSequenceViewModel.applyUserPreferences()
            isLoadingImageSequence = false
            loadingImageSequenceFilename = nil
            if let configManager = imageSequence?.config {
                try configManager.save()
                recordRecent(configManager)
            }
        } catch {
            openFailed(error, generation: generation, retry: retryOpen {
                try await $0.startup(withNewImageSequence: imageSequenceDirname, and: videoInfo, outputDir: outputDir)
            })
            throw error
        }
    }

    /// `outputDir`, when the user chose one, is where the frames, the output and the working files go (the frames in a folder named for the
    /// video inside it), instead of beside the video.
    func startup(withVideoToProcess path: String, format: FrameDecodeFormat = .tiff16, extractInBackground: Bool = false,
                 outputDir: String? = nil) async throws {
        isLoadingImageSequence = true
        let generation = beginLoad()
        videoImportNumber += 1
        let importNumber = videoImportNumber

        isProbingImageSequence = true
        // A failed or cancelled import leaves neither "Examining video" nor the extraction ring up for the next load to show.
        // Not once something else has been loaded: those are then the newer load's.
        defer {
            if importNumber == videoImportNumber {
                isProbingImageSequence = false
                isExtractingImageSequence = false
                cancelVideoImport = nil
            }
        }

        do {
            // before the first frame is written; the sequence then takes a claim of its own
            let extractionClaim = try claimSequence(folder: SequenceOwnership.workingFolder(
                forVideoAt: path, framesParent: outputDir, outputPath: outputDir))
            defer { extractionClaim.release() }

            if extractInBackground {
                // Go to the main screen once the first frame is out; the rest are extracted while the sequence is open.  Extraction
                // belongs to the source, which the sequence's view model holds and stops when it closes.
                let extraction = Task.detached() {
                    try await startVideoExtraction(named: path, format: format, framesParentFolder: outputDir)
                }
                cancelVideoImport = { extraction.cancel() }
                let (source, videoInfo) = try await extraction.value
                guard generation == loadGeneration else { source.stop(); return }
                isProbingImageSequence = false
                cancelVideoImport = nil
                try await startup(withNewImageSequence: source.outputFolder, and: videoInfo, frameSource: source, outputDir: outputDir)
                return
            }

            let decoding = Task.detached() {
                try await decodeVideo(named: path, format: format, framesParentFolder: outputDir) { currentFrame, totalFrames, outputDir in
                    Task { @MainActor in
                        guard generation == self.loadGeneration else { return }
                        self.isExtractingImageSequence = true
                        self.isProbingImageSequence = false
                        self.numberExtracted = currentFrame
                        self.amountExtracted = totalFrames > 0 ? Double(currentFrame) / Double(totalFrames) : 0

                        // XXX make a preview here
                        /*
                         XXX because have no config,
                             we don't know where the previews and thumbnails should go
                             or what size they should be
                         XXX
                         */
                    }
                }
            }
            cancelVideoImport = { decoding.cancel() }
            let (frames, videoInfo) = try await decoding.value

            Log.d("frames in \(frames)")

            // Cancelled while the video was being taken apart: do not go on to open what came out.
            guard generation == loadGeneration else { return }
            isExtractingImageSequence = false
            cancelVideoImport = nil
            try await startup(withNewImageSequence: frames, and: videoInfo, outputDir: outputDir)
        } catch is CancellationError {
            // The user pressed Cancel (`cancelLoading`); the decode took back what it had made.
            Log.i("video import cancelled")
        } catch {
            openFailed(error, generation: generation, retry: retryOpen {
                try await $0.startup(withVideoToProcess: path, format: format, extractInBackground: extractInBackground,
                                     outputDir: outputDir)
            })
            throw error
        }
    }
}
