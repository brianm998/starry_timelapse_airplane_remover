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
          showAlignment: .constant(false), stop: {}, dismiss: {}, openSettings: {},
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
        // No window: layout alone places the thumbnail, and nothing can show on a display.
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        return frame
    }

    /// A1
    func testThumbnailDoesNotMoveWithTheLimitedByText() {
        defer { StarLocalization.shared.languageOverride = nil }
        for language in ["en", "de"] {
            StarLocalization.shared.languageOverride = language
            let statuses: [String?] = [nil] + ResourceStatusLayout.candidates
              + ["/Volumes/sp", "/Volumes/A rather long name for an external backup volume"].map {
                  localized("ui.use_status_limited", LimitingResource.disk($0).description)
              }
            let frames = statuses.map { thumbnailFrame(status: $0) }
            XCTAssertEqual(frames[0].size, ProcessingFrameThumbnail.size, language)
            for (status, frame) in zip(statuses, frames) {
                XCTAssertEqual(frame.minX, frames[0].minX, accuracy: 0.5, "\(language): \(status ?? "no status")")
                XCTAssertEqual(frame.minY, frames[0].minY, accuracy: 0.5, "\(language): \(status ?? "no status")")
            }
        }
    }
}

/// The flipbook's segment: the longest contiguous run of complete frames.
final class LongestCompleteRunTests: XCTestCase {
    private func run(_ indexes: [Int], cap: Int = 120) -> [Int] {
        ImageSequenceViewModel.longestRun(of: indexes, cap: cap)
    }

    /// The desktop's `ProcessingStatusTest` has the same cases.
    func testLongestCompleteRun() {
        XCTAssertEqual(run([]), [])
        XCTAssertEqual(run([4]), [4])
        XCTAssertEqual(run([7, 5, 6]), [5, 6, 7], "unordered")
        XCTAssertEqual(run([0, 1, 4, 5, 6, 9]), [4, 5, 6], "the longest, not the newest, not from 0")
        XCTAssertEqual(run([8, 9, 2, 3]), [2, 3], "the earliest on a tie")
        XCTAssertEqual(run([1, 2, 4, 5]), [1, 2])
        XCTAssertEqual(run([1, 2, 4, 5, 3]), [1, 2, 3, 4, 5], "two runs merging")
        XCTAssertEqual(run(Array(0..<200)), Array(80..<200), "the last 120")
        XCTAssertEqual(run([0, 1, 2, 3], cap: 2), [2, 3])
        XCTAssertEqual(ProcessingFlipbook.capacity, 120)
        XCTAssertEqual(ProcessingFlipbook.framesPerSecond, 12)
        XCTAssertEqual(ProcessingFlipbook.loadInterval, 0.25)
    }
}

@MainActor
final class ProcessingFlipbookTests: XCTestCase {
    /// Pictures by frame number, with a record of what was asked for.
    @MainActor private final class Pictures {
        var asked: [Int] = []
        var failing: Set<Int> = []
        private var made: [Int: NSImage] = [:]
        func picture(_ n: Int) -> NSImage {
            if let image = made[n] { return image }
            let image = NSImage(size: NSSize(width: 1, height: 1))
            made[n] = image
            return image
        }
        func load(_ url: URL) async -> NSImage? {
            let n = Int(url.lastPathComponent)!
            asked.append(n)
            return failing.contains(n) ? nil : picture(n)
        }
    }

    private func urls(_ frames: [Int]) -> [URL] {
        frames.map { URL(fileURLWithPath: "/frames/\($0)", isDirectory: false) }
    }

    private func flipbook(_ pictures: Pictures) -> ProcessingFlipbook {
        ProcessingFlipbook(retryDelay: 0, load: { await pictures.load($0) })
    }

    private func loadAll(_ book: ProcessingFlipbook) async {
        for _ in 0..<1000 {
            if await !book.loadNext() { return }
        }
        XCTFail("still loading")
    }

