import SwiftUI
import StarCore
import logging

@MainActor
struct InitialView: View {
    @Environment(ViewModel.self) var viewModel: ViewModel

    @State private var url1: URL? = nil
    @State private var url2: URL? = nil
    /// A file drag is in the window: the dashed drop rectangle grows from the zone to cover it.
    @State private var dropExpansion = DropExpansion()
    @State private var zoneFrame: CGRect = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    
    var body: some View {

        ZStack {

            if// let url1,
               let url2
            {
                SplitRevealVideoView(/*leftURL: url1, */rightURL: url2)
                  .background(.black)
            } else {
                // No intro video: the night-sky still, cropped (never stretched) to fill the window.
                Color.black
                  .frame(maxWidth: .infinity, maxHeight: .infinity)
                  .overlay {
                      Image(StarArt.welcomeBackground.rawValue)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .accessibilityHidden(true)
                  }
                  .clipped()
            }

            GeometryReader { geo in
                ZStack(alignment: WelcomeArt.greeterAlignment) {
                    // A background layer: above the sky and video, below all the content, taking no room from it.
                    ArtImage(.greeter)
                      .padding(WelcomeArt.greeterMargin)
                      .allowsHitTesting(false)
                    self.mainView
                      .frame(width: geo.size.width, height: geo.size.height)
                }
                  .frame(width: geo.size.width, height: geo.size.height)

                // The zone's dashed rectangle, grown to the window (inset by the zone's padding) while a drag is in it.
                let full = CGRect(origin: .zero, size: geo.size).insetBy(dx: 16, dy: 16)
                let rect = dropExpansion.expanded ? full : zoneFrame
                RoundedRectangle(cornerRadius: 8)
                  .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [5]))
                  .foregroundColor(Color.accentColor)
                  .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.15)))
                  .shadow(color: Color.accentColor.opacity(0.7), radius: 8)
                  .frame(width: rect.width, height: rect.height)
                  .position(x: rect.midX, y: rect.midY)
                  .opacity(dropExpansion.expanded ? 1 : 0)
                  .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: dropExpansion)
                  .allowsHitTesting(false)
            }
        }
          .coordinateSpace(name: "startWindow")
          .onPreferenceChange(DropZoneFrameKey.self) { zoneFrame = $0 }
          // The whole window takes the drop, so one anywhere lands.
          .onDrop(of: ["public.file-url"], isTargeted: Binding(
                    get: { dropExpansion.expanded },
                    set: { dropExpansion.targetChanged($0) })) { providers in
              dropExpansion.dropped()
              _ = handleDrop(providers: providers)
              return true
          }
          .onAppear {
              Task.detached {
/*
11_30_2024-fx3-aurora-topaz-star.mp4
11_30_2024-fx3-aurora-topaz.mp4
11_30_2024-fx3-aurora.mp4
11_30_2024-fx3.mp4
*/
                  /*
                  let _url1 = Bundle.main.url(forResource: "11_30_2024-fx3-airplanes",
                                              withExtension: "mp4")*/
                  let _url2 = Bundle.main.url(forResource: "11_30_2024-fx3-aurora-topaz-star",
                                              withExtension: "mp4")
                  Task { @MainActor in
                      //self.url1 = _url1
                      self.url2 = _url2
                  }
              }
          }
    }

    private var mainView: some View {
        @Bindable var viewModel = viewModel
        return VStack {
            Space(height: 40)
            ArtImage(.wordmark)
            Space(height: 20)
            Text(localized("ui.welcome_to_star", Config.latestVersion))
              .font(.largeTitle)
              .foregroundColor(.white)
            Space(height: 20)
            Text(localized("ui.the_starry_timelapse_airplane_remover"))
              .font(.largeTitle)
              .foregroundColor(.white)
            Space(height: 20)

            Button() {
                viewModel.showInfoDialog = true
            } label: {
                HStack {
                    ArtImage(.tileLearn)
                    Text(localized("ui.learn_about_star")).font(.largeTitle)
                }
            }
              .buttonStyle(ShrinkingButton(.clear))
              .help(localized("ui.tell_me_how_to_us_this_software")) 
            Spacer()

            FinderStyleDropZone(isTargeted: dropExpansion.expanded, onTap: loadImageSequence)
              .frame(maxWidth: 1200, maxHeight: 800)

            Spacer()
            
            HStack {

                Spacer()
                Button(action: self.loadVideoToProcess) {
                    HStack {
                        ArtImage(OpenKind.video.tileArt)
                        Text(localized("ui.load_video")).font(.largeTitle)
                    }
                }.buttonStyle(ShrinkingButton(.clear))
                  .help(localized("ui.load_a_video_to_process_make_sure_lots_of"))
                
                Spacer()
                Button(action: self.loadImageSequence) {
                    HStack {
                        ArtImage(OpenKind.sequence.tileArt)
                        Text(localized("ui.load_image_sequence")).font(.largeTitle)
                    }
                }.buttonStyle(ShrinkingButton(.clear))
                  .help(localized("ui.load_an_image_sequence_yet_to_be_processed"))
                Spacer()
                Button(action: self.loadConfig) {
                    HStack {
                        ArtImage(OpenKind.config.tileArt)
                        Text(localized("ui.load_config")).font(.largeTitle)
                    }
                }.buttonStyle(ShrinkingButton(.clear))
                  .help(localized("ui.load_a_json_config_file_from_a_previous_run"))
                Spacer()
            }
              .sheet(item: $viewModel.pendingVideoImport) { pending in
                  VideoImportSheetView(
                    pending: pending,
                    onImport: { options in
                        viewModel.pendingVideoImport = nil
                        startupWithVideoToProcess(pending.path, options: options)
                    },
                    onCancel: { viewModel.pendingVideoImport = nil })
              }
              .sheet(item: $viewModel.pendingSequenceOpen) { pending in
                  SequenceLocationSheetView(
                    pending: pending,
                    onOpen: { outputDir in
                        viewModel.pendingSequenceOpen = nil
                        startupWithSequenceDir(pending.path, outputDir: outputDir)
                    },
                    onCancel: { viewModel.pendingSequenceOpen = nil })
              }
              .sheet(isPresented: $viewModel.newReleaseSheetShowing) {
                  NewReleaseSheetView(isVisible: $viewModel.newReleaseSheetShowing,
                                      viewModel: viewModel)
              }

            // The desktop's list: a row per recent with its own ✕, each opened by what it is.
            let recent = viewModel.userPreferences.sortedSequenceList
            if !recent.isEmpty {
                Text(localized("ui.open_recent"))
                  .font(.caption)
                  .foregroundColor(.white.opacity(0.7))
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .padding(.horizontal, 40)
                  .padding(.top, 4)
                  .help(localized("ui.open_a_recently_processed_sequence"))
                RecentsListView(recent: recent,
                                onOpen: { loadRecent($0) },
                                onRemove: { viewModel.userPreferences.removeFromRecent(filename: $0) })
                  .padding(.horizontal, 40)
            }
            Space(height: 20)
        }
          .background(.clear)
    }

    func handleDrop(providers: [NSItemProvider]) -> Bool {
        if providers.count == 1 {
            let provider = providers[0]
            _ = provider.loadObject(ofClass: NSPasteboard.PasteboardType.self) {
                pasteboardItem, _ in
                if let pasteboardItem {
                    if let url = URL(string: pasteboardItem.rawValue) {
                        // The drop grants this URL for now; keep it for the next launch while it does.
                        Task { @MainActor in FolderAccess.remember(url) }

                        // handle json config files
                        // and directories full of files
                        // and later video files
                        
                        var isDir: ObjCBool = false
                        
                        if FileManager.default.fileExists(
                             atPath: url.path,
                             isDirectory: &isDir
                           ) {
                            if isDir.boolValue {
                                // startup with a new sequence dir
                                Task { @MainActor in
                                    startupWithSequenceDir(url.path)
                                }
                            } else if url.path.hasSuffix(".json") {
                                // try to parse out a config file
                                // The do/catch is INSIDE the task: it used to wrap the creation of
                                // the task, which throws nothing, so an error thrown by the work
                                // (an unreadable config, a failed load) was not caught anywhere and
                                // left the loading view up forever.
                                Task { @MainActor in
                                    do {
                                        // The drop granted only the json: under the sandbox the images and the
                                        // output folder it names need access too, as for every other way in.
                                        try FolderAccess.ensureAccess(forConfigFile: url.path)
                                        let config = try ConfigManager(configFilename: url.path)
                                        try await self.viewModel.startup(withConfig: config)
                                        self.viewModel.userPreferences.justOpened(filename: url.path)
                                    } catch {
                                        Log.e("cannot load \(url.path): \(error)")
                                        self.handle(error: "\(error)")
                                    }
                                }
                            } else {

                                /*

                                 see if this is a supported image file type and
                                 don't act like it is a video
                                 
                                 */

                                if Self.isImageFile(url.path) {
                                    // single image drops are not videos, and
                                    // also not an image sequence

                                    // startup with a new sequence dir
                                    Task { @MainActor in
                                        startupWithSequenceDir(url.deletingLastPathComponent().path())
                                    }
                                    return
                                }
                                
                                // handle video drops 
                                Task { @MainActor in
                                    startupWithVideoToProcess(url.path)
                                    //self.handle(error: "Unsupported file type \(url.path)")
                                }
                            }
                        } else {
                            Task { @MainActor in
                                self.handle(error: localized("ui.file_does_not_exist", url.path))
                            }
                        }
                    }
                }
            }
        } else if providers.count > 1  {

            // more than one file dropped.
            // grab the dirname and assume an image sequence

            _ = providers[0].loadObject(ofClass: NSPasteboard.PasteboardType.self) {
                pasteboardItem, _ in
                if let pasteboardItem {
                    if let url = URL(string: pasteboardItem.rawValue) {
                        // startup with a new sequence dir
                        Task { @MainActor in
                            startupWithSequenceDir(url.deletingLastPathComponent().path())
                        }
                    }
                }
            }
        }
        
        return false
    }

    /// Whether a dropped file is one of the frames of an image sequence rather than a video.  Whatever its case: a camera's
    /// `IMG_0001.JPG` is a frame, and used to be sent down the video path.  The same extensions the file chooser offers.
    nonisolated static func isImageFile(_ path: String) -> Bool {
        ["jpg", "jpeg", "tif", "tiff", "png"].contains(URL(fileURLWithPath: path).pathExtension.lowercased())
    }

    func handle(error: String) {
        self.viewModel.report(error: error)
        self.viewModel.imageSequence = nil
        self.viewModel.isLoadingImageSequence = false
    }
    
    func loadConfig()  {
        Log.d("load config")

        let openPanel = NSOpenPanel()
        openPanel.allowedContentTypes = [.json]
        openPanel.allowsMultipleSelection = false
        openPanel.canChooseDirectories = false
        openPanel.canChooseFiles = true
        let response = openPanel.runModal()
        if response == .OK {
            if let returnedUrl = openPanel.url
            {
                let path = returnedUrl.path
                Log.d("url path \(path)")
                FolderAccess.remember(returnedUrl)

                viewModel.eraserTask = Task.detached(priority: .userInitiated) {
                    do {
                        try await viewModel.startup(withConfigFile: path)
                        Task { @MainActor in
                            viewModel.imageSequence?.initialLoadInProgress = true
                        }
                    } catch {
                        Log.e("\(error)")
                        await MainActor.run {
                            self.handle(error: "\(error)")
                        }
                    }
                }
            }
        }
    }

    func loadVideoToProcess() {
        Log.d("load video to process")
        let openPanel = NSOpenPanel()
        //openPanel.allowedFileTypes = ["json"]
        openPanel.allowsMultipleSelection = false
        openPanel.canChooseDirectories = false
        openPanel.canChooseFiles = true
        let response = openPanel.runModal()
        if response == .OK {
            if let returnedUrl = openPanel.url {
                let path = returnedUrl.path
                Log.d("url path \(path)")
                FolderAccess.remember(returnedUrl)

                startupWithVideoToProcess(path)
            }
        }
    }
    
    func loadImageSequence() {
        Log.d("load image sequence")
        let openPanel = NSOpenPanel()
        //openPanel.allowedFileTypes = ["json"]
        openPanel.allowsMultipleSelection = false
        openPanel.canChooseDirectories = true
        openPanel.canChooseFiles = false
        let response = openPanel.runModal()
        if response == .OK {
            if let returnedUrl = openPanel.url {
                let path = returnedUrl.path
                Log.d("url path \(path)")
                FolderAccess.remember(returnedUrl)
                
                startupWithSequenceDir(path)
            }
        }
    }

    /// A video has been chosen: ask how its frames are to be written, then `startupWithVideoToProcess(_:format:)`.
    func startupWithVideoToProcess(_ path: String) {
        viewModel.pendingVideoImport = PendingVideoImport(path: path)
    }

    func startupWithVideoToProcess(_ path: String, options: VideoImportOptions) {
        viewModel.eraserTask = Task.detached(priority: .userInitiated) {
            do {
                try await viewModel.startup(withVideoToProcess: path, format: options.format,
                                            extractInBackground: options.extractInBackground,
                                            outputDir: options.outputDir)
                Task { @MainActor in
                    viewModel.imageSequence?.initialLoadInProgress = true
                    // UI-test seam (see `openSequenceFromUITestArgument`): the video lands on the sequence screen
                    if ViewModel.uiTestSkipStartupQuestions { viewModel.imageSequence?.shouldShowInitialInstructions = false }
                }
            } catch {
                Log.e("\(error)")
                await MainActor.run {
                    self.handle(error: "\(error)")
                }
            }
        }
    }

    /// A sequence has been chosen: ask where its output and working files go, then `startupWithSequenceDir(_:outputDir:)`.
    func startupWithSequenceDir(_ path: String) {
        // A dropped image grants that file, not its folder: under the sandbox the folder is asked for before anything reads it.
        guard FolderAccess.ensureAccess(to: path, writable: false) else {
            handle(error: localized("ui.folder_access_denied", path))
            return
        }
        viewModel.pendingSequenceOpen = PendingSequenceOpen(path: path)
    }

    func startupWithSequenceDir(_ path: String, outputDir: String?) {
        viewModel.eraserTask = Task.detached(priority: .userInitiated) {
            do {
                try await viewModel.startup(withNewImageSequence: path, outputDir: outputDir)
                Task { @MainActor in
                    viewModel.imageSequence?.initialLoadInProgress = true
                }
            } catch {
                Log.e("\(error)")
                await MainActor.run {
                    self.handle(error: "\(error)")
                }
            }
        }
    }

    /// How a recent entry is opened, from its path alone (the desktop's `inferOpenKind`; both read
    /// `gherkin/ui/vectors/recentOpenKinds.json`): a `.json` resumes a config, a video extension imports, anything else is a
    /// sequence folder.
    enum OpenKind: String { case config, video, sequence }

    nonisolated static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "avi", "mkv", "mpg", "mpeg"]

    nonisolated static func openKind(for path: String) -> OpenKind {
        if path.lowercased().hasSuffix(".json") { return .config }
        if videoExtensions.contains(URL(fileURLWithPath: path).pathExtension.lowercased()) { return .video }
        return .sequence
    }

    func loadRecent(_ path: String) {
        Log.d("load recent \(path)")
        switch Self.openKind(for: path) {
        case .config:
            // startup(withConfigFile:) asks for the access the config's folders need.
            viewModel.eraserTask = Task.detached(priority: .userInitiated) {
                do {
                    try await viewModel.startup(withConfigFile: path)
                    Task { @MainActor in
                        viewModel.imageSequence?.initialLoadInProgress = true
                    }
                } catch {
                    Log.e("\(error)")
                    await MainActor.run {
                        self.handle(error: "\(error)")
                    }
                }
            }
        case .video:
            guard FolderAccess.ensureAccess(to: path, writable: false) else {
                handle(error: localized("ui.folder_access_denied", path))
                return
            }
            startupWithVideoToProcess(path)
        case .sequence:
            startupWithSequenceDir(path)
        }
    }
}

