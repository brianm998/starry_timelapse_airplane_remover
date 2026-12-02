import XCTest
import AVFoundation
import SwiftUI
import Observation
import StarCore
import StarCppBridge
// The app target is named `Star`, not `star` — the lowercase name belongs to the .xcodeproj
// and to this test target.  TEST_HOST points at Star.app, so this is what links.
@testable import Star


final class DropZoneArtTests: XCTestCase {
    func testDropZoneArt() {
        XCTAssertEqual(FinderStyleDropZone.art(isTargeted: true), .dropHover)
        XCTAssertEqual(FinderStyleDropZone.art(isTargeted: false), .drop)
    }

    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// A2: a drag entering the window expands the zone, leaving or dropping collapses it.
    func testDragEnterExpandsAndExitClears() {
        var e = DropExpansion()
        XCTAssertFalse(e.expanded)
        e.targetChanged(true)
        XCTAssertTrue(e.expanded)
        e.targetChanged(false)
        XCTAssertFalse(e.expanded)
        e.targetChanged(true)
        e.dropped()
        XCTAssertFalse(e.expanded)
    }

    /// A1: the drop is taken by the window, not the zone, and handled by the same `handleDrop`.
    func testWindowTakesTheDrop() throws {
        let view = try String(contentsOf: root.appendingPathComponent("gui/star/InitialView.swift"), encoding: .utf8)
        let zone = try String(contentsOf: root.appendingPathComponent("gui/star/FinderStyleDropZone.swift"), encoding: .utf8)
        XCTAssertTrue(view.contains(".onDrop(of: [\"public.file-url\"]"))
        XCTAssertTrue(view.contains("handleDrop(providers: providers)"))
        XCTAssertFalse(zone.contains(".onDrop("), "the zone must not be the only drop target")
    }
}
