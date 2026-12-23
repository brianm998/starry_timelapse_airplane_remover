import XCTest
import AVFoundation
import SwiftUI
import Observation
import StarCore
import StarCppBridge
// The app target is named `Star`, not `star` — the lowercase name belongs to the .xcodeproj
// and to this test target.  TEST_HOST points at Star.app, so this is what links.
@testable import Star


/// D12 of the parity plan: the outlier table's decision cell toggles its group, and the columns the user chose are remembered in
/// `outlierTableColumns` (the desktop's key and column keys).
final class OutlierTableTests: XCTestCase {
    private static var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func vectorEntries(_ key: String) throws -> [[String: Any]] {
        let url = Self.root.appendingPathComponent("gherkin/ui/vectors/outlierColumns.json")
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        return try XCTUnwrap(doc[key] as? [[String: Any]])
    }

    private func vectorColumns() throws -> [(key: String, isDefault: Bool)] {
        try vectorEntries("optional").map { ($0["key"] as! String, $0["default"] as! Bool) }
    }

    override func tearDown() {
        StarLocalization.shared.languageOverride = nil
    }

    func testTheOptionalColumnsAreTheVectorsInOrder() throws {
        let source = try String(contentsOf: Self.root.appendingPathComponent("gui/star/OutlierGroupTable.swift"), encoding: .utf8)
        let pattern = try NSRegularExpression(pattern: #"(?m)^\s*self\.tableColumn\(for: "([A-Za-z]+)""#)
        let found = pattern.matches(in: source, range: NSRange(source.startIndex..., in: source)).map {
            String(source[Range($0.range(at: 1), in: source)!])
        }
        // The id column is its own property, ahead of the decision and the size.
        XCTAssertEqual(["name"] + found, try vectorEntries("optional").map { $0["key"] as! String })
    }

    func testEveryHeaderIsItsCatalogueName() throws {
        let columns = try vectorEntries("fixed") + vectorEntries("optional")
        for language in ["en", "de"] {
            StarLocalization.shared.languageOverride = language
            for column in columns {
                let key = column["key"] as! String
                let label = column["label"] as! String
                XCTAssertNotEqual(localized(label), label, "\(label) is missing from the catalogue")
                XCTAssertEqual(OutlierGroupTable.header(for: key), localized(label), "\(key) in \(language)")
            }
        }
        StarLocalization.shared.languageOverride = "de"
        XCTAssertEqual(OutlierGroupTable.header(for: "size"), "Größe")
        XCTAssertEqual(OutlierGroupTable.header(for: "remove"), "Entfernen")
        XCTAssertEqual(OutlierGroupTable.header(for: "classificationScore"), "Klassifikationswert")
        let source = try String(contentsOf: Self.root.appendingPathComponent("gui/star/OutlierGroupTable.swift"), encoding: .utf8)
        for literal in ["TableColumn(\"id\"", "TableColumn(\"size\"", "TableColumn(\"remove\""] {
            XCTAssertFalse(source.contains(literal), "\(literal) is a header in English")
        }
    }

    /// Saved outliers can come from a larger image: the overlay skips the pixels outside this one.
    func testTheOverlaySkipsPixelsOutsideTheImage() {
        var overlay = [UInt8](repeating: 0, count: 2*4*3)
        let outside = [(4, 0), (0, 3), (9, 9), (-1, 1)]
        var pixels = Set(outside.map { SortablePixel(x: $0.0, y: $0.1, value: .sixteenBit(65535)) })
        pixels.insert(SortablePixel(x: 3, y: 2, value: .sixteenBit(65535)))

        FrameViewModel.overlay(pixels, into: &overlay, width: 4, height: 3)

        var expected = [UInt8](repeating: 0, count: 2*4*3)
        expected[22] = 255
        expected[23] = 255
        XCTAssertEqual(overlay, expected)
    }

    private func group() -> OutlierGroup {
        let bounds = BoundingBox(min: Coord(x: 10, y: 10), max: Coord(x: 13, y: 13))
        var pixels = [UInt16](repeating: 0, count: 16)
        var pixelSet: Set<SortablePixel> = []
        for y in 0..<4 {
            for x in 0..<4 {
                pixels[y * 4 + x] = 1000
                pixelSet.insert(SortablePixel(x: 10 + x, y: 10 + y, value: .sixteenBit(1000)))
            }
        }
        return OutlierGroup(id: 7, size: 16, brightness: 1000, bounds: bounds, frameIndex: 0,
                            imageWidth: 1000, imageHeight: 500, pixels: pixels, pixelSet: pixelSet)
    }

    /// A click on the decision cell is the click on the group with the Remove tool: undecided is removed, then it flips each time.
    func testTheDecisionCellTogglesTheGroup() async throws {
        let group = group()
        let before = await group.shouldRemove()
        XCTAssertNil(before)

        let first = await OutlierGroupTable.toggleDecision(of: group, tool: .remove)
        XCTAssertEqual(first.willRemove, true)
        let afterFirst = await group.shouldRemove()
        XCTAssertEqual(afterFirst?.willRemove, true)

        let second = await OutlierGroupTable.toggleDecision(of: group, tool: .remove)
        XCTAssertEqual(second.willRemove, false)
        let afterSecond = await group.shouldRemove()
        XCTAssertEqual(afterSecond?.willRemove, false)

        // the same rule the click on the group follows
        XCTAssertEqual(OutlierGroupView.decisionAfterClick(nil, tool: .remove).willRemove, true)
        XCTAssertEqual(OutlierGroupView.decisionAfterClick(first, tool: .remove).willRemove, false)

        // and the cell is a button that calls it, not a picture
        let source = try String(contentsOf: Self.root.appendingPathComponent("gui/star/OutlierGroupTable.swift"), encoding: .utf8)
        let column = try XCTUnwrap(source.range(of: "var willRemoveColumn"))
        let body = source[column.lowerBound...].prefix(900)
        XCTAssertTrue(body.contains("Button { toggleDecision(of: row) }"), "the decision cell has to be a button")
    }

    @MainActor
    func testColumnChoicesAreRemembered() throws {
        let vector = try vectorColumns()
        let all = vector.map { $0.key }
        let defaults = vector.filter { $0.isDefault }.map { $0.key }

        // nothing saved: the vector's defaults, and creating the model saves nothing
        var saved: [[String]] = []
        let fresh = OutlierWindowViewModel(savedColumns: nil, save: { saved.append($0) })
        XCTAssertEqual(fresh.shownColumnKeys, defaults)
        XCTAssertTrue(saved.isEmpty)

        // a saved list shows exactly those, whatever the order it was written in, and unknown keys are ignored
        let chosen = OutlierWindowViewModel(savedColumns: ["maxY", "name", "somethingNew"], save: { saved.append($0) })
        XCTAssertEqual(chosen.shownColumnKeys, ["name", "maxY"])
        XCTAssertTrue(chosen.showName)
        XCTAssertTrue(chosen.showMaxY)
        XCTAssertFalse(chosen.showWidth)
        XCTAssertTrue(saved.isEmpty)

        // one flag, in table order
        chosen.showWidth = true
        XCTAssertEqual(saved.last, ["name", "width", "maxY"])

        // Select All and Clear All write once each
        saved = []
        chosen.selectAll()
        XCTAssertEqual(saved, [all])
        chosen.clearAll()
        XCTAssertEqual(saved, [all, []])

        // an empty saved list is "none", not "the defaults"
        XCTAssertEqual(OutlierWindowViewModel(savedColumns: [], save: { _ in }).shownColumnKeys, [])
    }

    @MainActor
    func testTheColumnKeysAreTheVectors() throws {
        XCTAssertEqual(OutlierWindowViewModel.columns.map { $0.key }, try vectorColumns().map { $0.key })
        XCTAssertEqual(OutlierWindowViewModel.columns.map { $0.isDefault }, try vectorColumns().map { $0.isDefault })

        // the preference is the desktop's key, a list of strings
        // decoded rather than assigned: assigning fires the `didSet` that saves the real preferences file
        let json = Data(#"{"recentlyOpenedSequencelist":{},"outlierTableColumns":["name","width"]}"#.utf8)
        let prefs = try JSONDecoder().decode(UserPreferences.self, from: json)
        XCTAssertEqual(prefs.outlierTableColumns, ["name", "width"])
        let round = try JSONEncoder().encode(prefs)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: round) as? [String: Any])
        XCTAssertEqual(object["outlierTableColumns"] as? [String], ["name", "width"])
    }
}
