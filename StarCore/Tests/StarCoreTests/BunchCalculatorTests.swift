import XCTest
import StarCppBridge
@testable import StarCore

/// `BunchCalculator` flood fills a blob's pixels into connected clusters, and
/// `calculateBunchData` reduces that to the (count, median, max) triple the decision tree
/// consumes as an outlier feature.  A blob made of one solid streak and a blob made of
/// scattered specks have very different bunch counts, which is what makes the feature useful —
/// so the clustering has to be right.
final class BunchCalculatorTests: XCTestCase {

    private func pixels(_ coords: [(Int, Int)]) -> Set<SortablePixel> {
        Set(coords.map { SortablePixel(x: $0.0, y: $0.1, value: .sixteenBit(1000)) })
    }

    /// The bounds have to enclose every pixel: `BunchCalculator` indexes a flat array by
    /// position relative to `bounds.min`, so a pixel outside them would run off the end.
    private func bounds(_ coords: [(Int, Int)]) -> BoundingBox {
        BoundingBox(min: Coord(x: coords.map(\.0).min()!, y: coords.map(\.1).min()!),
                    max: Coord(x: coords.map(\.0).max()!, y: coords.map(\.1).max()!))
    }

    private func bunches(_ coords: [(Int, Int)], maxPixelDistance: Int) -> [Set<SortablePixel>] {
        BunchCalculator(from: pixels(coords),
                        with: bounds(coords),
                        maxPixelDistance: maxPixelDistance).calculateBunches()
    }

    // MARK: - degenerate inputs

    func testNoPixelsMeansNoBunches() {
        let calculator = BunchCalculator(from: [],
                                         with: BoundingBox(min: Coord(x: 0, y: 0),
                                                           max: Coord(x: 9, y: 9)),
                                         maxPixelDistance: 1)
        XCTAssertTrue(calculator.calculateBunches().isEmpty)
    }

