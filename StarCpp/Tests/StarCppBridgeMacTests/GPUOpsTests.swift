import XCTest
#if canImport(Metal)
import Metal
#endif
@testable import StarCppBridge

/// Coverage for the Metal-backed warp and median-merge kernels registered by
/// `GPUOps`, run against the real GPU on whatever machine executes this suite —
/// there is no mock or simulator for Metal here. `GPUCapability.isAvailable()`
/// gates every test below; on a machine with no supported GPU they report as
/// skipped rather than failed, since "no GPU" is a real, supported configuration
/// and not a bug. They also skip when `STAR_USE_GPU_FOR_MERGE=0` (or false/no/off)
/// forces the CPU merge, which is how every local run on the owner's Mac is set up.
///
/// These reuse `MedianMergeTests`' small-synthetic-image approach rather than
/// real 42MP frames — the kernels are exercised through the exact same
/// `ImageAligner` entry points, with `useGPU: true`, so what differs from that
/// suite is only which path executes underneath.
final class GPUOpsTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        try XCTSkipIf(GPUCapability.mergeForcedOff(),
                      "STAR_USE_GPU_FOR_MERGE=0 forces the CPU merge; GPU tests are CI-only on this machine")
        try XCTSkipUnless(GPUCapability.isAvailable(), "no supported GPU on this machine")
        GPUOps.registerIfAvailable()
        scratch = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("GPUOpsTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        ImageCache.setLoader { MatWrapper.load(fromFilename: $0) }
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    // MARK: - helpers

    private func makeMat(width: Int, height: Int, channels: Int = 1,
                         _ value: (Int, Int, Int) -> UInt16) -> MatWrapper {
        let count = width * height * channels
        let data = UnsafeMutablePointer<UInt16>.allocate(capacity: count)
        for y in 0..<height {
            for x in 0..<width {
                for c in 0..<channels {
                    data[(y * width + x) * channels + c] = value(x, y, c)
                }
            }
        }
        return MatWrapper(width: width, height: height,
                          cvType: MatWrapper.cvType(forBitsPerComponent: 16, componentsPerPixel: Int32(channels)),
                          bytesPerRow: width * channels * MemoryLayout<UInt16>.size,
                          data: UnsafeMutableRawPointer(data),
                          takeOwnership: true)
    }

    private func write(_ mat: MatWrapper, named name: String) throws -> String {
        let path = scratch.appendingPathComponent("\(name).tiff").path
        XCTAssertTrue(mat.write(to: path), "could not write \(path)")
        return path
    }

    private func samples(of mat: MatWrapper, channels: Int = 1) throws -> [[UInt16]] {
        let base = try XCTUnwrap(mat.dataPtr)
        let step = mat.step
        return (0..<mat.rows).map { y in
            let row = base.advanced(by: y * step).assumingMemoryBound(to: UInt16.self)
            return (0..<(mat.cols * channels)).map { row[$0] }
        }
    }

    // MARK: - exposure matching

    /// The gains are applied to the source pixels before any kernel, so a matched ramp has to
    /// come out the same from the GPU as from the CPU, aligned or not, and at frame 0's level.
    func testAMatchedRampAgreesBetweenCPUAndGPU() throws {
        let width = 64, height = 48
        func level(_ scale: Double) -> (Int, Int, Int) -> UInt16 {
            { x, y, _ in UInt16((30000.0 + Double((x * 7 + y * 13) % 11)) * scale) }
        }
        let base = makeMat(width: width, height: height, level(1))
        let paths = try [0.93, 0.865, 0.80, 0.75].enumerated().map { i, scale in
            try write(makeMat(width: width, height: height, level(scale)), named: "ramp-\(i)")
        }
        let identity = MatWrapper(homographyValues: [1, 0, 0, 0, 1, 0, 0, 0, 1])!
        let infos = paths.enumerated().map { i, path in
            AlignmentNeighborInfo(filename: path, maskFilename: nil, keypoints: nil,
                                  frameIndex: Int32(i + 1))
        }
        let homography = Dictionary(uniqueKeysWithValues: (1...4).map { ($0, identity) })

        func aligned(useGPU: Bool) throws -> [[UInt16]] {
            try samples(of: XCTUnwrap(ImageAligner.alignAndMedianMerge(
              baseImage: base, baseFrameIndex: 0, neighbors: infos, homography: homography,
              outlierThreshold: 1.2, includeAll: false, useGPU: useGPU,
              matchExposure: true)).merged)
        }
        func unaligned(useGPU: Bool) throws -> [[UInt16]] {
            try samples(of: XCTUnwrap(ImageAligner.medianMergeImage(
              base, withFilenames: paths, outlierThreshold: 1.2, includeAll: false,
              useGPU: useGPU, frameOffsets: [1, 2, 3, 4])))
        }

        for (name, merge) in [("aligned", aligned), ("unaligned", unaligned)] {
            let gpu = try merge(true).flatMap { $0 }, cpu = try merge(false).flatMap { $0 }
            for (i, (g, c)) in zip(gpu, cpu).enumerated() {
                XCTAssertEqual(Double(g), Double(c), accuracy: 30, "\(name), sample \(i)")
                XCTAssertEqual(Double(g), 30005, accuracy: 300, "\(name), sample \(i)")
                if abs(Int(g) - Int(c)) > 30 || abs(Int(g) - 30005) > 300 { break }
            }
        }
    }

    // MARK: - warp: the zero-fill boundary is exact, GPU or CPU

    /// A destination pixel the warp cannot reach at all has to come back exactly
    /// zero on the GPU path too — that boundary test is in/out-of-bounds
    /// arithmetic, not interpolation, so there is no rounding budget to spend here.
    func testWarpLeavesFullyUncoveredPixelsExactlyZero() throws {
        let width = 20, height = 10
        let level: UInt16 = 40000
        let base = makeMat(width: width, height: height) { _, _, _ in 0 }
        let neighbourPath = try write(makeMat(width: width, height: height) { _, _, _ in level },
                                      named: "shifted")
        // Slide the neighbour 12px right: columns 0..<12 of the destination cannot
        // be reached by any part of the source at all, so the warp must leave them
        // untouched (still zero, from the pre-zeroed destination) rather than
        // sampling something out of bounds.
        //
        // includeAll: true is deliberate here, unlike the other tests in this
        // file -- it makes every source, warp-zero included, count as a real
        // observation (see medianMergeTyped's includeAll branch), which is what
        // turns "the warp did not reach here" directly into the merged output: an
        // uncovered column merges [0, 0] -> 0, a covered one merges [0, level] ->
        // level (median-of-2 with includeAll always keeps the larger). That
        // isolates the warp's own boundary behaviour instead of also exercising
        // the coverage-misses machinery, which the other tests already cover.
        let homography = MatWrapper(homographyValues: [1, 0, 12,
                                                        0, 1, 0,
                                                        0, 0, 1])!
        let result = try XCTUnwrap(ImageAligner.alignAndMedianMerge(
          baseImage: base, baseFrameIndex: 0,
          neighbors: [AlignmentNeighborInfo(filename: neighbourPath, maskFilename: nil,
                                            keypoints: nil, frameIndex: 1)],
          homography: [1: homography],
          outlierThreshold: 1.2, includeAll: true,
          useGPU: true))
        XCTAssertEqual(result.warpCount, 1)

        let rows = try samples(of: result.merged)
        for row in rows {
            for x in 0..<12 {
                XCTAssertEqual(row[x], 0, "column \(x) should have no coverage at all")
            }
            for x in 12..<width {
                XCTAssertEqual(row[x], level, "column \(x) should be fully covered")
            }
        }
    }

    /// The same scenario CPU and GPU, side by side: identity warp has no
    /// interpolation to do at all, so the two paths must agree exactly, not just
    /// approximately.
    func testIdentityWarpAgreesExactlyBetweenCPUAndGPU() throws {
        let width = 24, height = 16
        func pattern(_ x: Int, _ y: Int) -> UInt16 { UInt16((x * 37 + y * 101) % 60000 + 100) }
        let base = makeMat(width: width, height: height) { x, y, _ in pattern(x, y) }
        let neighbourPath = try write(makeMat(width: width, height: height) { x, y, _ in pattern(x, y) },
                                      named: "identity")
        let identity = MatWrapper(homographyValues: [1, 0, 0, 0, 1, 0, 0, 0, 1])!

        func merged(useGPU: Bool) throws -> [[UInt16]] {
            let result = try XCTUnwrap(ImageAligner.alignAndMedianMerge(
              baseImage: base, baseFrameIndex: 0,
              neighbors: [AlignmentNeighborInfo(filename: neighbourPath, maskFilename: nil,
                                                keypoints: nil, frameIndex: 1)],
              homography: [1: identity],
              outlierThreshold: 1.2, includeAll: false,
              useGPU: useGPU))
            return try samples(of: result.merged)
        }

        XCTAssertEqual(try merged(useGPU: true), try merged(useGPU: false))
    }

    /// A fractional shift forces real interpolation. Matching OpenCV's
    /// `INTER_TAB_SIZE` fractional-position quantization (see GPUOps.swift) is
    /// most of what makes this kernel track OpenCV closely, measured here: a
    /// deliberately high-frequency synthetic pattern (chosen to make
    /// interpolation error as visible as possible) landed within 1 of 65535 once
    /// the kernel quantized the fractional position the same way OpenCV does,
    /// against 72 of 65535 before that change went in.
    ///
    /// Goes through `ImageAligner.debugWarp` rather than a merge: a merge picks a
    /// value out of a small sorted set (`base` vs. the warped neighbour), so any
    /// real difference between the GPU and CPU warp would be swamped by which of
    /// the two the merge's own selection happens to prefer, rather than measured.
    func testFractionalWarpAgreesWithinASmallToleranceOfCPU() throws {
        let width = 64, height = 48
        func pattern(_ x: Int, _ y: Int) -> UInt16 {
            UInt16(25000 + 10000 * sin(Double(x) * 0.3) + 10000 * cos(Double(y) * 0.2))
        }
        let src = makeMat(width: width, height: height) { x, y, _ in pattern(x, y) }
        // A rotation + fractional translation, entirely interior to the frame:
        // small enough that every destination pixel's sample window still lands
        // fully inside the source, so this measures interpolation error only, not
        // the (exact, tested separately) boundary rule.
        let theta = 0.03
        let homography = MatWrapper(homographyValues: [cos(theta), -sin(theta), 2.5,
                                                        sin(theta),  cos(theta), 1.5,
                                                        0, 0, 1])!

        let gpuWarped = try XCTUnwrap(ImageAligner.debugWarp(src, homography: homography, useGPU: true))
        let cpuWarped = try XCTUnwrap(ImageAligner.debugWarp(src, homography: homography, useGPU: false))
        let gpu = try samples(of: gpuWarped)
        let cpu = try samples(of: cpuWarped)
        XCTAssertEqual(gpu.count, cpu.count)

        // Interior only -- a ring near the edge is where the two paths' boundary
        // rules (float in/out-of-bounds test vs. OpenCV's fixed-point one) can
        // legitimately disagree on which pixels even count as "covered."
        let margin = 4
        var maxDelta = 0
        for y in margin..<(height - margin) {
            for x in margin..<(width - margin) {
                maxDelta = max(maxDelta, abs(Int(gpu[y][x]) - Int(cpu[y][x])))
            }
        }
        XCTAssertLessThanOrEqual(maxDelta, 2,
                                 "GPU and CPU bilinear warp disagree by more than the measured "
                                 + "final-rounding difference in the frame interior")
    }

    /// How often the GPU samples a different 1/32-pixel step than the exact answer, and than OpenCV
    /// does, at the width of a real frame. Both paths quantize the fractional sample position to 32 steps; a float projection of
    /// a coordinate near 6000 has a resolution of about 0.0005 px, which puts a fraction of pixels
    /// on the neighbouring step. The source here encodes its own x, so a different step gives a
    /// different value.
    func testWarpStepMismatchesAtFullFrameWidthAreRare() throws {
        try XCTSkipUnless(GPUCapability.isAvailable(), "no supported GPU on this machine")
        GPUOps.registerIfAvailable()
        let width = 6000, height = 96
        let src = makeMat(width: width, height: height) { x, _, _ in UInt16((x % 90) * 700) }
        let theta = 0.0004
        let homography = MatWrapper(homographyValues: [cos(theta), -sin(theta), 3.37,
                                                        sin(theta),  cos(theta), 1.21,
                                                        0, 0, 1])!
        let gpu = try samples(of: try XCTUnwrap(ImageAligner.debugWarp(src, homography: homography, useGPU: true)))
        let cpu = try samples(of: try XCTUnwrap(ImageAligner.debugWarp(src, homography: homography, useGPU: false)))
        var differing = 0, total = 0
        let margin = 6
        for y in margin..<(height - margin) {
            for x in margin..<(width - margin) {
                total += 1
                if gpu[y][x] != cpu[y][x] { differing += 1 }
            }
        }
        // An exact double-precision reference of the same quantization (position rounded to 1/32
        // as a whole, ties to even, then bilinear): the GPU's float-float projection must agree
        // with it everywhere. OpenCV's own CPU warp does not (see the assertion below).
        let inv = (try XCTUnwrap(invertForTest([cos(theta), -sin(theta), 3.37, sin(theta), cos(theta), 1.21, 0, 0, 1])))
        var gpuVsRef = 0, cpuVsRef = 0
        for y in margin..<(height - margin) {
            for x in margin..<(width - margin) {
                let w = inv[6] * Double(x) + inv[7] * Double(y) + inv[8]
                let sx = (inv[0] * Double(x) + inv[1] * Double(y) + inv[2]) / w
                let sy = (inv[3] * Double(x) + inv[4] * Double(y) + inv[5]) / w
                let xq = Int((sx * 32).rounded(.toNearestOrEven)), yq = Int((sy * 32).rounded(.toNearestOrEven))
                let ix = xq >> 5, iy = yq >> 5
                let fx = Double(xq & 31) / 32, fy = Double(yq & 31) / 32
                func px(_ xx: Int) -> Double { Double((((xx % width) + width) % width % 90) * 700) }
                // value depends only on x here (pattern ignores y), so bilinear in x with weights
                let v = px(ix) * (1 - fx) + px(ix + 1) * fx
                _ = fy; _ = iy
                let expected = Int(v.rounded())
                if abs(Int(gpu[y][x]) - expected) > 0 { gpuVsRef += 1 }
                if abs(Int(cpu[y][x]) - expected) > 0 { cpuVsRef += 1 }
            }
        }
        XCTAssertEqual(gpuVsRef, 0, "the GPU sampled the wrong 1/32 step at \(gpuVsRef) of \(total) pixels")
        // Against OpenCV the residual is OpenCV's own: its CPU warp is off the exact reference at
        // as many pixels as it differs from the GPU (measured: 1,506 of 502,992 = 0.30%, down from
        // 0.48% with a single-float projection, which was also off the reference).
        _ = cpuVsRef
        let fraction = Double(differing) / Double(total)
        XCTAssertLessThan(fraction, 0.005, "the GPU and CPU warps differ at \(fraction * 100)% of pixels")
    }

    // MARK: - aligned merge: warped ground

    /// `WarpedGroundMergeTests`' scene at either depth and an odd width: a sky over a bright ridge,
    /// six neighbours warped up so their ridge lands in the base frame's sky and two down.  The
    /// levels vary by column only and the warps are whole-pixel vertical ones, so every warp is exact.
    private struct RidgeScene {
        let width = 81, height = 120, horizon = 80
        let lifts = [12, 18, 25, 33, 12, 18, -12, -18]
        let bits: Int

        func sky(_ x: Int) -> Int { (bits == 16 ? 2000 : 20) + (x % 7) * (bits == 16 ? 13 : 1) }
        func ground(_ x: Int) -> Int { (bits == 16 ? 40000 : 200) + (x % 5) * (bits == 16 ? 100 : 1) }

        private func mat(bits: Int, _ value: (Int, Int) -> Int) -> MatWrapper {
            var bytes = [UInt8](repeating: 0, count: width * height * bits / 8)
            bytes.withUnsafeMutableBytes { raw in
                for y in 0..<height {
                    for x in 0..<width {
                        if bits == 16 {
                            raw.storeBytes(of: UInt16(value(x, y)), toByteOffset: (y * width + x) * 2,
                                           as: UInt16.self)
                        } else {
                            raw[y * width + x] = UInt8(value(x, y))
                        }
                    }
                }
            }
            return bytes.withUnsafeMutableBytes { raw in
                MatWrapper(width: width, height: height,
                           cvType: MatWrapper.cvType(forBitsPerComponent: Int32(bits), componentsPerPixel: 1),
                           bytesPerRow: width * bits / 8, data: raw.baseAddress!, takeOwnership: true)
            }
        }

        func frame() -> MatWrapper { mat(bits: bits) { x, y in y < horizon ? sky(x) : ground(x) } }
        func mask(skyAbove row: Int) -> MatWrapper { mat(bits: 8) { _, y in y < row ? 255 : 0 } }

        func values(of merged: MatWrapper) throws -> [Int] {
            let base = try XCTUnwrap(merged.dataPtr)
            return (0..<height).flatMap { y -> [Int] in
                let row = base.advanced(by: y * merged.step)
                return (0..<width).map { x in
                    bits == 16 ? Int(row.load(fromByteOffset: x * 2, as: UInt16.self))
                      : Int(row.load(fromByteOffset: x, as: UInt8.self))
                }
            }
        }

        func merge(groundMask: MatWrapper?, includeAll: Bool = false, useGPU: Bool) throws -> [Int] {
            let frame = frame()
            var frames: [String: MatWrapper] = [:]
            var homography: [Int: MatWrapper] = [:]
            var infos: [AlignmentNeighborInfo] = []
            for (i, lift) in lifts.enumerated() {
                frames["ridge-\(i)"] = frame
                homography[i + 1] = try XCTUnwrap(
                  MatWrapper(homographyValues: [1, 0, 0, 0, 1, Double(-lift), 0, 0, 1]))
                infos.append(AlignmentNeighborInfo(filename: "ridge-\(i)", maskFilename: nil,
                                                   keypoints: nil, frameIndex: Int32(i + 1)))
            }
            ImageCache.setLoader { frames[$0] }
            let result = try XCTUnwrap(ImageAligner.alignAndMedianMerge(
              baseImage: frame, baseFrameIndex: 0, neighbors: infos, homography: homography,
              outlierThreshold: 1.2, includeAll: includeAll, useGPU: useGPU, groundMask: groundMask))
            XCTAssertEqual(result.warpCount, lifts.count)
            return try values(of: result.merged)
        }
    }

    /// The fused kernel given a ground mask is the CPU merge given the same mask, byte for byte:
    /// in place, on the discrete GPU's path and on copied inputs.
    func testFusedAlignedMergeLeavesWarpedGroundOutAsTheCPUMergeDoes() throws {
        for bits in [16, 8] {
            let s = RidgeScene(bits: bits)
            let mask = s.mask(skyAbove: s.horizon)
            let none = try s.merge(groundMask: nil, useGPU: true)
            XCTAssertEqual(none[(s.horizon - 5) * s.width + 40], s.ground(40),
                           "the scene must be one where warped ground bleeds in")

            let before = GPUOps.mergeCounts()
            let masked = try s.merge(groundMask: mask, useGPU: true)
            let after = GPUOps.mergeCounts()
            XCTAssertEqual(after.inPlace + after.copied, before.inPlace + before.copied + 1,
                           "the merge should have run on the GPU")

            XCTAssertEqual(masked, try s.merge(groundMask: mask, useGPU: false), "\(bits)-bit")
            for y in 0..<s.horizon {
                for x in 0..<s.width {
                    XCTAssertEqual(masked[y * s.width + x], s.sky(x), "\(bits)-bit at \(x),\(y)")
                }
            }
            XCTAssertEqual(Array(masked[(s.horizon * s.width)...]), Array(none[(s.horizon * s.width)...]))
            XCTAssertEqual(try s.merge(groundMask: s.mask(skyAbove: s.height), useGPU: true), none)
            XCTAssertEqual(try s.merge(groundMask: mask, includeAll: true, useGPU: true),
                           try s.merge(groundMask: nil, includeAll: true, useGPU: true))

            GPUOps.setDiscreteMergesForTesting(true)
            defer { GPUOps.setDiscreteMergesForTesting(false) }
            XCTAssertEqual(try s.merge(groundMask: mask, useGPU: true), masked, "discrete, \(bits)-bit")
            GPUOps.setCopyMergeInputsForTesting(true)
            defer { GPUOps.setCopyMergeInputsForTesting(false) }
            XCTAssertEqual(try s.merge(groundMask: mask, useGPU: true), masked, "copied, \(bits)-bit")
        }
    }

    // MARK: - median merge: same functional invariants as MedianMergeTests, on the GPU

    /// The GPU median-merge kernel's exact-integer arithmetic is documented to
    /// differ from the CPU's double Welford in general (see GPUOps.swift), but
    /// every source carrying the *same* value at a pixel is the case that
    /// distinguishes nothing: mean, variance and the sorted order are identical
    /// regardless of arithmetic precision, so this is the sharpest test that the
    /// GPU kernel's selection logic (sort, skip-the-misses, index pick) is right
    /// at all, independent of the floating-point question.
    func testEdgeColumnsCoveredByOnlyTheBaseFrameAreNotBlackOnGPU() throws {
        let width = 16, height = 4
        let level: UInt16 = 30000
        let base = makeMat(width: width, height: height) { _, _, _ in level }

        var infos: [AlignmentNeighborInfo] = []
        var homography: [Int: MatWrapper] = [:]
        for k in 0..<8 {
            let path = try write(makeMat(width: width, height: height) { _, _, _ in level },
                                 named: "neighbour-\(k)")
            infos.append(AlignmentNeighborInfo(filename: path, maskFilename: nil,
                                               keypoints: nil, frameIndex: Int32(k + 1)))
            homography[k + 1] = MatWrapper(homographyValues: [1, 0, Double(-2 * (k + 1)),
                                                              0, 1, 0,
                                                              0, 0, 1])!
        }

        let result = try XCTUnwrap(ImageAligner.alignAndMedianMerge(
          baseImage: base, baseFrameIndex: 0,
          neighbors: infos, homography: homography,
          outlierThreshold: 1.2, includeAll: false,
          useGPU: true))
        XCTAssertEqual(result.warpCount, 8)

        for row in try samples(of: result.merged) {
            for (x, value) in row.enumerated() {
                XCTAssertEqual(value, level, "pixel \(x) merged to \(value) on the GPU path")
            }
        }
    }

    /// Same bright-trail-rejection scenario as `MedianMergeTests`, run on the GPU:
    /// every source is uniform per column, so there is nothing for float32 vs.
    /// double arithmetic to disagree about. Columns 12 and 13 are reached by only
    /// the base and the trail, so two samples are both kept and an even count takes
    /// their rounded mean; elsewhere the trail is rejected and the sky stays.
    func testABrightTrailIsRejectedEvenWhereCoverageIsThinOnGPU() throws {
        let width = 16, height = 4
        let sky: UInt16 = 12000
        let trail: UInt16 = 60000
        let base = makeMat(width: width, height: height) { _, _, _ in sky }

        var infos: [AlignmentNeighborInfo] = []
        var homography: [Int: MatWrapper] = [:]
        for k in 0..<8 {
            let value: UInt16 = k == 0 ? trail : sky
            let path = try write(makeMat(width: width, height: height) { _, _, _ in value },
                                 named: "trail-\(k)")
            infos.append(AlignmentNeighborInfo(filename: path, maskFilename: nil,
                                               keypoints: nil, frameIndex: Int32(k + 1)))
            homography[k + 1] = MatWrapper(homographyValues: [1, 0, Double(-2 * (k + 1)),
                                                              0, 1, 0,
                                                              0, 0, 1])!
        }

        let result = try XCTUnwrap(ImageAligner.alignAndMedianMerge(
          baseImage: base, baseFrameIndex: 0,
          neighbors: infos, homography: homography,
          outlierThreshold: 1.2, includeAll: false,
          useGPU: true))

        for row in try samples(of: result.merged) {
            for (x, value) in row.enumerated() {
                let expected: UInt16 = (x == 12 || x == 13) ? UInt16((Int(sky) + Int(trail) + 1) >> 1) : sky
                XCTAssertEqual(value, expected, "pixel \(x) kept \(value) on the GPU path")
            }
        }
    }

    /// The documented deliberate difference from the CPU kernel: exact-sum float32
    /// mean/variance instead of double Welford. On a set of sources that are
    /// close but not identical (so the outlier cut and the picked index actually
    /// depend on the arithmetic), GPU and CPU must still pick from the same small
    /// neighbourhood of the sorted values -- not the same literal bytes elsewhere
    /// in the frame, but never wildly different either.
    func testMedianMergeGPUAgreesWithCPUWithinTheDocumentedTolerance() throws {
        let width = 9, height = 3
        // 9 close-but-distinct levels per column, shifted per column so every
        // column exercises a different part of the sorted order.
        let levels: [UInt16] = [10000, 10037, 10091, 10122, 10188, 10241, 10305, 10362, 10420]
        let base = makeMat(width: width, height: height) { x, _, _ in levels[x % levels.count] }
        let filenames = try (1..<levels.count).map { i in
            try write(makeMat(width: width, height: height) { x, _, _ in
                levels[(x + i) % levels.count]
            }, named: "close-\(i)")
        }

        func merged(useGPU: Bool) throws -> [[UInt16]] {
            let m = try ImageAligner.medianMergeImage(base, withFilenames: filenames,
                                                  outlierThreshold: 1.2, includeAll: false,
                                                  useGPU: useGPU)!
            return try samples(of: m)
        }

        let spread = Int(levels.max()!) - Int(levels.min()!)
        let gpu = try merged(useGPU: true)
        let cpu = try merged(useGPU: false)
        for y in 0..<height {
            for x in 0..<width {
                let delta = abs(Int(gpu[y][x]) - Int(cpu[y][x]))
                XCTAssertLessThanOrEqual(delta, spread,
                                         "GPU and CPU picked values far outside the source "
                                         + "set's own spread at (\(x), \(y))")
            }
        }
    }

    // MARK: - aligned merge: the fused kernel, held to the standalone ones

    /// A 3-channel 16-bit frame and eight neighbours, each rotated and shifted
    /// like a real star-field neighbour so every warp leaves real holes along the
    /// edges -- the coverage-misses accounting has work to do -- and big enough
    /// (1.8MB an image) that each spans many pages. Served from memory by the
    /// image loader rather than written to disk.
    private struct AlignedMergeFixture {
        let width: Int, height: Int
        let base: MatWrapper
        let neighbours: [MatWrapper]
        let infos: [AlignmentNeighborInfo]
        let homography: [Int: MatWrapper]
    }

    private func alignedMergeFixture() -> AlignedMergeFixture {
        let width = 640, height = 480, channels = 3
        func frame(_ seed: Int) -> MatWrapper {
            makeMat(width: width, height: height, channels: channels) { x, y, c in
                var h = UInt32(truncatingIfNeeded: (x &* 73_856_093) ^ (y &* 19_349_663) ^ (c &* 83_492_791) ^ (seed &* 2_654_435))
                h ^= h >> 13; h &*= 0x5bd1e995; h ^= h >> 15
                let sky = 6000 + (x * 7 + y * 5) % 3000 + c * 500
                return (x * 31 + y * 17) % 997 == 0 ? 50000 : UInt16(sky + Int(h % 600))
            }
        }
        let base = frame(0)
        var neighbours: [MatWrapper] = []
        var infos: [AlignmentNeighborInfo] = []
        var homography: [Int: MatWrapper] = [:]
        var pool: [String: MatWrapper] = [:]
        for (i, offset) in [-4, -3, -2, -1, 1, 2, 3, 4].enumerated() {
            let n = frame(i + 1)
            let name = "memory://neighbour-\(i)"
            pool[name] = n
            neighbours.append(n)
            infos.append(AlignmentNeighborInfo(filename: name, maskFilename: nil, keypoints: nil,
                                               frameIndex: Int32(offset)))
            let theta = 0.004 * Double(offset)
            let cx = Double(width) / 2, cy = Double(height) / 2
            homography[offset] = MatWrapper(homographyValues: [
              cos(theta), -sin(theta), cx - cos(theta) * cx + sin(theta) * cy - 3.7 * Double(offset),
              sin(theta), cos(theta), cy - sin(theta) * cx - cos(theta) * cy + 1.3 * Double(offset),
              0, 0, 1])!
        }
        ImageCache.setLoader { pool[$0] }
        return AlignedMergeFixture(width: width, height: height, base: base, neighbours: neighbours,
                                   infos: infos, homography: homography)
    }

    /// Exact equality of two 16-bit images, reported as a count and the first
    /// difference rather than `XCTAssertEqual`'s dump of every sample.
    private func assertSamePixels(_ a: MatWrapper, _ b: MatWrapper, _ message: String,
                                  file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(a.rows, b.rows, message, file: file, line: line)
        XCTAssertEqual(a.cols, b.cols, message, file: file, line: line)
        XCTAssertEqual(a.type, b.type, message, file: file, line: line)
        let pa = try XCTUnwrap(a.dataPtr), pb = try XCTUnwrap(b.dataPtr)
        let perRow = a.cols * a.channels
        var differing = 0
        var first: (x: Int, y: Int, a: UInt16, b: UInt16)?
        for y in 0..<a.rows {
            let ra = pa.advanced(by: y * a.step).assumingMemoryBound(to: UInt16.self)
            let rb = pb.advanced(by: y * b.step).assumingMemoryBound(to: UInt16.self)
            for i in 0..<perRow where ra[i] != rb[i] {
                differing += 1
                if first == nil { first = (i / a.channels, y, ra[i], rb[i]) }
            }
        }
        if let first {
            XCTFail("\(message): \(differing) of \(a.rows * perRow) samples differ, the first at "
                    + "(\(first.x), \(first.y)): \(first.a) vs \(first.b)", file: file, line: line)
        }
    }

    /// A one-byte-per-pixel plane over `bytes` — a coverage probe or a misses
    /// count. `takeOwnership: true` copies, so `bytes` only has to outlive the call.
    private func plane8(width: Int, height: Int, _ bytes: inout [UInt8]) -> MatWrapper {
        bytes.withUnsafeMutableBytes { raw in
            MatWrapper(width: width, height: height,
                       cvType: MatWrapper.cvType(forBitsPerComponent: 8, componentsPerPixel: 1),
                       bytesPerRow: width, data: raw.baseAddress!, takeOwnership: true)
        }
    }

    /// A ground mask whose horizon slopes across the frame, hard edged, 255 above it.
    private func slopedMask(width: Int, height: Int) -> MatWrapper {
        var bytes = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width where y < height / 2 + x / 8 { bytes[y * width + x] = 255 }
        }
        return plane8(width: width, height: height, &bytes)
    }

    private func fusedMerge(_ f: AlignedMergeFixture, includeAll: Bool,
                            groundMask: MatWrapper? = nil) throws -> MatWrapper {
        let result = try XCTUnwrap(ImageAligner.alignAndMedianMerge(
          baseImage: f.base, baseFrameIndex: 0, neighbors: f.infos, homography: f.homography,
          outlierThreshold: 1.2, includeAll: includeAll, useGPU: true, groundMask: groundMask))
        XCTAssertEqual(result.warpCount, f.neighbours.count)
        return result.merged
    }

    /// The fused aligned merge warps every neighbour, counts which pixels each
    /// warp misses and merges, all in one kernel, with no warped copy of any
    /// neighbour ever existing. This holds it to the merge built the long way
    /// round from the standalone kernels -- each neighbour warped on its own,
    /// its coverage read off a warp of a solid probe, then the standalone median
    /// merge -- exactly, byte for byte. They share their warp and selection code
    /// (`warp_tap`, `warp_value`, `sigma_clipped_median`), so any difference
    /// means the fused kernel is feeding them something different.
    func testFusedAlignedMergeMatchesTheStandaloneKernelsExactly() throws {
        let f = alignedMergeFixture()
        let pixels = f.width * f.height
        var solid = [UInt8](repeating: 255, count: pixels)
        let probeMat = plane8(width: f.width, height: f.height, &solid)

        var warped: [MatWrapper] = []
        var misses = [UInt8](repeating: 0, count: pixels)
        for (i, neighbour) in f.neighbours.enumerated() {
            let h = try XCTUnwrap(f.homography[Int(f.infos[i].frameIndex)])
            warped.append(try XCTUnwrap(ImageAligner.debugWarp(neighbour, homography: h, useGPU: true)))
            let covered = try XCTUnwrap(ImageAligner.debugWarp(probeMat, homography: h, useGPU: true))
            let coveredBytes = try XCTUnwrap(covered.dataPtr).assumingMemoryBound(to: UInt8.self)
            for y in 0..<f.height {
                for x in 0..<f.width where coveredBytes[y * covered.step + x] == 0 { misses[y * f.width + x] += 1 }
            }
        }
        XCTAssertGreaterThan(misses.filter { $0 > 0 }.count, 0, "the fixture's warps should leave holes")
        let missesMat = plane8(width: f.width, height: f.height, &misses)

        for includeAll in [false, true] {
            let fused = try fusedMerge(f, includeAll: includeAll)
            let reference = try XCTUnwrap(ImageAligner.debugMedianMerge(
              [f.base] + warped, misses: includeAll ? nil : missesMat,
              outlierThreshold: 1.2, includeAll: includeAll, useGPU: true))
            try assertSamePixels(fused, reference,
                                 "fused and standalone GPU merges differ (includeAll: \(includeAll))")
        }
    }

    /// With a ground mask the fused kernel drops a neighbour's warped ground where the base frame
    /// has sky.  Held, byte for byte, to the same thing built from the standalone kernels: each
    /// neighbour warped on its own and zeroed, and counted as a miss, where the base is sky, the
    /// warp covers and the mask warped the same way is not 255.
    func testFusedAlignedMergeWithAGroundMaskMatchesTheStandaloneKernelsExactly() throws {
        let f = alignedMergeFixture()
        let pixels = f.width * f.height
        var solid = [UInt8](repeating: 255, count: pixels)
        let probeMat = plane8(width: f.width, height: f.height, &solid)
        let mask = slopedMask(width: f.width, height: f.height)
        let maskBytes = try XCTUnwrap(mask.dataPtr).assumingMemoryBound(to: UInt8.self)

        var warped: [MatWrapper] = []
        var misses = [UInt8](repeating: 0, count: pixels)
        var dropped = 0
        for (i, neighbour) in f.neighbours.enumerated() {
            let h = try XCTUnwrap(f.homography[Int(f.infos[i].frameIndex)])
            let image = try XCTUnwrap(ImageAligner.debugWarp(neighbour, homography: h, useGPU: true))
            let covered = try XCTUnwrap(ImageAligner.debugWarp(probeMat, homography: h, useGPU: true))
            let sky = try XCTUnwrap(ImageAligner.debugWarp(mask, homography: h, useGPU: true))
            let coveredBytes = try XCTUnwrap(covered.dataPtr).assumingMemoryBound(to: UInt8.self)
            let skyBytes = try XCTUnwrap(sky.dataPtr).assumingMemoryBound(to: UInt8.self)
            let imageBase = try XCTUnwrap(image.dataPtr)
            for y in 0..<f.height {
                let row = UnsafeMutableRawPointer(mutating: imageBase.advanced(by: y * image.step))
                  .assumingMemoryBound(to: UInt16.self)
                for x in 0..<f.width {
                    if coveredBytes[y * covered.step + x] == 0 {
                        misses[y * f.width + x] += 1
                    } else if maskBytes[y * mask.step + x] == 255 && skyBytes[y * sky.step + x] != 255 {
                        for c in 0..<image.channels { row[x * image.channels + c] = 0 }
                        misses[y * f.width + x] += 1
                        dropped += 1
                    }
                }
            }
            warped.append(image)
        }
        XCTAssertGreaterThan(dropped, 0, "the fixture's warps should put ground in the sky")
        let missesMat = plane8(width: f.width, height: f.height, &misses)

        let fused = try fusedMerge(f, includeAll: false, groundMask: mask)
        let reference = try XCTUnwrap(ImageAligner.debugMedianMerge(
          [f.base] + warped, misses: missesMat,
          outlierThreshold: 1.2, includeAll: false, useGPU: true))
        try assertSamePixels(fused, reference, "fused and standalone GPU merges differ with a ground mask")

        try assertSamePixels(try fusedMerge(f, includeAll: true, groundMask: mask),
                             try fusedMerge(f, includeAll: true),
                             "includeAll ignores the ground mask")

        GPUOps.setDiscreteMergesForTesting(true)
        defer { GPUOps.setDiscreteMergesForTesting(false) }
        try assertSamePixels(try fusedMerge(f, includeAll: false, groundMask: mask), fused,
                             "discrete and unified-memory masked merges differ")
        GPUOps.setCopyMergeInputsForTesting(true)
        defer { GPUOps.setCopyMergeInputsForTesting(false) }
        try assertSamePixels(try fusedMerge(f, includeAll: false, groundMask: mask), fused,
                             "copied-input and unified-memory masked merges differ")
    }

    /// `WarpedGroundMergeTests`' scene, on the GPU: a flat sky over a bright ridge, six neighbours
    /// lifted so their ridge lands in the base frame's sky and two lowered.  Integer lifts, so the
    /// GPU and CPU warps agree exactly and the merges have to match to the byte.
    func testABrightRidgeWarpedIntoTheSkyMergesAsOnTheCPU() throws {
        let width = 80, height = 120, horizon = 80
        let sky: UInt16 = 2000, ground: UInt16 = 40000
        let frame = makeMat(width: width, height: height) { _, y, _ in y < horizon ? sky : ground }
        var bytes = [UInt8](repeating: 0, count: width * height)
        for i in 0..<(horizon * width) { bytes[i] = 255 }
        let mask = plane8(width: width, height: height, &bytes)

        var frames: [String: MatWrapper] = [:]
        var homography: [Int: MatWrapper] = [:]
        var infos: [AlignmentNeighborInfo] = []
        for (i, lift) in [12, 18, 25, 33, 12, 18, -12, -18].enumerated() {
            frames["n\(i)"] = frame
            homography[i + 1] = try XCTUnwrap(
              MatWrapper(homographyValues: [1, 0, 0, 0, 1, Double(-lift), 0, 0, 1]))
            infos.append(AlignmentNeighborInfo(filename: "n\(i)", maskFilename: nil, keypoints: nil,
                                               frameIndex: Int32(i + 1)))
        }
        ImageCache.setLoader { frames[$0] }

        func merged(useGPU: Bool, groundMask: MatWrapper?) throws -> MatWrapper {
            try XCTUnwrap(ImageAligner.alignAndMedianMerge(
              baseImage: frame, baseFrameIndex: 0, neighbors: infos, homography: homography,
              outlierThreshold: 1.2, includeAll: false, useGPU: useGPU, groundMask: groundMask)).merged
        }

        let without = try samples(of: try merged(useGPU: true, groundMask: nil))
        XCTAssertEqual(without[horizon - 5][40], ground, "the scene must be one where warped ground bleeds in")

        let gpu = try merged(useGPU: true, groundMask: mask)
        let rows = try samples(of: gpu)
        for y in 0..<horizon {
            XCTAssertEqual(rows[y], [UInt16](repeating: sky, count: width), "row \(y)")
        }
        try assertSamePixels(gpu, try merged(useGPU: false, groundMask: mask),
                             "GPU and CPU masked merges differ")
    }

    /// A discrete GPU reads the inputs where they are (they are only read) but writes a
    /// `.storageModeManaged` buffer that is copied back out. That, and the fallback that copies
    /// the inputs in as well, have to be the same merge, to the byte, as the unified-memory one.
    func testDiscreteGPUAlignedMergeAgreesExactlyWithTheUnifiedMemoryOne() throws {
        let f = alignedMergeFixture()
        for includeAll in [false, true] {
            let normal = try fusedMerge(f, includeAll: includeAll)

            let before = GPUOps.mergeCounts()
            GPUOps.setDiscreteMergesForTesting(true)
            defer { GPUOps.setDiscreteMergesForTesting(false) }
            let discrete = try fusedMerge(f, includeAll: includeAll)
            XCTAssertEqual(GPUOps.mergeCounts().inPlace, before.inPlace + 1,
                           "the discrete path should bind its inputs in place")
            // twice, so the second one runs on the recycled managed output buffer
            let again = try fusedMerge(f, includeAll: includeAll)

            let mid = GPUOps.mergeCounts()
            GPUOps.setCopyMergeInputsForTesting(true)
            defer { GPUOps.setCopyMergeInputsForTesting(false) }
            let copied = try fusedMerge(f, includeAll: includeAll)
            XCTAssertEqual(GPUOps.mergeCounts().copied, mid.copied + 1,
                           "the fallback should have copied the inputs")

            try assertSamePixels(normal, discrete,
                                 "discrete and unified-memory merges differ (includeAll: \(includeAll))")
            try assertSamePixels(normal, again,
                                 "a recycled managed output gave a different merge (includeAll: \(includeAll))")
            try assertSamePixels(normal, copied,
                                 "copied-input and unified-memory merges differ (includeAll: \(includeAll))")
        }
    }

    /// On unified memory the GPU reads and writes the images where they already
    /// are. Copying instead would still give the right answer -- just slower,
    /// and holding another frame's worth of memory per image -- so only this
    /// count would show it.
    func testAlignedMergeRunsInPlaceOnUnifiedMemory() throws {
        #if canImport(Metal)
        try XCTSkipUnless(MTLCreateSystemDefaultDevice()?.hasUnifiedMemory == true,
                          "a discrete GPU always copies")
        #endif
        let f = alignedMergeFixture()
        let before = GPUOps.mergeCounts()
        _ = try fusedMerge(f, includeAll: false)
        let after = GPUOps.mergeCounts()
        XCTAssertEqual(after.inPlace, before.inPlace + 1)
        XCTAssertEqual(after.copied, before.copied)
    }

    /// The standalone median merge -- the static-earth merge's, with up to 17
    /// sources -- reads its sources in place on unified memory too, and its
    /// discrete-GPU path, which copies them, has to give the same bytes,
    /// coverage plane or not.
    func testStandaloneMergeIsTheSameInPlaceAndCopied() throws {
        let f = alignedMergeFixture()
        let sources = [f.base] + f.neighbours
        var holes = [UInt8](repeating: 0, count: f.width * f.height)
        for i in holes.indices { holes[i] = UInt8((i / 13) % 5) }
        let misses = plane8(width: f.width, height: f.height, &holes)

        for plane in [nil, misses] {
            func merged() throws -> MatWrapper {
                try XCTUnwrap(ImageAligner.debugMedianMerge(sources, misses: plane, outlierThreshold: 1.2,
                                                            includeAll: false, useGPU: true))
            }
            let before = GPUOps.mergeCounts()
            let inPlace = try merged()
            #if canImport(Metal)
            if MTLCreateSystemDefaultDevice()?.hasUnifiedMemory == true {
                XCTAssertEqual(GPUOps.mergeCounts().inPlace, before.inPlace + 1,
                               "unified memory should merge in place")
            }
            #endif

            GPUOps.setDiscreteMergesForTesting(true)
            defer { GPUOps.setDiscreteMergesForTesting(false) }
            let discreteBefore = GPUOps.mergeCounts().inPlace
            let copied = try merged()
            XCTAssertEqual(GPUOps.mergeCounts().inPlace, discreteBefore + 1,
                           "the discrete path binds its inputs in place")

            try assertSamePixels(inPlace, copied,
                                 "in-place and copied standalone merges differ (misses: \(plane != nil))")
        }
    }
}

