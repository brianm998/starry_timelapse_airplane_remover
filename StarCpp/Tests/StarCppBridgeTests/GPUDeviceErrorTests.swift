import XCTest
import StarCpp
#if canImport(Metal) && os(macOS)
import Metal
#endif
@testable import StarCppBridge

/// After a device error the rest of the run merges on the CPU.
///
/// Every command buffer here is faulted (`GPUOps.commandFault`) and never committed, so no
/// GPU work runs: these are safe where the GPU merge itself is not, and they call the C entry
/// points directly so that `STAR_USE_GPU_FOR_MERGE=0` does not turn `useGPU` back into false.
/// The fault stays set for a whole test, so a merge that wrongly reached the GPU would still
/// not be committed.
final class GPUDeviceErrorTests: XCTestCase {

    #if canImport(Metal) && os(macOS)
    private var scratch: URL!

    override func setUpWithError() throws {
        try XCTSkipUnless(GPUCapability.isAvailable(), "no supported GPU on this machine")
        GPUOps.registerIfAvailable()
        GPUOps.startRun()
        try XCTSkipUnless(gpu_ops_warp_available(), "no GPU warp handler registered")
        scratch = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("GPUDeviceErrorTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        ImageCache.setLoader { MatWrapper.load(fromFilename: $0) }
    }

    override func tearDownWithError() throws {
        GPUOps.commandFault = nil
        GPUOps.startRun()
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    private func deviceError(_ code: MTLCommandBufferError.Code) -> GPUOps.CommandFault {
        .error(NSError(domain: MTLCommandBufferErrorDomain, code: Int(code.rawValue)))
    }

    private func frame(_ seed: Int) -> MatWrapper {
        let width = 64, height = 48
        let data = UnsafeMutablePointer<UInt16>.allocate(capacity: width * height)
        for i in 0..<(width * height) { data[i] = UInt16(1000 + (i * (seed + 3)) % 251) }
        return MatWrapper(width: width, height: height,
                          cvType: MatWrapper.cvType(forBitsPerComponent: 16, componentsPerPixel: 1),
                          bytesPerRow: width * 2,
                          data: UnsafeMutableRawPointer(data),
                          takeOwnership: true)
    }

    private func pixels(_ ref: MatWrapperRef?) throws -> Data {
        let ref = try XCTUnwrap(ref)
        defer { mat_wrapper_release(ref) }
        let pointer = try XCTUnwrap(mat_wrapper_data_ptr(ref))
        return Data(bytes: pointer, count: mat_wrapper_data_length(ref))
    }

    private var shift: MatWrapper {
        MatWrapper(homographyValues: [1, 0, 1.5, 0, 1, 0.5, 0, 0, 1])!
    }

    private func alignedMerge(useGPU: Bool) throws -> Data {
        var names: [UnsafeMutablePointer<CChar>] = []
        defer { names.forEach { free($0) } }
        let neighbors = (1...3).map { index -> AlignmentNeighborData in
            let path = scratch.appendingPathComponent("n\(index).tiff").path
            frame(index).write(to: path)
            names.append(strdup(path))
            return AlignmentNeighborData(filename: names[index - 1], maskFilename: nil,
                                         keypoints: nil, frameIndex: Int32(index))
        }
        let base = frame(0), homography = shift
        var keys: [Int32] = [1, 2, 3]
        var values: [MatWrapperRef?] = [homography.ref, homography.ref, homography.ref]
        var warpCount: Int32 = 0
        var error: UnsafePointer<CChar>?
        let merged = neighbors.withUnsafeBufferPointer { n in
            ia_align_and_median_merge(base.ref, 0, n.baseAddress, Int32(n.count),
                                      &keys, &values, Int32(keys.count),
                                      1.2, false, nil, 0, 1, useGPU, false, nil, nil,
                                      false, nil, false, -1, -1, nil, &warpCount, &error)
        }
        XCTAssertEqual(warpCount, 3)
        return try withExtendedLifetime((base, homography)) { try pixels(merged) }
    }

    private func medianMerge(useGPU: Bool) throws -> Data {
        let frames = (0..<4).map { frame($0) }
        var refs: [MatWrapperRef?] = frames.map { $0.ref }
        return try withExtendedLifetime(frames) {
            try pixels(ia_debug_median_merge(&refs, Int32(refs.count), nil, 1.2, true, useGPU))
        }
    }

    private func warp(useGPU: Bool) throws -> Data {
        let source = frame(0), homography = shift
        return try withExtendedLifetime((source, homography)) {
            try pixels(ia_debug_warp(source.ref, homography.ref, useGPU))
        }
    }

    func testAfterADeviceErrorNothingElseReachesTheGPUAndTheOutputIsTheCPUs() throws {
        let cpuAligned = try alignedMerge(useGPU: false)
        let cpuMedian = try medianMerge(useGPU: false)
        let cpuWarp = try warp(useGPU: false)

        GPUOps.commandFault = deviceError(.outOfMemory)
        let before = GPUOps.commandsSubmitted

        XCTAssertEqual(try alignedMerge(useGPU: true), cpuAligned)
        XCTAssertEqual(GPUOps.commandsSubmitted, before + 1, "one command, the one that failed")
        XCTAssertTrue(GPUOps.mergeIsOff)

        XCTAssertEqual(try alignedMerge(useGPU: true), cpuAligned)
        XCTAssertEqual(try medianMerge(useGPU: true), cpuMedian)
        XCTAssertEqual(try warp(useGPU: true), cpuWarp)
        XCTAssertEqual(GPUOps.commandsSubmitted, before + 1)
    }

    func testACommandThatNeverFinishesIsGivenUpOn() throws {
        let cpuMedian = try medianMerge(useGPU: false)

        GPUOps.commandFault = .neverCompletes(timeout: 0.05)
        let before = GPUOps.commandsSubmitted

        XCTAssertEqual(try medianMerge(useGPU: true), cpuMedian)
        XCTAssertTrue(GPUOps.mergeIsOff)
        XCTAssertEqual(try medianMerge(useGPU: true), cpuMedian)
        XCTAssertEqual(GPUOps.commandsSubmitted, before + 1)
    }

    func testANewRunTriesTheGPUAgain() throws {
        GPUOps.commandFault = deviceError(.deviceRemoved)
        _ = try medianMerge(useGPU: true)
        let before = GPUOps.commandsSubmitted

        GPUOps.startRun()
        XCTAssertFalse(GPUOps.mergeIsOff)
        _ = try medianMerge(useGPU: true)
        XCTAssertEqual(GPUOps.commandsSubmitted, before + 1)
    }

    func testAFailureThatIsNotTheDevicesLeavesGPUMergeOn() throws {
        GPUOps.commandFault = deviceError(.invalidResource)
        _ = try medianMerge(useGPU: true)
        XCTAssertFalse(GPUOps.mergeIsOff)
    }

    func testWhichErrorsAreTheDevices() {
        func error(_ code: MTLCommandBufferError.Code) -> Error {
            NSError(domain: MTLCommandBufferErrorDomain, code: Int(code.rawValue))
        }
        for code in [MTLCommandBufferError.Code.timeout, .pageFault, .accessRevoked,
                     .outOfMemory, .deviceRemoved] {
            XCTAssertTrue(GPUOps.isDeviceError(error(code)), "\(code.rawValue)")
        }
        XCTAssertFalse(GPUOps.isDeviceError(error(.invalidResource)))
        XCTAssertFalse(GPUOps.isDeviceError(NSError(domain: NSPOSIXErrorDomain, code: 8)))
        XCTAssertFalse(GPUOps.isDeviceError(nil))
    }
    #endif
}