    func testASinglePixelIsOneBunchOfOne() {
        let result = bunches([(5, 5)], maxPixelDistance: 1)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.count, 1)
    }

    // MARK: - connectivity

    /// A solid horizontal run is one bunch — the shape an airplane trail actually has.
    func testAContiguousRunIsASingleBunch() {
        let run = (0..<10).map { ($0, 0) }
        let result = bunches(run, maxPixelDistance: 1)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.count, 10)
    }

    func testAContiguousDiagonalIsASingleBunch() {
        let diagonal = (0..<10).map { ($0, $0) }
        let result = bunches(diagonal, maxPixelDistance: 1)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.count, 10)
    }

    func testASolidBlockIsASingleBunch() {
        var block: [(Int, Int)] = []
        for x in 0..<5 { for y in 0..<5 { block.append((x, y)) } }
        let result = bunches(block, maxPixelDistance: 1)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.count, 25)
    }

    /// Two runs far enough apart stay separate, which is what gives a speckled blob a high
    /// bunch count.
    func testTwoDistantClustersAreTwoBunches() {
        let coords = (0..<5).map { ($0, 0) } + (0..<5).map { ($0 + 50, 0) }
        let result = bunches(coords, maxPixelDistance: 1)
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result.map(\.count).sorted(), [5, 5])
    }

    func testEveryPixelEndsUpInExactlyOneBunch() {
        let coords = (0..<6).map { ($0, 0) } + (0..<6).map { ($0 + 40, 20) } + [(80, 80)]
        let result = bunches(coords, maxPixelDistance: 1)

        XCTAssertEqual(result.reduce(0) { $0 + $1.count }, coords.count,
                       "the bunches do not account for every pixel")
        var seen: Set<SortablePixel> = []
        for bunch in result {
            XCTAssertTrue(seen.isDisjoint(with: bunch), "a pixel landed in two bunches")
            seen.formUnion(bunch)
        }
        XCTAssertEqual(seen.count, coords.count)
    }

    func testScatteredPixelsEachFormTheirOwnBunch() {
        let scattered = (0..<6).map { ($0 * 20, $0 * 20) }
        let result = bunches(scattered, maxPixelDistance: 1)
        XCTAssertEqual(result.count, 6)
        XCTAssertEqual(Set(result.map(\.count)), [1])
    }

    // MARK: - maxPixelDistance

    /// `maxPixelDistance` is the number of empty pixels tolerated between two members, so the
    /// scan window reaches `maxPixelDistance + 1` in every direction and the default of 0 means
    /// the eight touching neighbours.
    ///
    /// This was the source of a real non-determinism: the window used to reach `d + 1` backwards
    /// but only `d` forwards, because the loops are half open and the upper bound was not
    /// adjusted for that.  A gap of exactly `d + 1` then merged or not depending on which end the
    /// flood fill started from, and since the seeds came out of a `Set` the answer could differ
    /// between runs of the same frame.  At production's `maxBunchDistance` of 2 that was a gap of
    /// 3: forward seeding gave 2 bunches, reverse gave 1.
    ///
    /// Raising the tolerance bridges gaps, which is the knob's whole purpose.
    func testRaisingTheToleranceMergesClustersAcrossAGap() {
        // two runs with a three pixel gap between them (x 2 to x 5)
        let coords = [(0, 0), (1, 0), (2, 0), (5, 0), (6, 0), (7, 0)]

        XCTAssertEqual(bunches(coords, maxPixelDistance: 1).count, 2,
                       "a gap of 3 is past the reach of a tolerance of 1")
        XCTAssertEqual(bunches(coords, maxPixelDistance: 3).count, 1,
                       "a tolerance of 3 reaches a gap of 3 in either direction")
    }

    /// The threshold, stated exactly: a gap of `d + 1` merges and a gap of `d + 2` does not.
    /// Both sides of it have to be sharp, or the boundary is ambiguous again.
    func testTheMergeThresholdIsExactlyOnePastTheTolerance() {
        for tolerance in 0...4 {
            let merging = [(0, 0), (1, 0)]
                        + [(1 + tolerance + 1, 0), (2 + tolerance + 1, 0)]
            XCTAssertEqual(bunches(merging, maxPixelDistance: tolerance).count, 1,
                           "tolerance \(tolerance) should bridge a gap of \(tolerance + 1)")

            let separating = [(0, 0), (1, 0)]
                           + [(1 + tolerance + 2, 0), (2 + tolerance + 2, 0)]
            XCTAssertEqual(bunches(separating, maxPixelDistance: tolerance).count, 2,
                           "tolerance \(tolerance) should not bridge a gap of \(tolerance + 2)")
        }
    }

    /// The window has to reach equally far in both directions.  When it did not, whether two
    /// pixels joined depended on which of them the flood fill reached first.
    func testTheNeighbourhoodReachesEquallyFarInEveryDirection() {
        // a centre pixel with one neighbour at the threshold distance on each of the four sides,
        // each tested on its own so nothing else can bridge it
        let gap = 3          // the ambiguous distance at maxPixelDistance 2
        let centre = (10, 10)
        let neighbours: [(String, (Int, Int))] = [
          ("left",  (10 - gap - 1, 10)),
          ("right", (10 + gap + 1, 10)),
          ("above", (10, 10 - gap - 1)),
          ("below", (10, 10 + gap + 1)),
        ]
        for (direction, neighbour) in neighbours {
            let result = bunches([centre, neighbour], maxPixelDistance: gap)
            XCTAssertEqual(result.count, 1,
                           "a neighbour \(gap + 1) pixels to the \(direction) did not join")
        }
    }

    func testTheNeighbourhoodReachesDiagonallyToo() {
        let gap = 2
        let centre = (10, 10)
        for dx in [-(gap + 1), gap + 1] {
            for dy in [-(gap + 1), gap + 1] {
                let result = bunches([centre, (10 + dx, 10 + dy)], maxPixelDistance: gap)
                XCTAssertEqual(result.count, 1,
                               "a diagonal neighbour at \(dx),\(dy) did not join")
            }
        }
    }

    // MARK: - determinism

    /// The three bunch values are decision-tree features, so the same pixels have to give the
    /// same answer every time.  A `Set` was being iterated to pick the seeds, and Set order is
    /// not guaranteed stable between processes.
    func testRepeatedRunsOverTheSamePixelsAgree() {
        let coords = [(0, 0), (1, 0), (2, 1), (5, 1), (6, 2), (7, 2),
                      (20, 20), (21, 21), (24, 22),
                      (40, 5), (43, 5), (46, 5),
                      (60, 60)]

        let first = bunches(coords, maxPixelDistance: maxBunchDistance)
        let fingerprint = { (result: [Set<SortablePixel>]) -> [[String]] in
            result.map { $0.map(\.description).sorted() }
        }
        let expected = fingerprint(first)

        for run in 1...25 {
            let again = bunches(coords, maxPixelDistance: maxBunchDistance)
            XCTAssertEqual(fingerprint(again), expected,
                           "run \(run) partitioned the same pixels differently")
        }
    }

    /// The same, phrased as the features actually consumed: count, median and max.
    func testTheBunchFeaturesAreStableAcrossRuns() {
        let coords = [(0, 0), (1, 0), (4, 0), (7, 0), (30, 30), (31, 30), (34, 33)]
        let group = OutlierGroup(id: 1, size: UInt(coords.count), brightness: 1000,
                                 bounds: bounds(coords), frameIndex: 0,
                                 imageWidth: 1000, imageHeight: 500, pixels: [],
                                 pixelSet: pixels(coords))

        let expected = calculateBunchData(from: group, maxPixelDistance: maxBunchDistance)
        for run in 1...25 {
            let again = calculateBunchData(from: group, maxPixelDistance: maxBunchDistance)
            XCTAssertEqual(again.0, expected.0, "run \(run): bunchCount moved")
            XCTAssertEqual(again.1, expected.1, "run \(run): medianBunchSize moved")
            XCTAssertEqual(again.2, expected.2, "run \(run): maxBunchSize moved")
        }
    }

    /// Insertion order into the `Set` must not matter either — it is what decides hash order
    /// within a single process, and the old code seeded straight off it.
    func testTheInsertionOrderOfThePixelsDoesNotMatter() {
        let coords = [(0, 0), (1, 0), (4, 0), (7, 0), (30, 30), (31, 30), (34, 33), (50, 1)]
        let boundingBox = bounds(coords)

        func partition(_ ordered: [(Int, Int)]) -> [[String]] {
            var set: Set<SortablePixel> = []
            for c in ordered {
                set.insert(SortablePixel(x: c.0, y: c.1, value: .sixteenBit(1000)))
            }
            let result = BunchCalculator(from: set, with: boundingBox,
                                         maxPixelDistance: maxBunchDistance).calculateBunches()
            return result.map { $0.map(\.description).sorted() }.sorted { ($0.first ?? "") < ($1.first ?? "") }
        }

        let forward = partition(coords)
        XCTAssertEqual(partition(coords.reversed()), forward,
                       "reversing the insertion order changed the partition")
        XCTAssertEqual(partition(coords.sorted { $0.1 < $1.1 }), forward)
        XCTAssertEqual(partition(coords.shuffled()), forward)
    }

    /// Bunches come back seeded in row major order, which is what makes the array itself — not
    /// just the partition — reproducible.
    func testBunchesComeBackInRowMajorSeedOrder() {
        // three well separated clusters, listed out of order
        let coords = [(50, 50), (51, 50),
                      (0, 0), (1, 0),
                      (20, 25), (21, 25)]
        let result = bunches(coords, maxPixelDistance: 1)
        XCTAssertEqual(result.count, 3)

        // the first bunch found should be the one containing the topmost, leftmost pixel
        let firstSeedRow = result.map { $0.map(\.y).min()! }
        XCTAssertEqual(firstSeedRow, [0, 25, 50],
                       "bunches should be discovered top to bottom")
    }

    func testTheBunchCountFallsAsToleranceRises() {
        // three clusters, separated by gaps of 5 (x 1 to 6) and 11 (x 7 to 18)
        let coords = [(0, 0), (1, 0), (6, 0), (7, 0), (18, 0), (19, 0)]

        XCTAssertEqual(bunches(coords, maxPixelDistance: 1).count, 3,
                       "both gaps are out of reach at a tolerance of 1")
        XCTAssertEqual(bunches(coords, maxPixelDistance: 5).count, 2,
                       "a tolerance of 5 closes the first gap but not the second")
        XCTAssertEqual(bunches(coords, maxPixelDistance: 11).count, 1,
                       "a tolerance of 11 closes both")
    }

    /// However the clusters end up divided, the tolerance can only ever merge — so the count is
    /// non-increasing across the sweep, and a large enough tolerance collapses everything.
    func testTheBunchCountNeverRisesAsToleranceRises() {
        let coords = [(0, 0), (1, 0), (6, 0), (7, 0), (18, 0), (19, 0)]
        var previous = Int.max
        for tolerance in 1...25 {
            let count = bunches(coords, maxPixelDistance: tolerance).count
            XCTAssertLessThanOrEqual(count, previous,
                                     "tolerance \(tolerance) produced more bunches than \(tolerance - 1)")
            previous = count
        }
        XCTAssertEqual(previous, 1, "a large enough tolerance should merge everything")
    }

    /// `maxBunchDistance` is the shared constant the rest of the code passes in, so it needs to
    /// be large enough to hold a diagonal line together.
    func testTheSharedBunchDistanceHoldsADiagonalTogether() {
        XCTAssertEqual(maxBunchDistance, 2)
        let diagonal = (0..<12).map { ($0 * 2, $0 * 2) }   // 2 pixel steps
        XCTAssertEqual(bunches(diagonal, maxPixelDistance: maxBunchDistance).count, 1)
    }

    // MARK: - frontier order

    /// The flood fill pops its frontier from the end; the partition must be exactly what a
    /// first-in-first-out fill gives.  The reference below is a queue walked with a head index,
    /// seeded in row major order, with the neighbourhood written out as "within
    /// `maxPixelDistance + 1` in both axes".
    func testPartitionMatchesQueueReference() {
        struct SplitMix: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 {
                state &+= 0x9E3779B97F4A7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
                z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
                return z ^ (z >> 31)
            }
        }

        func reference(_ set: Set<SortablePixel>, distance: Int) -> [Set<SortablePixel>] {
            let seeds = set.sorted { $0.y == $1.y ? $0.x < $1.x : $0.y < $1.y }
            let reach = distance + 1
            var handled: Set<SortablePixel> = []
            var result: [Set<SortablePixel>] = []
            for seed in seeds where !handled.contains(seed) {
                handled.insert(seed)
                var queue = [seed]
                var head = 0
                var bunch: Set<SortablePixel> = []
                while head < queue.count {
                    let current = queue[head]
                    head += 1
                    bunch.insert(current)
                    for other in seeds where !handled.contains(other)
                        && abs(other.x - current.x) <= reach
                        && abs(other.y - current.y) <= reach
                    {
                        handled.insert(other)
                        queue.append(other)
                    }
                }
                result.append(bunch)
            }
            return result
        }

        var rng = SplitMix(state: 491)
        for trial in 0..<200 {
            let distance = trial % 4                       // 0...3
            var coords = Set<Int>()                        // packed x * 1000 + y
            var points: [(Int, Int)] = []
            func add(_ x: Int, _ y: Int) {
                if coords.insert(x * 1000 + y).inserted { points.append((x, y)) }
            }

            if trial % 2 == 0 {
                // uniform scatter over a small grid, density varies per trial
                let side = Int.random(in: 8...30, using: &rng)
                let count = Int.random(in: 1...(side * side / 3 + 1), using: &rng)
                for _ in 0..<count {
                    add(Int.random(in: 0..<side, using: &rng),
                        Int.random(in: 0..<side, using: &rng))
                }
            } else {
                // short runs placed so neighbouring runs sit a gap of exactly
                // `distance + 1` (merges) or `distance + 2` (separate) apart
                var x = Int.random(in: 0...3, using: &rng)
                for _ in 0..<Int.random(in: 2...8, using: &rng) {
                    let y = Int.random(in: 0...6, using: &rng)
                    for step in 0..<Int.random(in: 1...5, using: &rng) { add(x + step, y) }
                    x += 5 + distance + Int.random(in: 1...2, using: &rng)
                }
            }

            let set = pixels(points)
            let actual = BunchCalculator(from: set, with: bounds(points),
                                         maxPixelDistance: distance).calculateBunches()
            let expected = reference(set, distance: distance)
            XCTAssertEqual(actual, expected,
                           "trial \(trial) (distance \(distance)) partitioned \(points.count) pixels differently")
        }
    }

    // MARK: - calculateBunchData

    /// The triple is (number of bunches, median bunch size, largest bunch size).
    func testBunchDataReportsCountMedianAndMaximum() {
        // three clusters of 1, 3 and 5 pixels, far apart
        let coords = [(0, 0)]
                   + (0..<3).map { ($0 + 30, 0) }
                   + (0..<5).map { ($0 + 60, 0) }
        let group = OutlierGroup(id: 1, size: UInt(coords.count), brightness: 1000,
                                 bounds: bounds(coords), frameIndex: 0,
                                 imageWidth: 1000, imageHeight: 500, pixels: [],
                                 pixelSet: pixels(coords))

        let (count, median, largest) = calculateBunchData(from: group, maxPixelDistance: 1)
        XCTAssertEqual(count, 3)
        XCTAssertEqual(largest, 5)
        // sizes sort to [1, 3, 5] and the median index is 3/2 == 1
        XCTAssertEqual(median, 3)
    }

    func testASolidStreakIsOneBunchWhoseMedianIsItsSize() {
        let coords = (0..<20).map { ($0, 0) }
        let group = OutlierGroup(id: 1, size: 20, brightness: 1000,
                                 bounds: bounds(coords), frameIndex: 0,
                                 imageWidth: 1000, imageHeight: 500, pixels: [],
                                 pixelSet: pixels(coords))

        let (count, median, largest) = calculateBunchData(from: group, maxPixelDistance: 1)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(median, 20)
        XCTAssertEqual(largest, 20)
    }

    /// The feature only earns its place if a streak and a scatter of the same pixel count come
    /// out differently.
    func testAStreakAndAScatterOfEqualSizeAreDistinguishable() {
        let streakCoords = (0..<10).map { ($0, 0) }
        let scatterCoords = (0..<10).map { ($0 * 20, 0) }

        func data(_ coords: [(Int, Int)]) -> (Int, Int, Int) {
            let group = OutlierGroup(id: 1, size: UInt(coords.count), brightness: 1000,
                                     bounds: bounds(coords), frameIndex: 0,
                                 imageWidth: 1000, imageHeight: 500, pixels: [],
                                     pixelSet: pixels(coords))
            return calculateBunchData(from: group, maxPixelDistance: 1)
        }

        let streak = data(streakCoords), scatter = data(scatterCoords)
        XCTAssertEqual(streak.0, 1)
        XCTAssertEqual(scatter.0, 10)
        XCTAssertGreaterThan(streak.2, scatter.2)
    }

    func testTheLargestBunchIsNeverSmallerThanTheMedian() {
        let coords = [(0, 0), (1, 0), (2, 0), (3, 0)]
                   + [(40, 0), (41, 0)]
                   + [(80, 0)]
        let group = OutlierGroup(id: 1, size: UInt(coords.count), brightness: 1000,
                                     bounds: bounds(coords), frameIndex: 0,
                                 imageWidth: 1000, imageHeight: 500, pixels: [],
                                     pixelSet: pixels(coords))
        let (count, median, largest) = calculateBunchData(from: group, maxPixelDistance: 1)
        XCTAssertEqual(count, 3)
        XCTAssertGreaterThanOrEqual(largest, median)
        XCTAssertEqual(largest, 4)
    }

    // MARK: - against the old implementation

    /// The occupancy map replaced an array of `SortablePixel?` over the box; what comes out,
    /// pixel values and order of bunches included, must not have changed.
    func testResultsEqualTheOldImplementationOnRandomAndDiagonalSets() {
        var rng = SystemRandomNumberGenerator()
        var cases: [[(Int, Int)]] = []

        for _ in 0..<200 {
            let width = Int.random(in: 1...60, using: &rng)
            let height = Int.random(in: 1...60, using: &rng)
            let offsetX = Int.random(in: 0...500, using: &rng)
            let offsetY = Int.random(in: 0...500, using: &rng)
            let count = Int.random(in: 1...(width * height / 2 + 1), using: &rng)
            cases.append((0..<count).map { _ in
                (offsetX + Int.random(in: 0..<width, using: &rng),
                 offsetY + Int.random(in: 0..<height, using: &rng))
            })
        }
        // diagonals both ways, at several slopes, solid and broken
        for step in 1...6 {
            for slope in [1, 2, 3] {
                let down = (0..<80).map { (100 + $0 * step, 50 + $0 * step / slope) }
                cases.append(down)
                cases.append(down.map { (1000 - $0.0, $0.1) })
                cases.append(down.enumerated().filter { $0.offset % 7 > 1 }.map(\.element))
            }
        }

        for (number, coords) in cases.enumerated() {
            var set: Set<SortablePixel> = []
            for c in coords {
                set.insert(SortablePixel(x: c.0, y: c.1,
                                         value: .sixteenBit(UInt16((c.0 * 31 + c.1) % 65536))))
            }
            for distance in 0...3 {
                let actual = BunchCalculator(from: set, with: bounds(coords),
                                             maxPixelDistance: distance).calculateBunches()
                let expected = OldBunchCalculator(from: set, with: bounds(coords),
                                                  maxPixelDistance: distance).calculateBunches()
                // `==` on a pixel looks only at its position, so compare the values too
                let fingerprint = { (result: [Set<SortablePixel>]) -> [[String]] in
                    result.map { $0.map { "\($0.description)=\($0.uInt16Value)" }.sorted() }
                }
                XCTAssertEqual(fingerprint(actual), fingerprint(expected),
                               "case \(number), distance \(distance)")
            }
        }
    }

    // MARK: - allocation

