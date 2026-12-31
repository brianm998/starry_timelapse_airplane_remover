import XCTest
import AVFoundation
import SwiftUI
import Observation
import StarCore
import StarCppBridge
// The app target is named `Star`, not `star` — the lowercase name belongs to the .xcodeproj
// and to this test target.  TEST_HOST points at Star.app, so this is what links.
@testable import Star


extension StarWarning.Kind {
    /// `title` is localized, so a test asserting on it has to ask for it the same way the view
    /// does rather than hard-coding English.
    var titleForTest: String {
        StarWarning(kind: self, severity: .warning, message: "").title
    }
}


/// A real window for a test that needs AppKit to lay out or present on one. Presenting a SwiftUI alert orders its window and the alert
/// on screen even in a background-only app, and centers the window on a display as it does, so every way of moving this one keeps its
/// origin beyond all the displays (its size still changes, which is what the tests measure). The alert is centered on this window, so
/// it stays out there with it, where neither can be seen or light a display up.
final class OffDisplayWindow: NSWindow {
    static let farAway = NSRect(x: -30000, y: -30000, width: 900, height: 600)

    /// No animation on the way in or out: AppKit's window animation runs on a thread of its own and, for a window that is on
    /// no display, never finishes.  A test that shows hundreds of windows leaves hundreds of threads blocked, and a later
    /// async test waits for a thread for ever.
    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask, backing backingStoreType: NSWindow.BackingStoreType,
                  defer flag: Bool)
    {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        animationBehavior = .none
    }

    /// Lays the content out as on a display of this scale, whatever this Mac has.  Set it before the content view.
    var pinnedScale: CGFloat?
    override var backingScaleFactor: CGFloat { pinnedScale ?? super.backingScaleFactor }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override func center() {}
    override func setFrameOrigin(_ point: NSPoint) { super.setFrameOrigin(Self.farAway.origin) }
    override func setFrameTopLeftPoint(_ point: NSPoint) { super.setFrameOrigin(Self.farAway.origin) }
    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(NSRect(origin: Self.farAway.origin, size: frameRect.size), display: flag)
    }
    override func setFrame(_ frameRect: NSRect, display displayFlag: Bool, animate animateFlag: Bool) {
        super.setFrame(NSRect(origin: Self.farAway.origin, size: frameRect.size), display: displayFlag, animate: animateFlag)
    }

    /// Skips a test that needs AppKit to lay a SwiftUI dialog out on a window when this process cannot: in a job with no usable Aqua login
    /// (an ssh or node job) a hosted SwiftUI `Button` never becomes an `NSButton`, whatever the code under test does. It asks the question
    /// directly, by hosting one off screen, rather than guessing from the session.
    @MainActor static func skipUnlessSwiftUIButtonsAreHosted() throws {
        func buttons(in view: NSView) -> Int {
            view.subviews.reduce(view is NSButton ? 1 : 0) { $0 + buttons(in: $1) }
        }
        let host = NSHostingView(rootView: Button("probe") {})
        let window = OffDisplayWindow(contentRect: farAway, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        window.contentView = host
        window.setContentSize(host.fittingSize)
        window.orderFront(nil)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded()
        try XCTSkipIf(buttons(in: host) == 0, "this process cannot host SwiftUI buttons (no usable Aqua login)")
    }

    @MainActor static func assertNothingShowsOnADisplay(file: StaticString = #filePath, line: UInt = #line) {
        let shown = NSApp.windows.filter { window in
            window.isVisible && NSScreen.screens.contains { $0.frame.intersects(window.frame) }
        }
        XCTAssertEqual(shown.map(\.frame), [], "a test window is showing on a display", file: file, line: line)
    }
}

extension RunLoop {
    /// Lets SwiftUI deliver the updates a hosted view has pending.  It sleeps the whole interval, and the bar's layout tests
    /// wait hundreds of times over (every language, mode and level), so the interval is short: at 0.2 s it was most of the
    /// suite's run time.
    @MainActor func runOneTurn() { run(until: Date().addingTimeInterval(0.02)) }
}

extension XCTestCase {
    /// A model over three small frames on disk, and the directory to remove afterwards.
    @MainActor
    func threeFrameModel(configure: (inout Config) -> Void = { _ in }) async throws -> (ImageSequenceViewModel, ConfigManager, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("refinedrop-\(UUID().uuidString)")
        let seqDir = dir.appendingPathComponent("seq")
        try FileManager.default.createDirectory(at: seqDir, withIntermediateDirectories: true)
        for i in 0..<3 {
            let rep = try XCTUnwrap(NSBitmapImageRep(
              bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 24, bitsPerSample: 8,
              samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            try XCTUnwrap(rep.representation(using: .tiff, properties: [:]))
              .write(to: seqDir.appendingPathComponent(String(format: "frame_%03d.tiff", i)))
        }
        var config = Config(
          outputPath: dir.path, imageSequenceName: "seq", imageSequencePath: dir.path,
          writeOutlierGroupFiles: false, writeFramePreviewFiles: false,
          writeFrameProcessedPreviewFiles: false, writeFrameThumbnailFiles: false)
        config.useGPUForMerge = false
        let imageSequence = try ImageSequence(dirname: seqDir.path, supportedImageFileTypes: [".tiff"])
        let imageInfo = try await imageSequence.getImageInfo()
        config.set(imageInfo: imageInfo)
        configure(&config)
        let manager = ConfigManager(configFilename: dir.appendingPathComponent("c.json").path, config: config)
        let names = [0: "frame_000", 1: "frame_001", 2: "frame_002"]
        let accessor = ImageAccessor(config: config, imageSequence: imageSequence, frameIndexToBaseNameMap: names)

        let model = ImageSequenceViewModel(viewModel: nil, configManager: manager, trashLevel: 0.5, smallTrashMax: 0)
        model.set(numberOfFrames: 3)
        for i in 0..<3 {
            model.frames[i].frame = try await FrameAirplaneRemover(
              with: manager, initialConfig: config,
              width: imageInfo.imageWidth, height: imageInfo.imageHeight,
              componentsPerPixel: imageInfo.componentsPerPixel, callbacks: Callbacks(),
              imageSequence: imageSequence, atIndex: i,
              outputFilename: "\(config.outputPath)/\(config.basename)",
              baseName: "frame_00\(i)", writeOutputFiles: false, imageAccessor: accessor)
        }
        return (model, manager, dir)
    }
}
