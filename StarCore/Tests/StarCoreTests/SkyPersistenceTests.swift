import XCTest
import Foundation
@testable import StarCore
import StarCppBridge

/// `SkyPersistence` tells a star uncovered by cloud from a trail: the star shows again at the same
/// spot of sky some frames away, the trail has moved on.
final class SkyPersistenceTests: XCTestCase {

    // MARK: - a synthetic sky

    private static let width = 200
    private static let height = 160

    private struct Sky: LumaSource {
        var width = SkyPersistenceTests.width
        var height = SkyPersistenceTests.height
        var values: [Double]

        init(background: Double = 100) {
            values = [Double](repeating: background,
                              count: SkyPersistenceTests.width * SkyPersistenceTests.height)
        }

        func luma(x: Int, y: Int) -> Double { values[y * width + x] }

        /// A 3x3 spot centred at (x, y), `brightness` above what is there.
        mutating func spot(_ x: Int, _ y: Int, _ brightness: Double = 1000) {
            for dy in -1...1 {
                for dx in -1...1 {
                    let px = x + dx, py = y + dy
                    guard px >= 0, px < width, py >= 0, py < height else { continue }
                    values[py * width + px] += brightness
                }
            }
        }
    }

    /// The pixels of 3x3 spots centred at the given points.
    private func blob(_ centres: [(Int, Int)]) -> SkyPersistenceBlob {
        var pixels: [(x: Int, y: Int)] = []
        for (x, y) in centres {
            for dy in -1...1 {
                for dx in -1...1 { pixels.append((x + dx, y + dy)) }
            }
        }
        let xs = pixels.map(\.x), ys = pixels.map(\.y)
        return SkyPersistenceBlob(bounds: BoundingBox(min: Coord(x: xs.min()!, y: ys.min()!),
                                                      max: Coord(x: xs.max()!, y: ys.max()!)),
                                  pixels: pixels)
    }

    private static let frame = 30

    /// The sky drifts (2, 1) pixels a frame.
    private static func drift(_ other: Int) -> [Double] {
        let d = Double(other - frame)
        return [1, 0, 2 * d, 0, 1, d, 0, 0, 1]
    }

    private func compute(_ blobs: [SkyPersistenceBlob],
                         frames: [Int: Sky],
                         transform: ((Int) -> [Double]?)? = nil) async -> [SkyPersistence]
    {
        let mapping = transform ?? { Self.drift($0) }
        return await SkyPersistenceCalculator.compute(
          blobs: blobs,
          frameIndex: Self.frame,
          transform: { mapping($0) },
          load: { frames[$0] })
    }

    /// Every frame looked at, as bare background, with the blob's own frame holding `current`.
    private func emptyFrames(current: Sky) -> [Int: Sky] {
        var frames = [Self.frame: current]
        for offset in SkyPersistence.offsets { frames[Self.frame + offset] = Sky() }
        return frames
    }

    // MARK: - stars

    func testAStarThatShowsAgainInAFarFrameScoresHigh() async {
        var current = Sky()
        current.spot(80, 70)
        var frames = emptyFrames(current: current)
        // five frames on, drifted by (10, 5); hidden in all the others
        frames[Self.frame + 5]?.spot(90, 75)

        let value = await compute([blob([(80, 70)])], frames: frames)[0]
        XCTAssertGreaterThan(value.persistence, 0.95)
        XCTAssertEqual(value.fraction, 1.0 / 8, accuracy: 1e-9)
    }

    func testAStarSeenThroughBrighterCloudStillScoresHigh() async {
        var current = Sky()
        current.spot(80, 70)
        var frames = emptyFrames(current: current)
        var cloudy = Sky(background: 3000)
        cloudy.spot(70, 65)
        frames[Self.frame - 5] = cloudy

        let value = await compute([blob([(80, 70)])], frames: frames)[0]
        XCTAssertGreaterThan(value.persistence, 0.95)
    }

