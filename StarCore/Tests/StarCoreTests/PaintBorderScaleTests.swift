import XCTest
import Foundation
import StarCppBridge
@testable import StarCore

/// The paint border settings are pixels at a 6000 px long side and scale with the frame.
final class PaintBorderScaleTests: FrameHarnessTestCase {

    private func config(_ width: Int, _ height: Int) -> Config {
        var config = Config()
        config.imageWidth = width
        config.imageHeight = height
        return config
    }

    func testTheReferenceSizeAppliesTheStoredValuesExactly() {
        for (width, height) in [(6000, 4000), (4000, 6000)] {
            let applied = Config().appliedPaintBorder(width: width, height: height)
            XCTAssertEqual(applied.innerWall, 2)
            XCTAssertEqual(applied.radius, 8)
            let mask = RemoveMask(innerWallSize: applied.innerWall, radius: applied.radius)
            let before = RemoveMask(innerWallSize: 2, radius: 8)
            XCTAssertEqual(mask.pixels, before.pixels)
            XCTAssertEqual(mask.size, before.size)
            XCTAssertEqual(mask.center, before.center)
        }
    }

    func testOtherSizesScaleByTheLongSide() {
        let applied = Config().appliedPaintBorder(width: 4240, height: 2832)
        XCTAssertEqual(applied.innerWall, 2 * 4240.0 / 6000, accuracy: 1e-12)
        XCTAssertEqual(applied.radius, 8 * 4240.0 / 6000, accuracy: 1e-12)

        let unsized = Config().appliedPaintBorder(width: 0, height: 0)
        XCTAssertEqual(unsized.innerWall, 2)
        XCTAssertEqual(unsized.radius, 8)
    }

    /// The record as written before the sizes scaled: the stored numbers.
    private func oldRecord(_ config: Config) -> ArtifactInputs {
        let current = ArtifactInputs.current(from: config)
        var stages = current.stages
        let output = ArtifactStage.output.rawValue
        stages[output]?["outlierGroupPaintBorderPixels"] =
          String(format: "%.10g", config.outlierGroupPaintBorderPixels)
        stages[output]?["outlierGroupPaintBorderInnerWallPixels"] =
          String(format: "%.10g", config.outlierGroupPaintBorderInnerWallPixels)
        return ArtifactInputs(version: current.version, stages: stages)
    }

    func testAnOldRecordIsStaleOnlyWhereTheAppliedSizeChanged() {
        let reference = config(6000, 4000)
        XCTAssertEqual(ArtifactInputs.current(from: reference)
                         .staleStages(comparedTo: oldRecord(reference)), [])

        let smaller = config(4240, 2832)
        XCTAssertEqual(ArtifactInputs.current(from: smaller)
                         .staleStages(comparedTo: oldRecord(smaller)), [.output])

        var noBorder = smaller
        noBorder.outlierGroupPaintBorderPixels = 0
        noBorder.outlierGroupPaintBorderInnerWallPixels = 0
        XCTAssertEqual(ArtifactInputs.current(from: noBorder)
                         .staleStages(comparedTo: oldRecord(noBorder)), [])
    }

    func testTheRemovalMaskUsesTheScaledBorder() async throws {
        // a tenth of the reference long side, so 80 and 20 apply as 8 and 2
        let width = 600, height = 96
        let h = try await FrameHarness.make(frameCount: 1, width: width, height: height,
                                            named: "paint-border-scale")
        harness = h
        await h.updateConfig {
            $0.outlierGroupPaintBorderPixels = 80
            $0.outlierGroupPaintBorderInnerWallPixels = 20
        }
        let frame = h.frame
        let outlier = await frame.outlierProcessor
        await outlier.initializeEmptyOutlierGroups()
        let maybeGroups = await outlier.getOutlierGroups()
        let groups = try XCTUnwrap(maybeGroups)

        let x = 100, y = 40
        let g = OutlierGroup(id: 1, size: 1, brightness: 1000,
                             bounds: BoundingBox(min: Coord(x: x, y: y), max: Coord(x: x, y: y)),
                             frameIndex: 0, imageWidth: Double(width), imageHeight: Double(height),
                             pixels: [1000],
                             pixelSet: [SortablePixel(x: x, y: y, value: .sixteenBit(1000))])
        await groups.add(g)

        for (selection, reason) in [(FrameAirplaneRemover.RemovalMaskSelection.remove, true),
                                    (.keep, false)] {
            _ = await g.shouldRemove(.userSelected(reason))
            let (shouldRemove, alpha, _) = try await frame.computeRemovalMask(selecting: selection)
            XCTAssertTrue(shouldRemove)
            XCTAssertEqual(alpha[y * width + x], 1)
            XCTAssertEqual(alpha[y * width + x + 1], 1)
            XCTAssertGreaterThan(alpha[y * width + x + 7], 0)
            XCTAssertLessThan(alpha[y * width + x + 7], 1)
            XCTAssertEqual(alpha[y * width + x + 9], 0)
        }
    }
}
