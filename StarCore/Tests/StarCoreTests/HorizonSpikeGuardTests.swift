import XCTest
import StarCppBridge
@testable import StarCore

final class HorizonSpikeGuardTests: XCTestCase {
    func testDashedExcursionsFlattened() {
        var line: [Int?] = Array(repeating: 1000, count: 1600)
        for x in stride(from: 800, to: 1400, by: 40) { for i in 0..<15 { line[x + i] = 900 } }
        let out = CombinedHorizonDetector.suppressSpikes(line, imageWidth: 1600, imageHeight: 2000)
        for x in 800..<1400 { XCTAssertLessThanOrEqual(abs(out[x]! - 1000), 40) }
    }

    func testWideDashesRemoved() {
        var line: [Int?] = Array(repeating: 1000, count: 1600)
        for (s, w) in [(800, 30), (950, 45), (1150, 60)] { for i in 0..<w { line[s + i] = 800 } }
        let out = CombinedHorizonDetector.suppressSpikes(line, imageWidth: 1600, imageHeight: 2000)
        for x in 700..<1300 { XCTAssertEqual(out[x], 1000) }
    }

    func testFragmentedStretchRepaired() {
        var line: [Int?] = Array(repeating: 1000, count: 1600)
        // A dashed stretch sitting on a cloud edge 300 rows above, with nil gaps between dashes.
        for x in stride(from: 1100, to: 1500, by: 20) {
            for i in 0..<10 { line[x + i] = 700 }
            for i in 10..<20 { line[x + i] = nil }
        }
        let out = CombinedHorizonDetector.repairFragmentedStretches(line, imageWidth: 1600, imageHeight: 2000)
        for x in 1120..<1480 { XCTAssertEqual(out[x], 1000) }
        XCTAssertEqual(out[500], 1000)
    }

    func testSmoothStepUntouched() {
        var line: [Int?] = Array(repeating: 1000, count: 1600)
        for x in 800..<1600 { line[x] = 700 }
        let out = CombinedHorizonDetector.repairFragmentedStretches(line, imageWidth: 1600, imageHeight: 2000)
        XCTAssertEqual(out[799], 1000)
        XCTAssertEqual(out[800], 700)
    }

    func testCliffAndNilsKept() {
        var line: [Int?] = Array(repeating: 1000, count: 1600)
        for x in 800..<1600 { line[x] = 700 }
        line[100] = nil
        let out = CombinedHorizonDetector.suppressSpikes(line, imageWidth: 1600, imageHeight: 2000)
        XCTAssertNil(out[100])
        XCTAssertEqual(out[1200], 700)
        XCTAssertEqual(out[400], 1000)
    }

    func testLargeDashOverDarkMountainBridged() {
        var line: [Int?] = Array(repeating: 1000, count: 1600)
        for x in 1300..<1450 { line[x] = 800 }   // 150 columns, 10% of height
        let out = CombinedHorizonDetector.bridgeFragments(line, imageWidth: 1600, imageHeight: 2000)
        for x in 1300..<1450 { XCTAssertEqual(out[x], 1000) }
    }

    func testLargeWideStepKept() {
        var line: [Int?] = Array(repeating: 1000, count: 1600)
        for x in 1000..<1600 { line[x] = 800 }
        let out = CombinedHorizonDetector.bridgeFragments(line, imageWidth: 1600, imageHeight: 2000)
        XCTAssertEqual(out[1300], 800)
    }

    func testBoundedBySeedClampsWanderingWalker() {
        let seed: [Int?] = [500, 500, 500, 500, nil]
        let walker: [Int?] = [505, 300, 700, nil, 100]
        let out = CombinedHorizonDetector.boundedBySeed(walker, seed: seed, imageHeight: 1000)
        XCTAssertEqual(out[0], 505)
        XCTAssertEqual(out[1], 470)   // offsets too scattered to be a shift: band on the seed
        XCTAssertEqual(out[2], 530)
        XCTAssertNil(out[3])
        XCTAssertEqual(out[4], 100)
    }

