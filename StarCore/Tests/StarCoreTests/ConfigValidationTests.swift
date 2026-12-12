import XCTest
@testable import StarCore

final class ConfigValidationTests: XCTestCase {
    private func decode(_ json: String) throws -> Config {
        try JSONDecoder().decode(Config.self, from: Data(json.utf8))
    }

    func testAnUnusableHorizonSearchSizeFallsBackToTheDefault() throws {
        for json in ["{\"horizonSearchSize\": []}", "{\"horizonSearchSize\": [-5, 384]}"] {
            let c = try decode(json)
            XCTAssertEqual(c.horizonSearchSize, [384, 384])
        }
        var raw = Config()
        raw.horizonSearchSize = [-5]
        let (v, msgs) = raw.validated()
        XCTAssertEqual(v.horizonSearchSize, [384, 384])
        XCTAssertEqual(msgs.count, 1)
        XCTAssertTrue(msgs[0].contains("horizonSearchSize"))
    }

    func testNegativeMemoryMultipliersAreClampedToZero() {
        var raw = Config()
        raw.mergeMemoryMultiplier = -50
        raw.outlierMemoryMultiplier = -50
        raw.horizonMemoryMultiplier = -50
        let (v, _) = raw.validated()
        XCTAssertEqual(v.mergeMemoryMultiplier, 0)
        XCTAssertEqual(v.outlierMemoryMultiplier, 0)
        XCTAssertEqual(v.horizonMemoryMultiplier, 0)
        _ = UInt64(v.effectiveMergeMemoryMultiplier(alignedNeighbours: 4, staticNeighbours: 4))
        _ = UInt64(v.effectiveOutlierMemoryMultiplier(alignedNeighbours: 4, staticNeighbours: 4))
        _ = UInt64(v.effectiveHorizonMemoryMultiplier())
    }

    func testAlignmentSizesFitInt32() {
        var raw = Config()
        raw.alignmentMaxKeypoints = Int(Int32.max) + 1
        raw.alignmentGroundHorizonExtension = -1
        raw.alignmentSkyHorizonExtension = -1
        raw.alignmentBaseImageDilateSize = -7
        raw.alignmentBaseImageThresholdValue = Int.max
        let (v, _) = raw.validated()
        XCTAssertEqual(v.alignmentMaxKeypoints, Int(Int32.max))
        XCTAssertEqual(v.alignmentGroundHorizonExtension, 0)
        XCTAssertEqual(v.alignmentSkyHorizonExtension, 0)
        XCTAssertEqual(v.alignmentBaseImageDilateSize, 0)
        XCTAssertEqual(v.alignmentBaseImageThresholdValue, Int(Int32.max))
    }

    func testNonPositiveImageSizesUseTheDefaults() {
        var raw = Config()
        raw.thumbnailWidth = -1; raw.thumbnailHeight = 0
        raw.previewWidth = 0; raw.previewHeight = -3
        let (v, _) = raw.validated()
        XCTAssertEqual(v.thumbnailWidth, Config.defaultThumbnailWidth)
        XCTAssertEqual(v.thumbnailHeight, Config.defaultThumbnailHeight)
        XCTAssertEqual(v.previewWidth, Config.defaultPreviewWidth)
        XCTAssertEqual(v.previewHeight, Config.defaultPreviewHeight)
    }

    func testAnUnusablePixelThresholdUsesTheDefault() {
        for bad in [Double.nan, -1, 0] {
            var raw = Config()
            raw.pixelThreshold = bad
            XCTAssertEqual(raw.validated().0.pixelThreshold, 1.2)
        }
    }

    func testAValidConfigIsUnchanged() throws {
        let (v, msgs) = Config().validated()
        XCTAssertTrue(msgs.isEmpty)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        XCTAssertEqual(try enc.encode(v), try enc.encode(Config()))
    }

    func testTheManagerStoresTheValidatedConfig() async {
        let stored = await MainActor.run { () -> Double in
            let m = ConfigManager(configFilename: "", config: Config())
            var raw = Config()
            raw.pixelThreshold = -1
            m.update(raw, save: false)
            return m.config().pixelThreshold
        }
        XCTAssertEqual(stored, 1.2)
    }
}
