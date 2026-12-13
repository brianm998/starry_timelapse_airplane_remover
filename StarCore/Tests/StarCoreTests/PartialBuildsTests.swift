import XCTest
import Foundation
@testable import StarCore

final class PartialBuildsTests: XCTestCase {

    private func inputs(_ tweak: (inout Config) -> Void = { _ in }) -> ArtifactInputs {
        var c = Config()
        tweak(&c)
        return ArtifactInputs.current(from: c)
    }

    private func tempDir() -> String {
        let dir = NSTemporaryDirectory() + "partial-builds-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        return dir
    }

    func testEntriesWithEqualSettingsMerge() {
        var m = PartialBuilds()
        let a = inputs()
        m.add(builtWith: a, horizon: [0, 1], keypoint: [0], output: [0])
        m.add(builtWith: a, horizon: [1, 2], keypoint: [0, 1], output: [1])
        XCTAssertEqual(m.entries.count, 1)
        XCTAssertEqual(m.entries[0].horizon, [0, 1, 2])
        XCTAssertEqual(m.entries[0].keypoint, [0, 1])
        XCTAssertEqual(m.entries[0].output, [0, 1])
        m.add(builtWith: inputs { $0.alignmentMaxKeypoints += 1 },
              horizon: [0], keypoint: [0], output: [0])
        XCTAssertEqual(m.entries.count, 2)
    }

    func testFramesForStage() {
        var m = PartialBuilds()
        m.add(builtWith: inputs(), horizon: [0, 1, 2], keypoint: [0, 1], output: [0])
        let e = m.entries[0]
        XCTAssertEqual(e.frames(for: .horizon), [0, 1, 2])
        XCTAssertEqual(e.frames(for: .mergedHorizon), [0, 1])
        XCTAssertEqual(e.frames(for: .keypoints), [0, 1])
        XCTAssertEqual(e.frames(for: .alignment), [0])
        XCTAssertEqual(e.frames(for: .output), [0])
    }

    func testRemoveDropsEmptyEntries() {
        var m = PartialBuilds()
        m.add(builtWith: inputs(), horizon: [0], keypoint: [0], output: [0])
        m.remove(horizon: [0], keypoint: [0], output: [0])
        XCTAssertTrue(m.entries.isEmpty)
    }

    func testAbsentOrCorruptFileLoadsAsEmpty() throws {
        let dir = tempDir()
        XCTAssertTrue(PartialBuilds.load(fromTempOutputPath: dir).entries.isEmpty)
        try Data("not json".utf8).write(
          to: URL(fileURLWithPath: PartialBuilds.filename(inTempOutputPath: dir)))
        XCTAssertTrue(PartialBuilds.load(fromTempOutputPath: dir).entries.isEmpty)
    }

    func testSaveRoundTripsAndEmptySaveDeletesTheFile() throws {
        let dir = tempDir()
        var m = PartialBuilds()
        m.add(builtWith: inputs(), horizon: [2, 0], keypoint: [0], output: [0])
        try m.save(toTempOutputPath: dir)
        XCTAssertEqual(PartialBuilds.load(fromTempOutputPath: dir), m)
        try PartialBuilds().save(toTempOutputPath: dir)
        XCTAssertFalse(FileManager.default.fileExists(
          atPath: PartialBuilds.filename(inTempOutputPath: dir)))
    }
}