    /// A seed off by the same amount everywhere (coarse base methods on a thin ground strip)
    /// is corrected by the walker across the width; that is not wandering and is kept, while
    /// a local dash on top of it is still clamped.
    func testBoundedBySeedKeepsAWalkerThatCorrectsTheWholeSeed() {
        let seed: [Int?] = Array(repeating: 731, count: 100)
        var walker: [Int?] = Array(repeating: 768, count: 100)
        for x in 10..<20 { walker[x] = 600 }
        let out = CombinedHorizonDetector.boundedBySeed(walker, seed: seed, imageHeight: 800)
        XCTAssertEqual(out[50], 768)
        XCTAssertEqual(out[15], 768 - 24)
    }

    /// A walker that wanders over most of the width without a common offset moves the median
    /// too, but is not a translation: it stays bounded by the seed itself.
    func testBoundedBySeedDoesNotFollowAWanderingWalker() {
        let seed: [Int?] = Array(repeating: 700, count: 100)
        let walker: [Int?] = (0..<100).map { 700 - 2 * $0 }   // drifts up to 198 rows away
        let out = CombinedHorizonDetector.boundedBySeed(walker, seed: seed, imageHeight: 800)
        XCTAssertEqual(out[5], 690)
        XCTAssertEqual(out[90], 700 - 24)
    }

    /// a7riii per-frame: the walker climbs far above a seed that is near the ridge; clamping it
    /// to the band's upper edge left a ledge, so the per-frame path goes back towards the seed.
    func testPerFrameBoundReturnsTowardsTheSeedWhereTheWalkerClimbsOutOfTheBand() {
        let seed: [Int?] = (0..<100).map { 700 + $0 / 4 }
        var walker = seed
        for x in 0..<20 { walker[x] = seed[x]! - 100 }   // up, onto haze
        for x in 40..<50 { walker[x] = seed[x]! + 100 }  // down: still the band's edge
        for x in 60..<70 { walker[x] = seed[x]! - 20 }   // real terrain within the band
        for x in 80..<90 { walker[x] = seed[x]! - 40 }   // just past it: the edge, as before
        let out = CombinedHorizonDetector.boundedBySeed(walker, seed: seed, imageHeight: 1000,
                                                        perFrame: true)
        XCTAssertEqual(out[10], seed[10]! - 7)   // a quarter of the 30 row band above the seed
        XCTAssertEqual(out[45], seed[45]! + 30)
        XCTAssertEqual(out[65], seed[65]! - 20)
        XCTAssertEqual(out[85], seed[85]! - 30)

        let temporal = CombinedHorizonDetector.boundedBySeed(walker, seed: seed, imageHeight: 1000)
        XCTAssertEqual(temporal[10], seed[10]! - 30)
        XCTAssertEqual(temporal[45], seed[45]! + 30)
    }

    /// a7sii per-frame: the seed is pinned dead flat (DP) well below the ridge the walker found.
    func testPerFrameBoundKeepsAWalkerFarFromADeadFlatSeed() {
        var seed: [Int?] = (0..<100).map { 900 + $0 % 7 * 3 }
        for x in 50..<100 { seed[x] = 972 }
        var walker = seed
        for x in 70..<90 { walker[x] = 880 }
        let out = CombinedHorizonDetector.boundedBySeed(walker, seed: seed, imageHeight: 1000,
                                                        perFrame: true)
        XCTAssertEqual(out[80], 880)
        let temporal = CombinedHorizonDetector.boundedBySeed(walker, seed: seed, imageHeight: 1000)
        XCTAssertEqual(temporal[80], 942)
    }

    /// A real flat horizon, or a seed that is not flat (a jagged ridge): a walker that climbed
    /// out of the band is not believed over the seed, only given `climbedWalkerLift` above it.
    func testPerFrameBoundStillTrustsAFlatSeedNearbyAndAJaggedOne() {
        let flat: [Int?] = Array(repeating: 800, count: 100)
        var walker = flat
        for x in 20..<30 { walker[x] = 750 }   // 50 rows: climbed, under 2.5 bands (75)
        let near = CombinedHorizonDetector.boundedBySeed(walker, seed: flat, imageHeight: 1000,
                                                         perFrame: true)
        XCTAssertEqual(near[25], 793)

        // A seed flat from edge to edge is a flat horizon, however far the walker went.
        var climbed = flat
        for x in 20..<30 { climbed[x] = 600 }
        let far = CombinedHorizonDetector.boundedBySeed(climbed, seed: flat, imageHeight: 1000,
                                                        perFrame: true)
        XCTAssertEqual(far[25], 793)

        let jagged: [Int?] = (0..<100).map { 800 + ($0 % 10) * 4 }
        var wandering = jagged
        for x in 20..<30 { wandering[x] = 600 }
        let out = CombinedHorizonDetector.boundedBySeed(wandering, seed: jagged, imageHeight: 1000,
                                                        perFrame: true)
        XCTAssertEqual(out[25], jagged[25]! - 7)
    }