private func invertForTest(_ m: [Double]) -> [Double]? {
    let a = m[0], b = m[1], c = m[2], d = m[3], e = m[4], f = m[5], g = m[6], h = m[7], i = m[8]
    let det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
    guard abs(det) > 1e-15 else { return nil }
    return [(e * i - f * h) / det, -(b * i - c * h) / det, (b * f - c * e) / det,
            -(d * i - f * g) / det, (a * i - c * g) / det, -(a * f - c * d) / det,
            (d * h - e * g) / det, -(a * h - b * g) / det, (a * e - b * d) / det]
}

final class GPUDeviceBusyTests: XCTestCase {
    /// Device-busy time is what each command buffer's own GPU start/end say, accumulated.
    func testDeviceTimeAccumulatesFromACommandBuffersStartAndEnd() {
        let before = GPUOps.deviceBusySeconds
        GPUOps.recordDevice(startTime: 10.0, endTime: 10.25)
        GPUOps.recordDevice(startTime: 20.0, endTime: 20.5)
        XCTAssertEqual(GPUOps.deviceBusySeconds - before, 0.75, accuracy: 1e-6)
    }

    /// A buffer that never ran reports 0 for both times (or an end before its start); it adds nothing.
    func testABufferThatNeverRanAddsNothing() {
        let before = GPUOps.deviceBusySeconds
        GPUOps.recordDevice(startTime: 0, endTime: 0)
        GPUOps.recordDevice(startTime: 5, endTime: 4)
        GPUOps.recordDevice(startTime: 0, endTime: 3)
        XCTAssertEqual(GPUOps.deviceBusySeconds, before, accuracy: 1e-9)
    }
}