/// The recents, one row each: the sequence's name (the folder, for a config.json), where it is, and a ✕ that takes just that
/// row off the list.  The desktop's `RecentFilesList`.
struct RecentsListView: View {
    let recent: [String]
    let onOpen: (String) -> Void
    let onRemove: (String) -> Void

    /// What a row is titled and where it is: a config.json is named for the folder it sits in, which names the sequence.
    static func titleAndLocation(of path: String) -> (title: String, location: String) {
        let url = URL(fileURLWithPath: path)
        if path.lowercased().hasSuffix(".json") {
            let folder = url.deletingLastPathComponent()
            return (folder.lastPathComponent, folder.deletingLastPathComponent().path)
        }
        return (url.lastPathComponent, url.deletingLastPathComponent().path)
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(recent, id: \.self) { path in
                    let text = Self.titleAndLocation(of: path)
                    HStack {
                        Button(action: { onOpen(path) }) {
                            VStack(alignment: .leading) {
                                Text(text.title)
                                  .font(.system(size: 13))
                                  .foregroundColor(.white)
                                  .lineLimit(1)
                                Text(text.location)
                                  .font(.system(size: 10))
                                  .foregroundColor(.white.opacity(0.5))
                                  .lineLimit(1)
                                  .truncationMode(.middle)
                            }
                              .frame(maxWidth: .infinity, alignment: .leading)
                              .contentShape(Rectangle())
                        }
                          .buttonStyle(.plain)
                          .accessibilityIdentifier("startup.recent.open")
                        Button(action: { onRemove(path) }) {
                            Text("\u{2715}")
                              .font(.system(size: 12))
                              .foregroundColor(.white.opacity(0.5))
                              .frame(width: 20, height: 20)
                              .contentShape(Rectangle())
                        }
                          .buttonStyle(.plain)
                          .accessibilityIdentifier("startup.recent.remove")
                          .help(localized("ui.remove_from_recent"))
                    }
                      .padding(.horizontal, 10)
                      .padding(.vertical, 6)
                      .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.12)))
                }
            }
              .padding(.vertical, 2)
        }
          .frame(maxWidth: .infinity)
          .frame(height: 220)
    }
}

