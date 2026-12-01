import XCTest
import AVFoundation
import SwiftUI
import Observation
import StarCore
import StarCppBridge
// The app target is named `Star`, not `star` — the lowercase name belongs to the .xcodeproj
// and to this test target.  TEST_HOST points at Star.app, so this is what links.
@testable import Star
final class NewestCompleteFrameTests: XCTestCase {
    /// A2: the newest finished frame is the highest-numbered complete one; none when none is.
    func testNewestCompleteFrame() {
        XCTAssertNil(ImageSequenceViewModel.newest(of: [Int]()))
        XCTAssertEqual(ImageSequenceViewModel.newest(of: [4]), 4)
        XCTAssertEqual(ImageSequenceViewModel.newest(of: [2, 9, 5]), 9)
        // Frames finish out of order; the highest number still wins.
        XCTAssertEqual(ImageSequenceViewModel.newest(of: Set([7, 1, 3])), 7)
        XCTAssertEqual(ProcessingFrameThumbnail.minimumSwap, 2)
    }
}

/// The heading's thumbnail swaps to a new frame only once its picture is loaded.
@MainActor
final class ProcessingThumbnailSwapTests: XCTestCase {
    /// Loads that finish when the test says so.
    @MainActor private final class Loads {
        var waiting: [URL: CheckedContinuation<NSImage?, Never>] = [:]
        func load(_ url: URL) async -> NSImage? {
            await withCheckedContinuation { waiting[url] = $0 }
        }
        func finish(_ url: URL, _ image: NSImage?) async {
            while waiting[url] == nil { await Task.yield() }
            waiting.removeValue(forKey: url)?.resume(returning: image)
        }
        func started(_ url: URL) async {
            while waiting[url] == nil { await Task.yield() }
        }
    }

    private let one = URL(fileURLWithPath: "/frames/1.jpg")
    private let two = URL(fileURLWithPath: "/frames/2.jpg")
    private let first = NSImage(size: NSSize(width: 1, height: 1))
    private let second = NSImage(size: NSSize(width: 2, height: 2))

    /// A2: the old picture stays until the new one is loaded, and a missing URL or a picture
    /// that will not load leaves it there.
    func testOldPictureStaysUntilTheNewOneIsLoaded() async {
        let loads = Loads()
        let swap = ProcessingThumbnailSwap(minimumSwap: 0, retryDelay: 0, load: { await loads.load($0) })
        XCTAssertNil(swap.shown)

        let a = Task { await swap.show(self.one) }
        await loads.finish(one, first)
        await a.value
        XCTAssertIdentical(swap.shown, first)

        let b = Task { await swap.show(self.two) }
        await loads.started(two)
        XCTAssertIdentical(swap.shown, first, "still loading the new picture")
        await loads.finish(two, second)
        await b.value
        XCTAssertIdentical(swap.shown, second)

        await swap.show(nil)
        XCTAssertIdentical(swap.shown, second)

        let c = Task { await swap.show(self.one) }
        for _ in 0..<ProcessingThumbnailSwap.attempts { await loads.finish(one, nil) }
        await c.value
        XCTAssertIdentical(swap.shown, second)
    }

    /// A load that finishes after a newer picture is up is dropped.
    func testAnOlderLoadDoesNotReplaceANewerPicture() async {
        let loads = Loads()
        let swap = ProcessingThumbnailSwap(minimumSwap: 0, retryDelay: 0, load: { await loads.load($0) })
        let a = Task { await swap.show(self.one) }
        await loads.started(one)
        let b = Task { await swap.show(self.two) }
        await loads.finish(two, second)
        await b.value
        await loads.finish(one, first)
        await a.value
        XCTAssertIdentical(swap.shown, second)
    }
}

/// The thumbnail keeps its place whatever the "Limited by" line beside it says.
@MainActor
final class ProcessingThumbnailPositionTests: XCTestCase {
    private func thumbnailFrame(status: String?) -> CGRect {
        var frame = CGRect.zero
        let panel = ProcessingModalPanel(
          framesComplete: 1, frameCount: 10, steps: [],
          showAlignment: .constant(false), stop: {}, dismiss: {},
          concurrencyContent: {
              ResourceProfileContent(
                textColor: .gray, profile: .constant(.full), isCustom: false, status: status,
                statusWidth: ResourceStatusLayout.width(), showCustom: .constant(false),
                chooseCustom: {}) { EmptyView() }
                .font(.caption)
          }
        ) { EmptyView() }
          .onPreferenceChange(ProcessingThumbnailFrameKey.self) { frame = $0 }
        let host = NSHostingView(rootView: panel.frame(width: 900, height: 600))
        let window = OffDisplayWindow(contentRect: OffDisplayWindow.farAway, styleMask: [.titled],
                                      backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        window.contentView = host
        window.orderFront(nil)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        OffDisplayWindow.assertNothingShowsOnADisplay()
        return frame
    }

    /// A1
    func testThumbnailDoesNotMoveWithTheLimitedByText() {
        defer { StarLocalization.shared.languageOverride = nil }
        for language in ["en", "de"] {
            StarLocalization.shared.languageOverride = language
            let statuses: [String?] = [nil] + ResourceStatusLayout.candidates
              + [localized("ui.use_status_limited", LimitingResource.disk("/Volumes/sp").description)]
            let frames = statuses.map { thumbnailFrame(status: $0) }
            XCTAssertEqual(frames[0].size, ProcessingFrameThumbnail.size, language)
            for (status, frame) in zip(statuses, frames) {
                XCTAssertEqual(frame.minX, frames[0].minX, accuracy: 0.5, "\(language): \(status ?? "no status")")
                XCTAssertEqual(frame.minY, frames[0].minY, accuracy: 0.5, "\(language): \(status ?? "no status")")
            }
        }
    }
}
