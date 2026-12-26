import XCTest
import SwiftUI
import StarCore
@testable import Star

/// The horizon painter's brush ring follows the mouse, and the system cursor is hidden only while
/// it does.  Events are sent straight to the tracking view; its windows are never put on screen.
@MainActor
final class HorizonPainterCursorTests: XCTestCase {

    private final class Counts { var hidden = 0; var unhidden = 0 }

    private let size = CGSize(width: 400, height: 300)
    private var counts = Counts()
    private var center = NotificationCenter()
    private var cursor = HorizonBrushCursor()
    private var window: NSWindow!
    private var view: HorizonBrushCursorView!

    override func setUp() async throws {
        counts = Counts()
        center = NotificationCenter()
        cursor = HorizonBrushCursor(blockers: HorizonBrushCursorBlockers())
        window = offScreenWindow()
        let counts = counts
        view = HorizonBrushCursorView(cursor: cursor,
                                      hide: { counts.hidden += 1 },
                                      unhide: { counts.unhidden += 1 },
                                      pointer: { _ in nil },
                                      center: center)
        view.frame = CGRect(origin: .zero, size: size)
        window.contentView?.addSubview(view)
    }

    override func tearDown() async throws {
        view.removeFromSuperview()
        view = nil
        window = nil
    }

    private func offScreenWindow() -> NSWindow {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    /// `point` is in the painter's coordinates: origin at the top left.
    private func move(to point: CGPoint) throws {
        let event = try XCTUnwrap(NSEvent.mouseEvent(
          with: .mouseMoved, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
        view.mouseMoved(with: event)
    }

    private func exit() throws {
        let event = try XCTUnwrap(NSEvent.enterExitEvent(
          with: .mouseExited, location: .zero, modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        view.mouseExited(with: event)
    }

    /// Where the ring's centre is, in the painter's coordinates.
    private var ringCentre: CGPoint {
        view.ring.convert(view.ring.hotSpot, to: view)
    }

    private func assertRing(at point: CGPoint, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(view.ring.isHidden, file: file, line: line)
        XCTAssertEqual(ringCentre.x, point.x, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(ringCentre.y, point.y, accuracy: 0.01, file: file, line: line)
    }

    private func assertBalanced(hidden: Int, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(counts.hidden, hidden, file: file, line: line)
        XCTAssertEqual(counts.unhidden, hidden, file: file, line: line)
        XCTAssertTrue(view.ring.isHidden, file: file, line: line)
    }

    // MARK: - moves

    func testMovesWithNoButtonMoveTheRingBeforeAndAfterPainting() throws {
        let paint = HorizonPaintState(viewWidth: size.width, viewHeight: size.height)
        XCTAssertTrue(paint.displayPath.isEmpty)
        try move(to: CGPoint(x: 100, y: 80))
        assertRing(at: CGPoint(x: 100, y: 80))
        try move(to: CGPoint(x: 220, y: 150))
        assertRing(at: CGPoint(x: 220, y: 150))

        paint.addStroke(at: CGPoint(x: 220, y: 150))
        XCTAssertFalse(paint.displayPath.isEmpty)
        try move(to: CGPoint(x: 30, y: 200))
        assertRing(at: CGPoint(x: 30, y: 200))
        XCTAssertEqual(counts.hidden, 1)
        XCTAssertEqual(counts.unhidden, 0)
    }

    func testTheViewTracksMovesAndTakesNoEvents() {
        view.updateTrackingAreas()
        XCTAssertEqual(view.trackingAreas.count, 1)
        let options = view.trackingAreas.first?.options ?? []
        XCTAssertTrue(options.contains([.mouseMoved, .mouseEnteredAndExited, .inVisibleRect]))
        XCTAssertNil(view.hitTest(CGPoint(x: 10, y: 10)))
    }

    // MARK: - zoom and pan

    func testTheRingKeepsItsScreenSizeAtAnyZoom() throws {
        view.style = HorizonBrushCursorStyle(label: "label", screenRadius: 40, zoomScale: 1)
        try move(to: CGPoint(x: 100, y: 80))
        let atOne = view.ring.frame.size
        view.style.zoomScale = 4
        assertRing(at: CGPoint(x: 100, y: 80))
        XCTAssertEqual(view.ring.frame.width, atOne.width / 4, accuracy: 0.01)
        XCTAssertEqual(view.ring.bounds.width, atOne.width, accuracy: 0.01)
        try move(to: CGPoint(x: 120, y: 90))
        assertRing(at: CGPoint(x: 120, y: 90))
    }

    private func trackingView(in root: NSView) -> HorizonBrushCursorView? {
        if let found = root as? HorizonBrushCursorView { return found }
        return root.subviews.lazy.compactMap { self.trackingView(in: $0) }.first
    }

    private func scrollView(in root: NSView) -> NSScrollView? {
        if let found = root as? NSScrollView { return found }
        return root.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }

    /// Hosted in the real `ZoomableView`: a mouse at a window point puts the ring on the image
    /// point drawn there, at zoom 1, zoomed, and scrolled.
    func testTheRingIsAtTheMouseWhenZoomedAndPanned() async throws {
        for scale in [CGFloat(1), 2.5] {
            let cursor = HorizonBrushCursor()
            let host = NSHostingView(rootView: ZoomableView(size: size, min: 1, max: 3,
                                                            currentScale: .constant(scale)) {
                Color.clear
                  .overlay(HorizonBrushCursorOverlay(cursor: cursor,
                                                     style: HorizonBrushCursorStyle(zoomScale: scale)))
            })
            let window = offScreenWindow()
            window.contentView = host
            for _ in 0..<50 where cursor.view == nil || cursor.view?.bounds.isEmpty == true {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            let view = try XCTUnwrap(cursor.view)

            // The painter covers `scale` times its size on screen.
            let onScreen = view.convert(view.bounds, to: nil)
            XCTAssertEqual(onScreen.width, size.width * scale, accuracy: 1)
            XCTAssertEqual(onScreen.height, size.height * scale, accuracy: 1)

            var pans = [CGPoint.zero]
            if scale > 1 { pans.append(CGPoint(x: 120, y: 90)) }
            for pan in pans {
                if pan != .zero {
                    let scroll = try XCTUnwrap(scrollView(in: host))
                    let origin = scroll.contentView.bounds.origin
                    scroll.contentView.scroll(to: CGPoint(x: origin.x + pan.x, y: origin.y + pan.y))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    XCTAssertNotEqual(view.convert(view.bounds, to: nil), onScreen)
                }
                let rect = view.convert(view.bounds, to: nil)
                let mouse = CGPoint(x: size.width / 2, y: size.height / 2)
                let event = try XCTUnwrap(NSEvent.mouseEvent(
                  with: .mouseMoved, location: mouse, modifierFlags: [], timestamp: 0,
                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
                view.mouseMoved(with: event)
                // Window coordinates run up from the bottom, the painter's down from the top.
                let expected = CGPoint(x: (mouse.x - rect.minX) / scale, y: (rect.maxY - mouse.y) / scale)
                let centre = view.ring.convert(view.ring.hotSpot, to: view)
                XCTAssertFalse(view.ring.isHidden, "scale \(scale) pan \(pan)")
                XCTAssertEqual(centre.x, expected.x, accuracy: 0.5, "scale \(scale) pan \(pan)")
                XCTAssertEqual(centre.y, expected.y, accuracy: 0.5, "scale \(scale) pan \(pan)")
                view.stopFollowing()
            }
            window.contentView = nil
        }
    }

    // MARK: - hide and unhide

    private func resignKey() { center.post(name: NSWindow.didResignKeyNotification, object: window) }
    private func deactivate() { center.post(name: NSApplication.didResignActiveNotification, object: NSApp) }
    private func close() { view.removeFromSuperview() }

    func testEveryHideIsMatchedByOneUnhideInAnyOrder() throws {
        let ends: [(String, () throws -> Void)] = [("exit", exit), ("key", resignKey),
                                                   ("deactivate", deactivate), ("close", close)]
        var hides = 0
        for first in ends {
            for second in ends {
                if view.window == nil { window.contentView?.addSubview(view) }
                try move(to: CGPoint(x: 50, y: 50))
                try move(to: CGPoint(x: 60, y: 60))
                hides += 1
                XCTAssertEqual(counts.hidden, hides, "\(first.0), \(second.0)")
                try first.1()
                try second.1()
                assertBalanced(hidden: hides)
            }
        }
    }

    func testClosingAPainterTheMouseNeverEnteredUnhidesNothing() {
        resignKey()
        close()
        assertBalanced(hidden: 0)
    }

    /// A drag past the edge reports positions after the mouse has left.
    func testADragOutsideThePainterDoesNotHideTheCursorAgain() throws {
        cursor.drag(to: CGPoint(x: 100, y: 100))
        assertRing(at: CGPoint(x: 100, y: 100))
        try exit()
        cursor.drag(to: CGPoint(x: size.width + 40, y: 100))
        assertBalanced(hidden: 1)
    }

    func testTheCursorShowsUnderAViewLyingOverThePainter() throws {
        let toolbar = NSView(frame: CGRect(x: 0, y: 0, width: size.width, height: 60))
        window.contentView?.addSubview(toolbar)
        cursor.blockers.areas.add(toolbar)
        try move(to: CGPoint(x: 100, y: 100))
        try move(to: CGPoint(x: 100, y: size.height - 20))
        assertBalanced(hidden: 1)
    }

    // MARK: - views lying over the painter

    /// A painter with `over` on top of it, hosted the way the app lays one view over another, with
    /// the mouse held at `mouse` in window coordinates.
    private func host<Over: View>(_ over: Over,
                                  mouse: CGPoint,
                                  counts: Counts) async throws -> (NSWindow, HorizonBrushCursorView)
    {
        let cursor = HorizonBrushCursor()
        var view: HorizonBrushCursorView?
        let painter = Painter(cursor: cursor) {
            view = HorizonBrushCursorView(cursor: cursor,
                                          hide: { counts.hidden += 1 },
                                          unhide: { counts.unhidden += 1 },
                                          pointer: { _ in mouse })
            return view!
        }
        let host = NSHostingView(rootView: ZStack {
            painter
            over
        }.frame(width: size.width, height: size.height))
        let window = offScreenWindow()
        host.frame = CGRect(origin: .zero, size: size)
        window.contentView?.addSubview(host)
        for _ in 0..<50 where view == nil || view?.bounds.isEmpty == true {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 50_000_000)
        return (window, try XCTUnwrap(view))
    }

    private struct Painter: NSViewRepresentable {
        let cursor: HorizonBrushCursor
        let make: () -> HorizonBrushCursorView
        func makeNSView(context: Context) -> HorizonBrushCursorView { make() }
        func updateNSView(_ view: HorizonBrushCursorView, context: Context) {}
    }

    private func move(_ view: HorizonBrushCursorView, in window: NSWindow, to location: CGPoint) throws {
        let event = try XCTUnwrap(NSEvent.mouseEvent(
          with: .mouseMoved, location: location, modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
        view.mouseMoved(with: event)
    }

    /// The warning banner and the panel for a frame not extracted yet are put up over the painter
    /// by views that know nothing of it.
    func testTheCursorShowsUnderTheViewsTheAppPutsOverThePainter() async throws {
        let manager = ConfigManager(configFilename: NSTemporaryDirectory() + "cursor-\(UUID().uuidString).json",
                                    config: Config())
        let model = ImageSequenceViewModel(viewModel: nil, configManager: manager,
                                           trashLevel: 0.5, smallTrashMax: 0)
        let banner = WarningBannerView(warning: StarWarning(kind: .memoryPressure,
                                                            severity: .warning,
                                                            message: "message")) {}
          .frame(maxHeight: .infinity, alignment: .top)
        let overlays: [(String, AnyView, CGPoint)] = [
            ("banner", AnyView(banner), CGPoint(x: size.width / 2, y: size.height - 25)),
            ("wait panel", AnyView(FrameWaitPanelView().environment(model)), CGPoint(x: 20, y: 20)),
        ]
        for (name, overlay, covered) in overlays {
            let counts = Counts()
            let (window, view) = try await host(overlay, mouse: covered, counts: counts)
            try move(view, in: window, to: covered)
            XCTAssertEqual(counts.hidden, 0, name)
            XCTAssertTrue(view.ring.isHidden, name)
            window.contentView = nil
        }
    }

    /// An overlay that comes up under a mouse that is not moving gives the arrow back at once.
    func testAViewAppearingUnderAStillMouseShowsTheCursor() async throws {
        let counts = Counts()
        let mouse = CGPoint(x: size.width / 2, y: size.height / 2)
        let (window, view) = try await host(EmptyView(), mouse: mouse, counts: counts)
        try move(view, in: window, to: mouse)
        XCTAssertEqual(counts.hidden, 1)
        XCTAssertFalse(view.ring.isHidden)

        let late = NSHostingView(rootView: Color.clear.showsSystemCursorOverHorizonPainter())
        late.frame = CGRect(origin: .zero, size: size)
        window.contentView?.addSubview(late)
        for _ in 0..<50 where counts.unhidden == 0 {
            late.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(counts.unhidden, 1)
        XCTAssertTrue(view.ring.isHidden)
        window.contentView = nil
    }
}