    /// a7sii per-frame: DP's flat stretch under the mountain is just under a fifth of the width.
    func testPerFrameBoundTakesAFlatSeedOverASixthOfTheWidthAsDegenerate() {
        var seed: [Int?] = (0..<100).map { 900 + $0 % 7 * 3 }
        for x in 84..<100 { seed[x] = 972 }
        var walker = seed
        for x in 88..<96 { walker[x] = 880 }
        let out = CombinedHorizonDetector.boundedBySeed(walker, seed: seed, imageHeight: 1000,
                                                        perFrame: true)
        XCTAssertEqual(out[90], 880)
    }

    /// A short flat stretch of seed is ordinary terrain and keeps its authority.
    func testPerFrameBoundTrustsAShortFlatStretchOfSeed() {
        var seed: [Int?] = (0..<100).map { 900 + $0 % 7 * 3 }
        for x in 88..<100 { seed[x] = 972 }
        var walker = seed
        for x in 90..<98 { walker[x] = 880 }
        let out = CombinedHorizonDetector.boundedBySeed(walker, seed: seed, imageHeight: 1000,
                                                        perFrame: true)
        XCTAssertEqual(out[92], 965)
    }

    /// a9-3 per-frame: the chosen brush fell to the water line, a smaller one stayed on the
    /// shore the base methods found.
    func testFallenWalkerTakesTheWalkerByABackedSeed() {
        let seed: [Int?] = Array(repeating: 800, count: 10)
        var chosen: [Int?] = Array(repeating: 845, count: 10)
        chosen[0] = 825   // within a band (30) of the seed
        chosen[1] = nil
        let other: [Int?] = Array(repeating: 795, count: 10)
        let further: [Int?] = Array(repeating: 770, count: 10)
        let out = CombinedHorizonDetector.recoverFallenWalker(
            chosen, walkers: [further, chosen, other], seed: seed,
            witnesses: [[], seed, other], imageHeight: 1000)
        XCTAssertEqual(out, [825, nil] + Array(repeating: 795, count: 8))
    }

    /// The aurora case: the seed sits on cloud with one base method behind it, so the walker
    /// below it stays.  So does a walker that climbed, and one with no walker near the seed.
    func testFallenWalkerLeftAloneWithoutBackingOrAnAlternative() {
        let seed: [Int?] = Array(repeating: 800, count: 10)
        let fallen: [Int?] = Array(repeating: 900, count: 10)
        let near: [Int?] = Array(repeating: 800, count: 10)
        let lower: [Int?] = Array(repeating: 880, count: 10)
        XCTAssertEqual(CombinedHorizonDetector.recoverFallenWalker(
            fallen, walkers: [near, fallen], seed: seed,
            witnesses: [near, lower, lower], imageHeight: 1000), fallen)
        XCTAssertEqual(CombinedHorizonDetector.recoverFallenWalker(
            fallen, walkers: [lower, fallen], seed: seed,
            witnesses: [near, near], imageHeight: 1000), fallen)
        let climbed: [Int?] = Array(repeating: 700, count: 10)
        XCTAssertEqual(CombinedHorizonDetector.recoverFallenWalker(
            climbed, walkers: [near, climbed], seed: seed,
            witnesses: [near, near], imageHeight: 1000), climbed)
    }