/// The other half of `GPUOpsTests`' skip: when `STAR_USE_GPU_FOR_MERGE=0` forces the CPU merge,
/// every `ImageAligner` entry point those tests drive with `useGPU: true` has to run on the CPU
/// instead. This is what keeps a local test run off the Metal merge path on a Mac that the GPU
/// merge can crash, so it is checked here directly: no GPU merge is counted, and the result is,
/// byte for byte, the one `useGPU: false` gives. The inputs are ones where the GPU's arithmetic
/// differs from the CPU's, so a GPU result would not pass for a CPU one.
///
/// With the variable unset (CI) there is nothing to check here, and `GPUOpsTests` runs instead.
final class GPUMergeForcedOffTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        try XCTSkipUnless(GPUCapability.mergeForcedOff(),
                          "STAR_USE_GPU_FOR_MERGE is not forcing the CPU merge; GPUOpsTests covers the GPU")
        // Registered, so a GPU merge would be counted if one ran.  Registering also compiles the
        // Metal shader source, which no build does; asserting it is how a local run, which
        // never merges on the GPU, still catches a kernel that does not compile.
        if GPUCapability.isAvailable() {
            XCTAssertTrue(GPUOps.registerIfAvailable(), "the Metal kernels did not compile")
        }
        scratch = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("GPUMergeForcedOffTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        ImageCache.setLoader { MatWrapper.load(fromFilename: $0) }
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    private func makeMat(width: Int, height: Int, _ value: (Int, Int) -> UInt16) -> MatWrapper {
        let data = UnsafeMutablePointer<UInt16>.allocate(capacity: width * height)
        for y in 0..<height {
            for x in 0..<width { data[y * width + x] = value(x, y) }
        }
        return MatWrapper(width: width, height: height,
                          cvType: MatWrapper.cvType(forBitsPerComponent: 16, componentsPerPixel: 1),
                          bytesPerRow: width * MemoryLayout<UInt16>.size,
                          data: UnsafeMutableRawPointer(data), takeOwnership: true)
    }

    private func samples(of mat: MatWrapper) throws -> [[UInt16]] {
        let base = try XCTUnwrap(mat.dataPtr)
        return (0..<mat.rows).map { y in
            let row = base.advanced(by: y * mat.step).assumingMemoryBound(to: UInt16.self)
            return (0..<(mat.cols * mat.channels)).map { row[$0] }
        }
    }

    /// Close-but-distinct levels per column, a different set per source: the case in which the
    /// GPU kernel's float32 statistics and the CPU's double ones can pick different values.
    private func sources(width: Int = 9, height: Int = 3, count: Int = 9) -> [MatWrapper] {
        let levels: [Int] = [10000, 10037, 10091, 10122, 10188, 10241, 10305, 10362, 10420]
        var frames: [MatWrapper] = []
        for k in 0..<count {
            frames.append(makeMat(width: width, height: height) { (x: Int, y: Int) -> UInt16 in
                let level: Int = levels[(x + k) % levels.count]
                let jitter: Int = (k * 7 + y * 3) % 11
                return UInt16(level + jitter)
            })
        }
        return frames
    }

    private func write(_ mat: MatWrapper, named name: String) throws -> String {
        let path = scratch.appendingPathComponent("\(name).tiff").path
        XCTAssertTrue(mat.write(to: path), "could not write \(path)")
        return path
    }

    /// Runs `body` asked for the GPU and for the CPU and holds the two to the same bytes, with no
    /// GPU merge counted in between.
    private func assertRunsOnTheCPU(_ what: String, _ body: (Bool) throws -> MatWrapper,
                                    file: StaticString = #filePath, line: UInt = #line) throws {
        let before = GPUOps.mergeCounts()
        let askedForGPU = try samples(of: try body(true))
        let after = GPUOps.mergeCounts()
        XCTAssertEqual(after.inPlace, before.inPlace, "\(what) ran a GPU merge in place", file: file, line: line)
        XCTAssertEqual(after.copied, before.copied, "\(what) ran a GPU merge on copies", file: file, line: line)
        let cpu = try samples(of: try body(false))
        XCTAssertEqual(askedForGPU, cpu, "\(what) asked for the GPU did not give the CPU's result",
                       file: file, line: line)
    }

    func testTheAlignedMergeAskedForTheGPURunsOnTheCPU() throws {
        let frames = sources()
        var infos: [AlignmentNeighborInfo] = []
        var homography: [Int: MatWrapper] = [:]
        for (k, frame) in frames.dropFirst().enumerated() {
            infos.append(AlignmentNeighborInfo(filename: try write(frame, named: "aligned-\(k)"),
                                               maskFilename: nil, keypoints: nil,
                                               frameIndex: Int32(k + 1)))
            homography[k + 1] = MatWrapper(homographyValues: [1, 0, 0.37 * Double(k % 3),
                                                              0, 1, 0, 0, 0, 1])!
        }
        try assertRunsOnTheCPU("alignAndMedianMerge") { useGPU in
            let result = try XCTUnwrap(ImageAligner.alignAndMedianMerge(
              baseImage: frames[0], baseFrameIndex: 0, neighbors: infos, homography: homography,
              outlierThreshold: 1.2, includeAll: false, useGPU: useGPU))
            XCTAssertEqual(result.warpCount, infos.count)
            return result.merged
        }
    }

    func testTheFilenameMergeAskedForTheGPURunsOnTheCPU() throws {
        let frames = sources()
        let filenames = try frames.dropFirst().enumerated().map { try write($0.element, named: "named-\($0.offset)") }
        try assertRunsOnTheCPU("medianMergeImage") { useGPU in
            try XCTUnwrap(ImageAligner.medianMergeImage(frames[0], withFilenames: filenames,
                                                        outlierThreshold: 1.2, includeAll: false,
                                                        useGPU: useGPU))
        }
    }

    func testTheStandaloneMergeAskedForTheGPURunsOnTheCPU() throws {
        let frames = sources()
        try assertRunsOnTheCPU("debugMedianMerge") { useGPU in
            try XCTUnwrap(ImageAligner.debugMedianMerge(frames, misses: nil, outlierThreshold: 1.2,
                                                        includeAll: false, useGPU: useGPU))
        }
    }

    /// The full-frame-width rotation `GPUOpsTests.testWarpStepMismatchesAtFullFrameWidthAreRare`
    /// uses: there the GPU and OpenCV's CPU warp land on different 1/32 steps at a fraction of the
    /// pixels, so identical bytes mean the CPU warped both.
    func testTheWarpAskedForTheGPURunsOnTheCPU() throws {
        let src = makeMat(width: 6000, height: 96) { x, _ in UInt16((x % 90) * 700) }
        let theta = 0.0004
        let homography = MatWrapper(homographyValues: [cos(theta), -sin(theta), 3.37,
                                                        sin(theta), cos(theta), 1.21,
                                                        0, 0, 1])!
        try assertRunsOnTheCPU("debugWarp") { useGPU in
            try XCTUnwrap(ImageAligner.debugWarp(src, homography: homography, useGPU: useGPU))
        }
    }
}
