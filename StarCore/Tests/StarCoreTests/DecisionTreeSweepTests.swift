import XCTest
import Foundation
import StarCppBridge
@testable import StarCore

/// Judges a group by whether it has a neighbour line in the frames either side.
private struct NeighbourLineClassifier: NamedOutlierGroupClassifier {
    init() {}
    var type: ClassifierType { .forest(DecisionForestParams(name: "neighbour", treeCount: 0, treeNames: [])) }
    var name: String { "neighbour" }
    func classification(of group: ClassifiableOutlierGroup) async -> Double {
        await group.decisionTreeValueAsync(for: .neighborLineSizeScore) > 0 ? 1 : -1
    }
    func classification(of features: [OutlierGroupFeature], and values: [Double]) async -> Double { 0 }
}

/// Save one group per frame, each a piece of the same diagonal line, without leaving any loaded.
func writeCrossingLine(_ h: FrameHarness, decided: [Int: Double] = [:]) async throws {
    for (index, frame) in h.frames.enumerated() {
        let x0 = 20 + 40 * index, n = 30
        let bounds = BoundingBox(min: Coord(x: x0, y: x0), max: Coord(x: x0 + n - 1, y: x0 + n - 1))
        var pixelSet: Set<SortablePixel> = []
        var pixels = [UInt16](repeating: 0, count: n * n)
        for i in 0..<n {
            for d in 0...1 where i + d < n {
                pixelSet.insert(SortablePixel(x: x0 + i + d, y: x0 + i, value: .sixteenBit(1000)))
                pixels[i * n + i + d] = 1000
            }
        }
        let group = OutlierGroup(id: 1, size: UInt(pixelSet.count), brightness: 1000, bounds: bounds,
                                 frameIndex: index, imageWidth: 200, imageHeight: 200,
                                 pixels: pixels, pixelSet: pixelSet)
        if let score = decided[index] { _ = await group.shouldRemove(.fromClassifier(score)) }
        let saved = OutlierGroups(frameIndex: index, config: h.config)
        await saved.add(group)
        try await saved.writeOutliersBinary(to: await frame.outlierProcessor.outliersDirname)
        try await saved.write(to: h.config.outlierOutputDirname)
    }
}

private actor Visits {
    var changed: [Int: Bool] = [:]
    func add(_ index: Int, _ value: Bool) { changed[index] = value }
}

final class DecisionTreeSweepTests: FrameHarnessTestCase {

    private func make(_ name: String, decided: [Int: Double] = [:]) async throws -> FrameHarness {
        await currentClassifier.set(for: .all) { NeighbourLineClassifier() }
        let h = try await FrameHarness.make(frameCount: 3, width: 200, height: 200, named: name)
        harness = h
        try await writeCrossingLine(h, decided: decided)
        return h
    }

    func testOnlyFramesWhoseDecisionsChangedAreMarked() async throws {
        // the end frames are scored against their one neighbour, so the classifier gives them 1, which they
        // already hold; a neighbour that was not loaded would give -1 and mark them
        let h = try await make("sweepchanged", decided: [0: 1, 2: 1])
        let visits = Visits()
        await applyDecisionTreeSweep(over: h.frames, overwrite: true, minimumSize: nil,
                                     mayRelease: { _, loadedHere in loadedHere },
                                     visited: { frame, changed in await visits.add(frame.frameIndex, changed) })
        let changed = await visits.changed
        XCTAssertEqual(changed, [0: false, 1: true, 2: false])
        for (index, frame) in h.frames.enumerated() {
            let marked = await frame.hasChanges()
            XCTAssertEqual(marked, index == 1, "frame \(index)")
            let loaded = await frame.getOutlierGroups() != nil
            XCTAssertEqual(loaded, index == 1, "frame \(index): only the edited one is still held")
        }
    }

    func testCancellingStopsBeforeTheNextFrame() async throws {
        let h = try await make("sweepcancel")
        let visits = Visits()
        let frames = h.frames
        await Task {
            await applyDecisionTreeSweep(over: frames, overwrite: true, minimumSize: nil,
                                         mayRelease: { _, loadedHere in loadedHere },
                                         visited: { frame, changed in
                                             await visits.add(frame.frameIndex, changed)
                                             withUnsafeCurrentTask { $0?.cancel() }
                                         })
        }.value
        let visited = await visits.changed.keys.sorted()
        XCTAssertEqual(visited, [0])
    }
}