#if canImport(Darwin)
    /// A thin diagonal across a 6000x4000 box: the box costs one byte a pixel (24MB), where
    /// it used to cost 24 (576MB).
    func testALongDiagonalAllocatesAboutOneBytePerBoxPixel() {
        let coords = (0..<6000).map { ($0, $0 * 3999 / 5999) }
        let set = pixels(coords)
        let box = bounds(coords)
        XCTAssertEqual(box.size, 6000 * 4000)

        var bunchCount = 0
        let allocated = bytesAllocatedOnThisThread {
            bunchCount = BunchCalculator(from: set, with: box,
                                         maxPixelDistance: maxBunchDistance)
              .calculateBunches().count
        }

        XCTAssertEqual(bunchCount, 1)
        XCTAssertGreaterThanOrEqual(allocated, box.size, "the hook saw nothing")
        // the slack is for the sorted seeds, the bunch and the frontier, which grow with
        // the number of pixels rather than the box
        XCTAssertLessThan(allocated, box.size + 4_000_000)
    }
#endif
}

#if canImport(Darwin)
private typealias MallocLogger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void

nonisolated(unsafe) private var countedThread: pthread_t? = nil
nonisolated(unsafe) private var countedBytes = 0

/// Sums the sizes of the large (64KB and up) allocations `work` makes on the calling thread,
/// freed or not, through the allocator's `malloc_logger` hook.  Small ones are left out: a
/// debug build makes many transient ones that say nothing about the size of the box.
private func bytesAllocatedOnThisThread(_ work: () -> Void) -> Int {
    let handle = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
    guard let symbol = dlsym(handle, "malloc_logger") else { return -1 }
    let hook = symbol.assumingMemoryBound(to: MallocLogger?.self)

    // globals are initialised lazily, which must not happen inside the hook
    countedThread = pthread_self()
    countedBytes = 0

    let previous = hook.pointee
    hook.pointee = { type, _, second, third, _, _ in
        let allocate: UInt32 = 2, deallocate: UInt32 = 4
        guard type & allocate != 0, let countedThread,
              pthread_equal(pthread_self(), countedThread) != 0 else { return }
        // realloc is (zone, old pointer, size), the others are (zone, size)
        let size = Int(bitPattern: type & deallocate != 0 ? third : second)
        if size >= 65_536 { countedBytes += size }
    }
    work()
    hook.pointee = previous
    countedThread = nil
    return countedBytes
}
#endif