    func testPlaysInOrderWrappingAndKeepsItsPlaceAsItGrows() async {
        let pictures = Pictures()
        let book = flipbook(pictures)
        book.setSegment(urls([5, 6, 7]))
        await book.loadNext()
        XCTAssertNil(book.shown, "one picture is no loop")
        await loadAll(book)
        XCTAssertIdentical(book.shown, pictures.picture(5))
        book.advance()
        XCTAssertIdentical(book.shown, pictures.picture(6))

        // grows at both ends
        book.setSegment(urls([4, 5, 6, 7, 8]))
        XCTAssertIdentical(book.shown, pictures.picture(6))
        await loadAll(book)
        XCTAssertEqual(pictures.asked, [5, 6, 7, 4, 8], "only the new ones are loaded")
        for expected in [7, 8, 4, 5] {
            book.advance()
            XCTAssertIdentical(book.shown, pictures.picture(expected))
        }
    }

    func testDropsWhatLeftTheRunAndHoldsNoMoreThanItsCapacity() async {
        let pictures = Pictures()
        let book = flipbook(pictures)
        book.setSegment(urls(Array(0..<130)))
        await loadAll(book)
        XCTAssertEqual(book.loadedCount, 120)
        XCTAssertIdentical(book.shown, pictures.picture(10))
        book.setSegment(urls(Array(11..<131)))
        XCTAssertEqual(book.loadedCount, 119)
        XCTAssertIdentical(book.shown, pictures.picture(11), "the one shown left")
        await loadAll(book)
        XCTAssertEqual(book.loadedCount, 120)
        book.setSegment([])
        XCTAssertEqual(book.loadedCount, 0)
        XCTAssertNil(book.shown)
    }

    func testAFailedLoadIsRetriedAfterTheOthersAndGivenUp() async {
        let pictures = Pictures()
        pictures.failing = [1]
        let book = ProcessingFlipbook(retryDelay: 3600, load: { await pictures.load($0) })
        book.setSegment(urls([1, 2, 3]))
        await loadAll(book)
        XCTAssertEqual(pictures.asked, [1, 2, 3], "not retried before it is due")

        pictures.asked = []
        let eager = flipbook(pictures)
        eager.setSegment(urls([1]))
        await loadAll(eager)
        XCTAssertEqual(pictures.asked.count, ProcessingFlipbook.attempts)
    }

    func testRunLoadsOneAtATimeThrottledAndStopsWhenCancelled() async {
        let pictures = Pictures()
        var loadWaits = 0
        let book = ProcessingFlipbook(
          retryDelay: 0,
          load: { await pictures.load($0) },
          sleep: { seconds in
              if seconds == ProcessingFlipbook.loadInterval { loadWaits += 1 }
              try await Task.sleep(nanoseconds: 1_000_000)
          })
        book.setSegment(urls(Array(0..<100)))

        // hidden, or switched off
        await book.run(playing: false)
        XCTAssertEqual(pictures.asked, [])

        let task = Task { await book.run(playing: true) }
        while pictures.asked.count < 4 { await Task.yield() }
        XCTAssertLessThanOrEqual(pictures.asked.count, loadWaits + 1, "a wait between loads")
        task.cancel()
        await task.value
        let asked = pictures.asked.count
        let shown = book.shown
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(pictures.asked.count, asked)
        XCTAssertIdentical(book.shown, shown)
    }

    func testDecodesAtThumbnailSize() throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: 400, bitsPerSample: 8,
          samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
          bytesPerRow: 0, bitsPerPixel: 0))
        let url = FileManager.default.temporaryDirectory
          .appendingPathComponent("flipbook-\(UUID().uuidString).jpg")
        try XCTUnwrap(rep.representation(using: .jpeg, properties: [:])).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let image = try XCTUnwrap(ProcessingFlipbook.decodeSmall(url))
        XCTAssertEqual(image.size.width, 192, accuracy: 2)
        XCTAssertEqual(image.size.height, 128, accuracy: 2)
        XCTAssertNil(ProcessingFlipbook.decodeSmall(url.appendingPathExtension("missing")))
    }

    /// A window that is never put on screen reports itself out of sight when told it changed.
    func testTheWindowObserverReportsOcclusion() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let observer = WindowShowingReader.Observer()
        var reports: [Bool] = []
        observer.report = { reports.append($0) }
        window.contentView?.addSubview(observer)
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        XCTAssertEqual(reports.last, false)
    }
}