import SwiftUI
@preconcurrency import AVFoundation
import AppKit

struct SplitRevealVideoView: View {
//    let leftURL: URL
    let rightURL: URL

    @StateObject private var vm: VM
    @State private var dragFraction: CGFloat = 0.25 // 0..1
    @State private var autoAnimating = true // controls pendulum motion

    private let minFraction: CGFloat = 0.25
    private let maxFraction: CGFloat = 0.35

    init(/*leftURL: URL, */rightURL: URL) {
//        self.leftURL = leftURL
        self.rightURL = rightURL
        _vm = StateObject(wrappedValue: VM(/*left: leftURL, */right: rightURL))
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                /*
                // Left video (visible on left side up to dragFraction)
                VideoLayerRepresentable(player: vm.playerLeft,
                                        revealFraction: dragFraction,
                                        maskSide: .left)
*/
                // Right video (visible on right side after dragFraction)
                VideoLayerRepresentable(player: vm.playerRight,
                                        revealFraction: 1/*dragFraction*/,
                                        maskSide: .right)

                // Divider handle
/*
                handle(in: geo.size)
                  .position(x: geo.size.width * dragFraction,
                  y: geo.size.height / 2)
                  
 */
            }
              .frame(width: geo.size.width, height: geo.size.height)
//              .position(x: geo.size.width / 2, y: geo.size.height / 2)
            // global drag gesture across the fitted area
/*
              .cursor(.resizeLeftRight)
              .gesture(
                DragGesture(minimumDistance: 0)
                  .onChanged { value in

                      if autoAnimating {
                          autoAnimating = false // stop pendulum as soon as user interacts
                      }
                      
                      let clampedX = min(max(0, value.location.x), geo.size.width)
                      dragFraction = clampedX / geo.size.width
                  }
                  )         .contentShape(Rectangle()) // Make gesture active only inside visible video frame
 */
              .onAppear {
                  vm.prepareAndPlay()
//                  startPendulum()
              }
              .onDisappear {
                  vm.teardown()
              }
        }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func startPendulum() {
        guard autoAnimating else { return }

        // Start from current value, move to opposite bound
        withAnimation(.easeInOut(duration: 2.0).repeatForever(autoreverses: true)) {
            dragFraction = (dragFraction == minFraction) ? maxFraction : minFraction
        }
    }

    
    @ViewBuilder
    private func handle(in size: CGSize) -> some View {
        Rectangle()
            .fill(Color.white.opacity(0.95))
            .frame(width: 4, height: size.height)
            .cornerRadius(2)
            .shadow(radius: 2)
            .opacity(0.333)
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Color.black.opacity(0.25), lineWidth: 0.5)
            )
    }

    /// Width / height of the first video track's displayed size (natural size with the
    /// preferred transform applied), or nil when `url` has no usable video track.
    nonisolated static func videoAspectRatio(of url: URL) async -> CGFloat? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let (naturalSize, transform) = try? await track.load(.naturalSize, .preferredTransform)
        else { return nil }
        let size = naturalSize.applying(transform)
        let w = abs(size.width)
        let h = abs(size.height)
        guard w > 0, h > 0 else { return nil }
        return CGFloat(w / h)
    }

    // MARK: - ViewModel
    /// Main-thread-only ObservableObject that manages players and aspect ratio.
    @MainActor
    final class VM: ObservableObject {
//        let playerLeft = AVPlayer()
        let playerRight = AVPlayer()
        @Published var aspectRatio: CGFloat = 16.0 / 9.0

//        private let leftURL: URL
        private let rightURL: URL

        /// Token for the end-of-item observer, so the registration can be torn
        /// down with the view rather than outliving the process.
        private var loopObserver: NSObjectProtocol?

        /// Whether the view still wants this looping.  The observer checks it
        /// before restarting: an end-of-item notification that lands after
        /// `teardown()` would otherwise call `play()` and bring the player back
        /// for the rest of the session.
        private var isActive = false

        init(/*left: URL, */right: URL) {
            //self.leftURL = left
            self.rightURL = right
            loadAspectRatio()
        }

        private func loadAspectRatio() {
            Task { [rightURL] in
                if let r = await SplitRevealVideoView.videoAspectRatio(of: rightURL) {
                    self.aspectRatio = r
                }
            }
        }

        func prepareAndPlay() {
//            let assetL = AVAsset(url: leftURL)
            let assetR = AVURLAsset(url: rightURL)
//            let itemL = AVPlayerItem(asset: assetL)
            let itemR = AVPlayerItem(asset: assetR)

  //          playerLeft.replaceCurrentItem(with: itemL)
            playerRight.replaceCurrentItem(with: itemR)

            // Use the same master clock for both players
            let masterClock = CMClockGetHostTimeClock()
//            playerLeft.masterClock = masterClock
            playerRight.sourceClock = masterClock

            observeEndOfItem(itemR)
            isActive = true

            // Seek exactly to zero before starting
            let zeroTime = CMTime(seconds: 0, preferredTimescale: 600)
            playerRight.seek(to: zeroTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isActive else { return }
//                    self.playerLeft.play()
                    self.playerRight.play()
                }
            }
        }

        /// Restart the clip when it reaches the end.
        ///
        /// Registered against the item itself.  This used to pass
        /// `player.currentItem` as the notification object, which is `nil` until
        /// `prepareAndPlay` sets an item — so it matched the end of *every*
        /// `AVPlayerItem` in the process, not just this one.
        private func observeEndOfItem(_ item: AVPlayerItem) {
            if let loopObserver { NotificationCenter.default.removeObserver(loopObserver) }
            loopObserver = NotificationCenter.default.addObserver(
              forName: .AVPlayerItemDidPlayToEndTime,
              object: item,
              queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isActive else { return }
                    // The completion-handler seek, not the bare `seek(to:)`.
                    // That one blocks the calling thread until the seek
                    // finishes, and this block runs on the main queue — so
                    // every loop of a decorative video stalled the UI for as
                    // long as the seek took.  While a sequence is processing
                    // the machine is saturated and that is a long time: a
                    // sample of a "not responding" Star had the main thread
                    // spending 100% of five seconds inside this one seek.
                    self.playerRight.seek(to: .zero,
                                          toleranceBefore: .zero,
                                          toleranceAfter: .zero) { [weak self] _ in
                        MainActor.assumeIsolated {
                            guard let self, self.isActive else { return }
                            self.playerRight.play()
                        }
                    }
                }
            }
        }

        /// Stop playing and let go of the decoder.
        ///
        /// Pausing alone left the item in place, so CoreMedia kept a full set of
        /// decode and audio-queue threads alive for the rest of the session
        /// competing with processing for the machine.
        func teardown() {
            isActive = false
//            playerLeft.pause()
            playerRight.pause()
            playerRight.replaceCurrentItem(with: nil)
            if let loopObserver {
                NotificationCenter.default.removeObserver(loopObserver)
                self.loopObserver = nil
            }
        }
    }
}

