import XCTest
import Foundation
import StarCpp
@testable import StarCppBridge

/// Metal aborts the process, rather than returning nil, when asked for a texture past its 2D
/// limit, so a regression here takes the whole test run down with it.
final class GPUTextureLimitTests: XCTestCase {

    /// Wide enough that SIFT's doubled base (16400) is past the limit, short enough to be cheap.
    private let width = 8200
    private let height = 64

    override func setUpWithError() throws {
        try XCTSkipUnless(GPUCapability.isAvailable(), "no supported GPU on this machine")
        GPUOps.registerIfAvailable()
        try XCTSkipUnless(gpu_ops_sift_pyramid_available(), "no GPU SIFT pyramid handler registered")
    }

    #if canImport(Metal) && os(macOS)
    func testAnOversizedFloatTextureIsNil() {
        XCTAssertNil(GPUOps.debugMakeFloatTexture(width: GPUOps.maxTextureDimension + 1, height: 1))
        XCTAssertNil(GPUOps.debugMakeFloatTexture(width: 1, height: GPUOps.maxTextureDimension + 1))
        XCTAssertNotNil(GPUOps.debugMakeFloatTexture(width: GPUOps.maxTextureDimension, height: 1))
    }
    #endif

    func testTheSiftPyramidOfAnOversizedImageReportsFailure() {
        let base = mat_wrapper_new(Int64(width), Int64(height), mat_wrapper_cv_type_for(32, 1))!
        defer { mat_wrapper_release(base) }
        memset(UnsafeMutableRawPointer(mutating: mat_wrapper_data_ptr(base)!), 0,
               mat_wrapper_data_length(base))
        // six octaves of six levels, what the detector asks for at this size
        var out = [MatWrapperRef?](repeating: nil, count: 6 * 6)

        XCTAssertFalse(GPUOps.debugBuildSiftPyramid(base: base, doubleImageSize: true, sigma: 1.6,
                                                    nOctaves: 6, nOctaveLayers: 3, outPyramid: &out))
        XCTAssertTrue(out.allSatisfy { $0 == nil })
    }

    func testFindFeaturesOnAnOversizedImageStillGivesKeypoints() throws {
        let features = try XCTUnwrap(ImageAligner.findFeatures(
          baseImage: starRow(), frameIndex: 0, matchMethod: .knnLowes, mask: nil,
          alignmentType: .sky, maxKeypoints: 2000, writeDebugImages: false,
          groundHorizonExtension: 100, skyHorizonExtension: 0,
          baseImageDilateSize: 20, baseImageThresholdValue: 100, useGPUForSift: true))

        XCTAssertGreaterThan(features.keypointCount, 0)
    }

    /// A dark 8-bit frame with a bright disk every 100 pixels, radii 3 to 8.
    private func starRow() -> MatWrapper {
        let data = UnsafeMutablePointer<UInt8>.allocate(capacity: width * height)
        data.initialize(repeating: 4, count: width * height)
        for (index, cx) in stride(from: 50, to: width - 50, by: 100).enumerated() {
            let radius = 3 + index % 6
            let cy = height / 2
            for dy in -radius...radius {
                for dx in -radius...radius where dx * dx + dy * dy <= radius * radius {
                    data[(cy + dy) * width + cx + dx] = 250
                }
            }
        }
        return MatWrapper(width: width, height: height,
                          cvType: MatWrapper.cvType(forBitsPerComponent: 8, componentsPerPixel: 1),
                          bytesPerRow: width, data: UnsafeMutableRawPointer(data),
                          takeOwnership: true)
    }
}