    func testOpeningRemovesPointStarsAndKeepsEdge() {
        let w = 40, h = 40
        var plane = [UInt8](repeating: 0, count: w * h)
        for y in 0..<20 { for x in 0..<w { plane[y * w + x] = 200 } }   // bright sky over dark ground
        plane[30 * w + 10] = 255                                          // a star on the ground
        plane[31 * w + 25] = 255; plane[31 * w + 26] = 255
        let out = CombinedHorizonDetector.openedPlane(plane, width: w, height: h, channels: 1, radius: 2)
        XCTAssertEqual(out[30 * w + 10], 0)
        XCTAssertEqual(out[31 * w + 25], 0)
        XCTAssertEqual(out[5 * w + 5], 200)
        XCTAssertEqual(out[19 * w + 20], 200)
        XCTAssertEqual(out[20 * w + 20], 0)
    }

    private func ridge() -> [Int?] { (0..<1600).map { 1000 + Int(40 * sin(Double($0) / 120)) } }

    func testDetachedFlatHighRunRepaired() {
        var line = ridge()
        let truth = line
        for x in 600..<1000 { line[x] = 700 }
        let out = CombinedHorizonDetector.repairDetachedFlatRuns(line, imageWidth: 1600, imageHeight: 2000)
        for x in 600..<1000 { XCTAssertLessThan(abs(out[x]! - truth[x]!), 60) }
        XCTAssertEqual(out[300], truth[300])
        XCTAssertEqual(out[1200], truth[1200])
    }

    func testFlatRunAtImageEdgeRepaired() {
        var line = ridge()
        for x in 1300..<1600 { line[x] = 700 }
        let out = CombinedHorizonDetector.repairDetachedFlatRuns(line, imageWidth: 1600, imageHeight: 2000)
        for x in 1300..<1600 { XCTAssertEqual(out[x], line[1299]) }
    }

    func testGenuinelyFlatHorizonAndCliffUntouched() {
        let flat: [Int?] = Array(repeating: 1000, count: 1600)
        XCTAssertEqual(CombinedHorizonDetector.repairDetachedFlatRuns(flat, imageWidth: 1600, imageHeight: 2000), flat)
        var cliff = ridge()
        for x in 800..<1600 { cliff[x] = 700 + (x % 3) * 40 }   // jittery, not quiet
        XCTAssertEqual(CombinedHorizonDetector.repairDetachedFlatRuns(cliff, imageWidth: 1600, imageHeight: 2000), cliff)
        var below = ridge()
        for x in 600..<1000 { below[x] = 1300 }   // flat run below (ground side): kept
        XCTAssertEqual(CombinedHorizonDetector.repairDetachedFlatRuns(below, imageWidth: 1600, imageHeight: 2000), below)
    }

    func testStairSteppedHighRunRepaired() {
        // 30-column steps of 2px: every step is shorter than width/40 (40) and the line moves
        // more than 1px between steps, so the old 1px-flat runs never reach minLen and nothing
        // was repaired.  Total range stays inside 1.5% of the height, so it is one quiet run.
        var line = ridge()
        let truth = line
        for x in 500..<1600 { line[x] = 760 + 2 * min((x - 500) / 30, 14) }
        let out = CombinedHorizonDetector.repairDetachedFlatRuns(line, imageWidth: 1600, imageHeight: 2000)
        for x in 500..<900 { XCTAssertLessThan(abs(out[x]! - truth[x]!), 100, "x=\(x)") }
        XCTAssertEqual(out[400], truth[400])
    }

    func testStaircaseKeptWhenChainingOff() {
        // The temporal guess turns chaining off: real terrain with long plateaus must stay.
        var line = ridge()
        for x in 500..<1600 { line[x] = 760 + 2 * min((x - 500) / 30, 14) }
        XCTAssertEqual(CombinedHorizonDetector.repairDetachedFlatRuns(
            line, imageWidth: 1600, imageHeight: 2000, chainSteps: false), line)
    }

    func testGentleRealSlopeUntouched() {
        // 1px per column over 60 columns: consecutive columns are within 1px (the old run
        // test) but the total rise (60px) exceeds 1.5% of the height, so it is a slope.
        var line = ridge()
        for x in 600..<660 { line[x] = 760 - (x - 600) }
        XCTAssertEqual(CombinedHorizonDetector.repairDetachedFlatRuns(line, imageWidth: 1600, imageHeight: 2000), line)
    }

