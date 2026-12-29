import XCTest
import SwiftUI
import StarCore
// The app target is named `Star`, not `star` — the lowercase name belongs to the .xcodeproj
// and to this test target.  TEST_HOST points at Star.app, so this is what links.
@testable import Star


/// The bar under the frame is one row `BottomBarRow.height` high at any width, and scrolls when it cannot fit.
/// The desktop's `BottomBarLayoutTest` is the same.
@MainActor
final class BottomBarLayoutTests: XCTestCase {
    private static let widths: [CGFloat] = [500, 800, 1100, 1300, 2000]

    /// Where the parts of the hosted bar are.
    private final class Frames: @unchecked Sendable {
        var parts: [BottomBarPart: CGRect] = [:]
        var frameNumber: UUID?
    }

    private final class Hosted {
        let window: OffDisplayWindow
        let host: NSHostingView<AnyView>
        let frames: Frames

        @MainActor init(_ model: ImageSequenceViewModel, app: ViewModel, width: CGFloat) {
            let frames = Frames()
            let bar = BottomControls()
              .onPreferenceChange(BottomBarFrames.self) { value in frames.parts = value }
              .onPreferenceChange(FrameNumberIdentity.self) { value in frames.frameNumber = value }
              .environment(model)
              .environment(app)
              .environment(StarCore.frameGraphViewModel)
            self.frames = frames
            self.host = NSHostingView(rootView: AnyView(bar))
            self.window = OffDisplayWindow(contentRect: OffDisplayWindow.farAway, styleMask: [.titled, .closable],
                                           backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            resize(width)
            window.orderFront(nil)
            settle()
        }

        @MainActor func resize(_ width: CGFloat) {
            window.setContentSize(NSSize(width: width, height: BottomBarRow.height))
            settle()
        }

        @MainActor func settle() {
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            host.layoutSubtreeIfNeeded()
        }

        @MainActor func close() {
            OffDisplayWindow.assertNothingShowsOnADisplay()
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }

        func part(_ part: BottomBarPart) throws -> CGRect { try XCTUnwrap(frames.parts[part], "no \(part)") }
    }

    private func model(_ mode: InteractionMode) throws -> ImageSequenceViewModel {
        var config = Config()
        config.useGPUForMerge = false
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("bottom-bar-\(UUID().uuidString)")
        let manager = ConfigManager(configFilename: directory.appendingPathComponent("config.json").path, config: config)
        let model = ImageSequenceViewModel(viewModel: nil, configManager: manager, trashLevel: 0.5, smallTrashMax: 0)
        model.set(numberOfFrames: 100)
        model.interactionMode = mode
        return model
    }

    func testOneRowAtEveryWidthInEveryMode() throws {
        let app = ViewModel()
        for mode in InteractionMode.allCases {
            let model = try model(mode)
            model.currentFrameView.frameState = .complete
            let hosted = Hosted(model, app: app, width: Self.widths[0])
            defer { hosted.close() }
            for width in Self.widths + Self.widths.reversed() {
                hosted.resize(width)
                XCTAssertEqual(try hosted.part(.bar).height, BottomBarRow.height, accuracy: 0.5, "\(mode) at \(width)")
                XCTAssertEqual(try hosted.part(.bar).width, width, accuracy: 0.5, "\(mode) at \(width)")
                let parts = try [BottomBarPart.left, .transport, .right].map { try hosted.part($0) }
                for part in parts {
                    XCTAssertEqual(part.midY, try hosted.part(.bar).midY, accuracy: 1, "not in the one row: \(mode) at \(width)")
                }
                XCTAssertLessThanOrEqual(parts[0].maxX, parts[1].minX + 0.5, "\(mode) at \(width)")
                XCTAssertLessThanOrEqual(parts[1].maxX, parts[2].minX + 0.5, "\(mode) at \(width)")
            }
        }
    }

    func testTheTransportIsCentredWhenItHasRoom() throws {
        let hosted = Hosted(try model(.scrub), app: ViewModel(), width: 2000)
        defer { hosted.close() }
        XCTAssertEqual(try hosted.part(.transport).midX, try hosted.part(.bar).midX, accuracy: 1)
    }