    func testBrightCloudAloneIsNotTheStar() async {
        var current = Sky()
        current.spot(80, 70)
        var frames: [Int: Sky] = [Self.frame: current]
        for offset in SkyPersistence.offsets { frames[Self.frame + offset] = Sky(background: 5000) }

        let value = await compute([blob([(80, 70)])], frames: frames)[0]
        XCTAssertEqual(value.persistence, 0, accuracy: 1e-9)
        XCTAssertEqual(value.fraction, 0, accuracy: 1e-9)
    }

    func testARotatingSkyIsFollowed() async {
        // 1 degree a frame about the middle
        func rotation(_ other: Int) -> [Double] {
            let a = Double(other - Self.frame) * .pi / 180
            let cx = 100.0, cy = 80.0
            return [cos(a), -sin(a), cx - cos(a) * cx + sin(a) * cy,
                    sin(a),  cos(a), cy - sin(a) * cx - cos(a) * cy,
                    0, 0, 1]
        }
        var current = Sky()
        current.spot(150, 80)
        var frames = emptyFrames(current: current)
        let angle = 20.0 * .pi / 180
        frames[Self.frame + 20]?.spot(Int((100 + 50 * cos(angle)).rounded()),
                                      Int((80 + 50 * sin(angle)).rounded()))

        let value = await compute([blob([(150, 80)])], frames: frames, transform: rotation)[0]
        XCTAssertGreaterThan(value.persistence, 0.95)
    }

    // MARK: - trails

    /// A plane's light in this frame: a line of spots, gone from that spot of sky in the others.
    private let trail = [(40, 40), (43, 40), (46, 40), (49, 40), (52, 40), (55, 40), (58, 40)]

    private func trailSky() -> Sky {
        var sky = Sky()
        for (x, y) in trail { sky.spot(x, y) }
        return sky
    }

    func testAMovedTrailScoresLow() async {
        var frames = emptyFrames(current: trailSky())
        // five frames on it is further along, well off the spot of sky it was at
        for (x, y) in trail { frames[Self.frame + 5]?.spot(x + 60, y + 30) }

        let value = await compute([blob(trail)], frames: frames)[0]
        XCTAssertLessThan(value.persistence, 0.1)
        XCTAssertEqual(value.fraction, 0, accuracy: 1e-9)
    }

    func testATrailCrossingOneUnrelatedStarStillScoresLow() async {
        var frames = emptyFrames(current: trailSky())
        frames[Self.frame + 5]?.spot(49 + 10, 40 + 5)

        let value = await compute([blob(trail)], frames: frames)[0]
        XCTAssertLessThan(value.persistence, 0.4)
        XCTAssertEqual(value.fraction, 0, accuracy: 1e-9)
    }

    // MARK: - nothing to go by

    func testWithNoUsableOffsetBothValuesAreMinusOne() async {
        var current = Sky()
        current.spot(80, 70)
        let star = blob([(80, 70)])
        let frames = emptyFrames(current: current)

        let noHomography = await compute([star], frames: frames, transform: { _ in nil })[0]
        XCTAssertEqual(noHomography, .unknown)
        let noFarFrames = await compute([star], frames: [Self.frame: current])[0]
        XCTAssertEqual(noFarFrames, .unknown)
        let noOwnFrame = await compute([star], frames: [:])[0]
        XCTAssertEqual(noOwnFrame, .unknown)
        let offTheImage = await compute([star], frames: frames,
                                        transform: { _ in [1, 0, 1000, 0, 1, 0, 0, 0, 1] })[0]
        XCTAssertEqual(offTheImage, .unknown)
        XCTAssertEqual(SkyPersistence.unknown.persistence, -1)
        XCTAssertEqual(SkyPersistence.unknown.fraction, -1)
    }

