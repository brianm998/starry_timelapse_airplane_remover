import XCTest
import AVFoundation
import SwiftUI
import Observation
import StarCore
import StarCppBridge
// The app target is named `Star`, not `star` — the lowercase name belongs to the .xcodeproj
// and to this test target.  TEST_HOST points at Star.app, so this is what links.
@testable import Star


/// The gui's bottom status bar no longer carries the old sequence-alignment phase line the
/// desktop never had; the "N frames processing" line and Stop stay.
final class BottomStatusTests: XCTestCase {
    private static var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func source(_ path: String) throws -> String {
        try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
    }

    func testTheAlignmentPhaseLineIsGone() throws {
        let bar = try source("gui/star/BottomRightView.swift")
        XCTAssertFalse(bar.contains("sequenceProcessingState"), "the bottom bar still reads sequenceProcessingState")
        for key in ["ui.detecting_horizons", "ui.star_keypoints", "ui.earth_keypoints", "ui.first_alignment",
                    "ui.second_alignment", "ui.alignment_done", "ui.alignment_error", "ui.n_frames_left"] {
            XCTAssertFalse(bar.contains("\"\(key)\""), "\(key) is still drawn in the bottom bar")
        }
        XCTAssertTrue(bar.contains("localized(\"ui.n_frames_processing\""), "the N frames processing line is gone")
        XCTAssertTrue(bar.contains("viewModel.stopProcessing()"), "the Stop button is gone")
        XCTAssertEqual(bar.components(separatedBy: "ProcessingStopButton()").count - 1, 2, "both bars carry the Stop / Resume button")

        let model = try source("gui/star/ImageSequenceViewModel.swift")
        XCTAssertFalse(model.contains("sequenceProcessingState"), "nothing reads it, so the view model should not keep it")
    }

    func testTheHarvesterAndTimingTextIsGone() throws {
        let keys = ["ui.n_outliers", "ui.from_n_frames", "ui.feature_time", "ui.classification_time",
                    "ui.n_harvesters_running", "ui.n_groups_processed", "ui.averaging_secs",
                    "ui.n_groups_processed_isolated"]

        let tables = Self.root.appendingPathComponent("StarCore/Sources/StarCore/Resources/Localizations")
        let names = try FileManager.default.contentsOfDirectory(atPath: tables.path)
            .filter { $0.hasSuffix(".json") && $0 != "languages.json" }
        XCTAssertGreaterThan(names.count, 1, "no catalogue tables found")
        for name in names {
            let data = try Data(contentsOf: tables.appendingPathComponent(name))
            let table = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            for key in keys { XCTAssertNil(table[key], "\(key) is still in \(name)") }
        }

        var scanned = 0
        for directory in ["gui/star", "StarCore/Sources", "cli/Sources", "daemon/Sources", "star-desktop/src"] {
            let base = Self.root.appendingPathComponent(directory)
            let files = try XCTUnwrap(FileManager.default.enumerator(atPath: base.path), "no \(directory)")
            for case let file as String in files where file.hasSuffix(".swift") || file.hasSuffix(".kt") {
                let text = try String(contentsOf: base.appendingPathComponent(file), encoding: .utf8)
                scanned += 1
                for key in keys {
                    XCTAssertFalse(text.contains("\"\(key)\""), "\(key) is still used in \(directory)/\(file)")
                }
            }
        }
        XCTAssertGreaterThan(scanned, 100, "the source scan found too little")
    }
}