/// `BunchCalculator` as it was before the occupancy map, kept as the reference.
private struct OldBunchCalculator {
    let pixelSet: Set<SortablePixel>
    let bounds: BoundingBox
    let maxPixelDistance: Int

    init(from pixelSet: Set<SortablePixel>, with bounds: BoundingBox, maxPixelDistance: Int) {
        self.pixelSet = pixelSet
        self.bounds = bounds
        self.maxPixelDistance = maxPixelDistance
    }

    func calculateBunches() -> [Set<SortablePixel>] {
        var pixels = [SortablePixel?](repeating: nil, count: bounds.width*bounds.height)
        for pixel in pixelSet {
            pixels[(pixel.y-bounds.min.y)*bounds.width+(pixel.x-bounds.min.x)] = pixel
        }
        var handledPixels: Set<SortablePixel> = []
        var ret: [Set<SortablePixel>] = []
        let seeds = pixelSet.sorted { $0.y == $1.y ? $0.x < $1.x : $0.y < $1.y }

        for pixel in seeds where !handledPixels.contains(pixel) {
            handledPixels.update(with: pixel)
            var newBunch: Set<SortablePixel> = []
            var nearbyPixels: [SortablePixel] = [pixel]

            while nearbyPixels.count > 0 {
                let nextPixel = nearbyPixels.removeLast()
                newBunch.update(with: nextPixel)

                let minX = max(0, nextPixel.x - bounds.min.x - maxPixelDistance - 1)
                let maxX = min(bounds.width, nextPixel.x - bounds.min.x + maxPixelDistance + 2)
                let minY = max(0, nextPixel.y - bounds.min.y - maxPixelDistance - 1)
                let maxY = min(bounds.height, nextPixel.y - bounds.min.y + maxPixelDistance + 2)

                for x in minX..<maxX {
                    for y in minY..<maxY {
                        if let newPixel = pixels[y*bounds.width+x],
                           !handledPixels.contains(newPixel)
                        {
                            nearbyPixels.append(newPixel)
                            handledPixels.update(with: newPixel)
                        }
                    }
                }
            }
            ret.append(newBunch)
        }
        return ret
    }
}