// Mark VM sendable for interaction with @Sendable contexts.
// We used @MainActor above and the class is only mutated on main, so this is safe.
extension SplitRevealVideoView.VM: @unchecked Sendable { }

// MARK: - Video layer representable

import SwiftUI
import AVFoundation
import AppKit

private enum MaskSide { case left, right, none }

private struct VideoLayerRepresentable: NSViewRepresentable {
    let player: AVPlayer
    var revealFraction: CGFloat // 0..1
    var maskSide: MaskSide

    func makeNSView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.player = player
        view.revealFraction = revealFraction
        view.maskSide = maskSide
        return view
    }

    func updateNSView(_ nsView: PlayerContainerView, context: Context) {
        nsView.player = player
        nsView.revealFraction = revealFraction
        nsView.maskSide = maskSide
    }

    // Custom NSView subclass that manages AVPlayerLayer and mask in layout()
    class PlayerContainerView: NSView {
        var playerLayer: AVPlayerLayer?
        var maskLayer: CALayer?

        var player: AVPlayer? {
            didSet {
                if oldValue !== player {
                    playerLayer?.removeFromSuperlayer()
                    playerLayer = nil
                    maskLayer = nil

                    if let player = player {
                        let pl = AVPlayerLayer(player: player)
                        pl.videoGravity = .resizeAspectFill
                        pl.masksToBounds = true
                        layer?.addSublayer(pl)
                        playerLayer = pl

                        let mask = CALayer()
                        mask.backgroundColor = NSColor.black.cgColor
                        pl.mask = mask
                        maskLayer = mask
                    }
                    needsLayout = true
                }
            }
        }

        var revealFraction: CGFloat = 1.0 {
            didSet {
                if revealFraction != oldValue {
                    needsLayout = true
                }
            }
        }

        var maskSide: MaskSide = .none {
            didSet {
                if maskSide != oldValue {
                    needsLayout = true
                }
            }
        }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer = CALayer()
            layer?.masksToBounds = true
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            wantsLayer = true
            layer = CALayer()
            layer?.masksToBounds = true
        }

        override func layout() {
            super.layout()
            guard let playerLayer = playerLayer, let maskLayer = maskLayer else { return }
            playerLayer.frame = bounds

            let width = bounds.width
            let height = bounds.height
            let clamped = min(max(0.0, revealFraction), 1.0)

            switch maskSide {
            case .left:
                maskLayer.frame = CGRect(x: 0, y: 0, width: width * clamped, height: height)
            case .right:
                let x = width * clamped
                maskLayer.frame = CGRect(x: x, y: 0, width: width - x, height: height)
            case .none:
                maskLayer.frame = bounds
            }

            if maskLayer.frame.width <= 0 || maskLayer.frame.height <= 0 {
                playerLayer.mask = nil
            } else {
                playerLayer.mask = maskLayer
            }
        }
    }
}




extension InitialView.OpenKind {
    /// The 48 pt tile shown beside the button that opens this kind (Learn about Star uses `.tileLearn`).
    var tileArt: StarArt {
        switch self {
        case .video: return .tileLoadVideo
        case .sequence: return .tileLoadSequence
        case .config: return .tileLoadConfig
        }
    }
}

/// Where the Welcome screen's pictures go; the desktop's `WelcomeArt` object has the same numbers.
enum WelcomeArt {
    static let greeterMargin: CGFloat = 16
    /// The corner the greeter stands in, behind the content (which may cover it in a small window).
    static let greeterAlignment: Alignment = .topLeading
    /// The part of art_robot_and_dog the Information dialog's banner shows, as fractions of its height.
    static let bannerTop: CGFloat = 0.30
    static let bannerBottom: CGFloat = 0.95
    static let bannerWidth: CGFloat = 680

    static var bannerHeight: CGFloat { (StarArt.robotAndDog.size.height * (bannerBottom - bannerTop)).rounded() }
}