    func testAnOffsetBeforeTheFirstFrameIsSkipped() async {
        var sky = Sky()
        sky.spot(80, 70)
        let loaded = LockedBox([Int]())
        _ = await SkyPersistenceCalculator.compute(
          blobs: [blob([(80, 70)])],
          frameIndex: 3,
          transform: { _ in [1, 0, 0, 0, 1, 0, 0, 0, 1] },
          load: { other -> Sky? in
              loaded.withValue { $0.append(other) }
              return sky
          })
        XCTAssertEqual(loaded.withValue { $0.sorted() }, [1, 3, 5, 8, 13, 23])
    }

    // MARK: - batching and the groups

    func testEachFrameIsLoadedOnceHoweverManyBlobsThereAre() async {
        var sky = Sky()
        var blobs: [SkyPersistenceBlob] = []
        for y in stride(from: 20, to: 140, by: 20) {
            for x in stride(from: 40, to: 160, by: 20) {
                sky.spot(x, y)
                blobs.append(blob([(x, y)]))
            }
        }
        let loads = LockedBox([Int: Int]())
        let image = sky
        let values = await SkyPersistenceCalculator.compute(
          blobs: blobs,
          frameIndex: Self.frame,
          transform: { _ in [1, 0, 0, 0, 1, 0, 0, 0, 1] },
          load: { other -> Sky? in
              loads.withValue { $0[other, default: 0] += 1 }
              return image
          })
        XCTAssertEqual(values.count, blobs.count)
        XCTAssertTrue(values.allSatisfy { $0.persistence > 0.95 && $0.fraction == 1 })
        let counts = loads.withValue { $0 }
        XCTAssertEqual(counts.count, SkyPersistence.offsets.count + 1)
        XCTAssertTrue(counts.values.allSatisfy { $0 == 1 })
    }

    private func group() -> OutlierGroup {
        OutlierGroup(id: 1, size: 1, brightness: 1000,
                     bounds: BoundingBox(min: Coord(x: 1, y: 1), max: Coord(x: 1, y: 1)),
                     frameIndex: 0, imageWidth: 200, imageHeight: 160,
                     pixels: [1000],
                     pixelSet: [SortablePixel(x: 1, y: 1, value: .sixteenBit(1000))])
    }

    func testAGroupWithNoFrameReadsMinusOneForBothTreeTypes() async {
        let group = group()
        for feature in [OutlierGroupFeature.skyPersistence, .skyPersistenceFraction] {
            XCTAssertTrue(feature.isUsed(for: .all))
            XCTAssertTrue(feature.isUsed(for: .isolated))
            let value = await group.decisionTreeValueAsync(for: feature)
            XCTAssertEqual(value, -1)
        }
    }

    func testAGroupReadsItsStoredValuesUntilItsCacheIsCleared() async {
        let group = group()
        await group.set(skyPersistence: SkyPersistence(persistence: 0.75, fraction: 0.25))
        let persistence = await group.decisionTreeValueAsync(for: .skyPersistence)
        let fraction = await group.decisionTreeValueAsync(for: .skyPersistenceFraction)
        XCTAssertEqual(persistence, 0.75)
        XCTAssertEqual(fraction, 0.25)

        await group.clearFeatureValueCache()
        let stored = await group.skyPersistence
        XCTAssertNil(stored)
    }

    /// Only a table model fitted with these features has them worked out ahead of classification.
    func testOnlyATableModelFittedWithThemWantsThem() throws {
        func classifier(_ features: [String]) throws -> TableForestClassifier {
            TableForestClassifier(model: try TableForestModel(
              name: "t", treeType: "isolated", features: features,
              decisionThreshold: 0.5, trashThreshold: 0.1, trees: []))
        }
        XCTAssertTrue(try classifier(["size", "skyPersistence"]).wantsSkyPersistence)
        XCTAssertTrue(try classifier(["skyPersistenceFraction"]).wantsSkyPersistence)
        XCTAssertFalse(try classifier(["size"]).wantsSkyPersistence)
    }
}