    func testA91StaircaseRepaired() {
        // a9-1 shape at 1600x1066: a flat run ~30px above its neighbours, then a 1px staircase
        // climbing ~26px across 500 columns.  The total (46px) is beyond the old 1.5% cap.
        // The left neighbour is a bumpy ridge (not itself a flat run, which would be excluded as a reference).
        var line: [Int?] = (0..<1600).map { 962 + ($0 % 3) * 3 }
        for x in 1030..<1100 { line[x] = 932 }
        for x in 1100..<1600 { line[x] = 912 - (x - 1100) * 26 / 500 }
        let out = CombinedHorizonDetector.repairDetachedFlatRuns(line, imageWidth: 1600, imageHeight: 1066)
        for x in 1100..<1600 { XCTAssertGreaterThan(out[x]!, line[x]! + 15, "x=\(x)") }
        XCTAssertEqual(out[900], line[900])
    }

    func testA91StaircaseBesideFlatLedgeRepaired() {
        // a9-1 frames 0329/0493: a 1px-flat ledge at 963 (itself a candidate run) sits just left of
        // the high staircase.  While the ledge is excluded, the reference sees only the ~948 ridge
        // further left and the staircase (~910) misses the 4% margin; with the ledge counted as the
        // honest neighbour it is ~53px below and the staircase is repaired.
        var line: [Int?] = (0..<1600).map { 945 + ($0 % 3) * 3 }
        for x in 880..<1020 { line[x] = 963 }
        for x in 1020..<1030 { line[x] = 968 + (x % 3) * 2 }
        for x in 1030..<1100 { line[x] = 932 }
        for x in 1100..<1600 { line[x] = 910 - (x - 1100) / 250 }
        let out = CombinedHorizonDetector.repairDetachedFlatRuns(line, imageWidth: 1600, imageHeight: 1066)
        for x in 1100..<1600 { XCTAssertGreaterThan(out[x]!, line[x]! + 15, "x=\(x)") }
        XCTAssertEqual(out[900], line[900])  // the honest ledge is untouched
        XCTAssertEqual(out[300], line[300])
    }

    func testRidgePlateausUntouched() {
        // A real ridge with 1px plateaus only a few columns long (under width/160 each) never chains.
        var line = ridge()
        for x in 600..<1000 { line[x] = 900 - ((x - 600) / 3) }
        XCTAssertEqual(CombinedHorizonDetector.repairDetachedFlatRuns(line, imageWidth: 1600, imageHeight: 2000), line)
    }

    func testFlatRunSpanningMostOfWidthRepaired() {
        // Flat run over all but the first two columns: fewer than 3 trusted columns exist,
        // so only the any-distance fallback can find the reference.
        var line = ridge()
        let truth = line
        for x in 2..<1600 { line[x] = 700 }
        let out = CombinedHorizonDetector.repairDetachedFlatRuns(line, imageWidth: 1600, imageHeight: 2000)
        for x in 300..<1500 { XCTAssertLessThan(abs(out[x]! - truth[x]!), 400, "x=\(x)") }
    }

    func testFullWidthFlatHorizonStillUntouched() {
        let flat: [Int?] = Array(repeating: 700, count: 1600)
        XCTAssertEqual(CombinedHorizonDetector.repairDetachedFlatRuns(flat, imageWidth: 1600, imageHeight: 2000), flat)
    }

    func testFlatRunKeepsNils() {
        var line = ridge()
        for x in 600..<1000 { line[x] = 700 }
        line[100] = nil
        line[800] = nil
        let out = CombinedHorizonDetector.repairDetachedFlatRuns(line, imageWidth: 1600, imageHeight: 2000)
        XCTAssertNil(out[100])
        XCTAssertNil(out[800])
    }

    func testOtsuCropEdgeColumnsAreNoAnswer() {
        let line: [Int?] = [500, 501, 502, 640, nil, 900]
        XCTAssertEqual(CombinedHorizonDetector.withoutCropEdge(line, cropRow: 500),
                       [nil, nil, 502, 640, nil, 900])
    }