    func testPlacement() {
        let gap = BottomBarRow.gap
        // room on both sides: centred
        XCTAssertEqual(BottomBarRow.placement(minWidth: 1000, left: 300, transport: 300, right: 100),
                       .init(width: 1000, transportX: 350, rightX: 900))
        // the right side reaches the middle: moved left just enough
        XCTAssertEqual(BottomBarRow.placement(minWidth: 1000, left: 100, transport: 300, right: 500),
                       .init(width: 1000, transportX: 500 - gap - 300, rightX: 500))
        // the left side reaches the middle: moved right just enough
        XCTAssertEqual(BottomBarRow.placement(minWidth: 1000, left: 500, transport: 300, right: 100),
                       .init(width: 1000, transportX: 500 + gap, rightX: 900))
        // nothing fits: the row is as wide as its parts
        XCTAssertEqual(BottomBarRow.placement(minWidth: 400, left: 300, transport: 300, right: 200),
                       .init(width: 800 + 2 * gap, transportX: 300 + gap, rightX: 600 + 2 * gap))
        // an empty side takes no gap
        XCTAssertEqual(BottomBarRow.placement(minWidth: 0, left: 0, transport: 40, right: 0),
                       .init(width: 40, transportX: 0, rightX: 40))
    }

    func testTheBarSetsNoMinimumWidthAndScrollsToItsEnd() throws {
        let hosted = Hosted(try model(.edit), app: ViewModel(), width: 500)
        defer { hosted.close() }
        XCTAssertLessThan(hosted.host.fittingSize.width, 100)

        func scrollView(in view: NSView) -> NSScrollView? {
            (view as? NSScrollView) ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
        }
        let scroll = try XCTUnwrap(scrollView(in: hosted.host))
        let document = try XCTUnwrap(scroll.documentView)
        XCTAssertGreaterThan(document.frame.width, 500, "the edit bar should not fit in 500 points")
        XCTAssertGreaterThan(try hosted.part(.right).maxX, try hosted.part(.bar).maxX)

        scroll.contentView.scroll(to: NSPoint(x: document.frame.width - scroll.contentView.bounds.width, y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
        hosted.settle()
        XCTAssertEqual(try hosted.part(.right).maxX, try hosted.part(.bar).maxX, accuracy: 1)
    }

    /// What is typed in the frame number box is the view's own state, so it lasts exactly as long as the view does.
    func testResizingNeverRecreatesTheFrameNumber() throws {
        let hosted = Hosted(try model(.edit), app: ViewModel(), width: 2000)
        defer { hosted.close() }
        let first = try XCTUnwrap(hosted.frames.frameNumber)
        for width in Self.widths + Self.widths.reversed() {
            hosted.resize(width)
            XCTAssertEqual(hosted.frames.frameNumber, first, "recreated at \(width)")
        }
    }

    func testTheLevelIsTheFirstThatFits() {
        let needed: (BottomBarLevel) -> CGFloat = { CGFloat(1000 - $0.rawValue * 100) }
        XCTAssertEqual(BottomBarLevel.level(available: 1000, needed: needed), .full)
        XCTAssertEqual(BottomBarLevel.level(available: 999, needed: needed), .compact)
        XCTAssertEqual(BottomBarLevel.level(available: 750, needed: needed), .noSkips)
        XCTAssertEqual(BottomBarLevel.level(available: 10, needed: needed), .menus)
    }

    func testTheLevelDoesNotFollowTheFrameOrPlayback() throws {
        for mode in InteractionMode.allCases {
            let model = try model(mode)
            let before = BottomBarContent(model)
            let widths = BottomBarLevel.allCases.map { before.width($0) }

            model.currentIndex = 99
            model.currentFrameView.frameState = .creatingEarthAlignedFrame
            model.currentFrameView.loadingOutlierViews = true
            model.videoPlaying = true

            let after = BottomBarContent(model)
            XCTAssertEqual(after, before)
            XCTAssertEqual(BottomBarLevel.allCases.map { after.width($0) }, widths)
        }
    }
}