    /// Sky, then ground that is dark but for bright lights low on the left.  A crop from mid-frame
    /// is dark from its first row and, being centred, wins the sweep: it used to be reported as a
    /// flat line there.
    func testOtsuDoesNotReportItsCropEdge() async throws {
        let w = 160, h = 120
        var plane = [UInt8](repeating: 10, count: w * h * 3)
        for i in 0..<(w * 40 * 3) { plane[i] = 120 }                  // sky above row 40
        for y in 100..<h { for i in (y * w * 3)..<((y * w + w / 2) * 3) { plane[i] = 220 } }   // lights
        let image = try XCTUnwrap(plane.withUnsafeMutableBytes { bytes -> PixelatedImage? in
            let mat = MatWrapper(width: w, height: h,
                                 cvType: MatWrapper.cvType(forBitsPerComponent: 8, componentsPerPixel: 3),
                                 bytesPerRow: w * 3, data: bytes.baseAddress!, takeOwnership: false)
            return mat.clone().flatMap { PixelatedImage(mat: $0) }
        })
        let found = await CombinedHorizonDetector.runOtsu(scaled: image, image: image)
        // The winning crop's whole line is its own edge, so no column is answered.
        XCTAssertEqual(found, Array(repeating: nil, count: w))
    }

    // Edge ledges, 1600x1066, modelled on p0-11_30_2024-a9-1: ground at row 880, a quiet
    // stretch at each edge about 40 rows above it, ending in a sharp step.
    private func ledgeLine() -> [Int?] {
        var line: [Int?] = Array(repeating: 880, count: 1600)
        for x in 0..<197 { line[x] = 838 + x % 3 }
        for x in 1310..<1360 { line[x] = 862 }   // an inner step of 18 before the real break
        for x in 1360..<1600 { line[x] = 840 }
        return line
    }

    private func ledges(_ line: [Int?]) -> [Int?] {
        CombinedHorizonDetector.repairEdgeLedges(line, imageWidth: 1600, imageHeight: 1066)
    }

    func testEdgeLedgesRepaired() {
        let out = ledges(ledgeLine())
        XCTAssertEqual(out, Array(repeating: Optional(880), count: 1600))
    }

    func testEdgeLedgeKeepsNils() {
        var line = ledgeLine()
        line[0] = nil; line[50] = nil; line[1599] = nil; line[800] = nil
        let out = ledges(line)
        for x in [0, 50, 800, 1599] { XCTAssertNil(out[x]) }
        XCTAssertEqual(out[1], 880)
        XCTAssertEqual(out[1598], 880)
    }

    func testRidgeRisingToTheEdgeUntouched() {
        let line: [Int?] = (0..<1600).map { $0 < 300 ? 780 + $0 / 3 : 880 }
        XCTAssertEqual(ledges(line), line)
    }

    func testEdgeStretchesThatAreNotLedgesUntouched() {
        func line(_ edge: (Int) -> Int?) -> [Int?] { (0..<1600).map { edge($0) ?? 880 } }
        let tall = line { $0 < 200 ? 780 : nil }        // over 8% of the height: a real object
        let wide = line { $0 < 500 ? 840 : nil }        // wider than width/4
        let jittery = line { $0 < 200 ? 820 + ($0 / 10 % 2) * 40 : nil }
        let below = line { $0 < 200 ? 920 : nil }
        // Past the step the line is jagged, or still descending inward.
        let jagged = line { $0 < 200 ? 840 : 880 + ($0 / 10 % 2) * 20 }
        let descending = line { $0 < 200 ? 840 : min(940, 870 + ($0 - 200) / 4) }
        for (name, input) in [("tall", tall), ("wide", wide), ("jittery", jittery),
                              ("below", below), ("jagged", jagged), ("descending", descending)] {
            XCTAssertEqual(ledges(input), input, name)
        }
    }

    func testEdgeLedgeRepairOffWithoutChaining() {
        // Too low for the flat-run repair, so only the ledge repair can move it.
        let line: [Int?] = (0..<1600).map { $0 < 200 ? 845 : 880 }
        let off = CombinedHorizonDetector.suppressSpikes(line, imageWidth: 1600, imageHeight: 1066,
                                                         chainSteps: false)
        let on = CombinedHorizonDetector.suppressSpikes(line, imageWidth: 1600, imageHeight: 1066)
        XCTAssertEqual(off, line)
        XCTAssertEqual(on, Array(repeating: Optional(880), count: 1600))
    }
}
