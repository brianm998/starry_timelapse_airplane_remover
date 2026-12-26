import XCTest
import StarCppBridge
@testable import StarCore
import StarCppBridge

/// Tests for `useGPUForMerge`, which replaced the plain `useGPU` name (renamed so it could
/// not be misread as a single GPU-for-everything switch — `useGPUForSIFT`/`useGPUForAKAZE`
/// are separate flags that this rename does not touch). Same shape as
/// `KeypointDivisorTests`: old config.json files hold the old key, and `LegacyCodingKeys`
/// is the only place that key is still read.
final class UseGPUForMergeLegacyKeyTests: XCTestCase {

    private func decode(_ json: String) throws -> Config {
        try JSONDecoder().decode(Config.self, from: Data(json.utf8))
    }

    func testLegacyKeyIsHonored() throws {
        let c = try decode(#"{"useGPU": false}"#)
        XCTAssertFalse(c.useGPUForMerge, "an old config.json's useGPU: false must still apply")
    }

    func testLegacyKeyDoesNotBreakTheWholeDecode() throws {
        let json = #"{"useGPU": false, "imageWidth": 7952}"#
        let c = try decode(json)
        XCTAssertEqual(c.imageWidth, 7952,
                       "a legacy key must not throw and take every other setting with it")
    }

    func testNewKeyWinsWhenBothArePresent() throws {
        let c = try decode(#"{"useGPUForMerge": true, "useGPU": false}"#)
        XCTAssertEqual(c.useGPUForMerge, !GPUCapability.mergeForcedOff(), "a config written by a newer star already has the new key")
    }

    func testAbsentKeysLeaveTheDefault() throws {
        let c = try decode(#"{"imageWidth": 100}"#)
        XCTAssertEqual(c.useGPUForMerge, GPUCapability.mergeOnByDefault() && !GPUCapability.mergeForcedOff(), "defaults to on only with unified memory")
        XCTAssertEqual(c.useGPUForSIFT, GPUCapability.isAvailable())
        XCTAssertEqual(c.useGPUForAKAZE, GPUCapability.isAvailable())
    }

    /// The default is off on a discrete GPU, but a config that already says on stays on.
    func testSavedTrueSurvivesARoundTrip() throws {
        var saved = Config()
        saved.useGPUForMerge = true
        let decoder = JSONDecoder()
        decoder.userInfo[Config.environmentUserInfoKey] = [String: String]()
        let read = try decoder.decode(Config.self, from: JSONEncoder().encode(saved))
        XCTAssertTrue(read.useGPUForMerge)
    }

    func testEnvironmentForcesCPU() throws {
        func decode(_ json: String, _ env: [String: String]) throws -> Config {
            let d = JSONDecoder()
            d.userInfo[Config.environmentUserInfoKey] = env
            return try d.decode(Config.self, from: Data(json.utf8))
        }
        let off = ["STAR_USE_GPU_FOR_MERGE": "0"]
        XCTAssertFalse(try decode(#"{"imageWidth": 100}"#, off).useGPUForMerge, "the default")
        XCTAssertFalse(try decode(#"{"useGPUForMerge": true}"#, off).useGPUForMerge, "config.json true")
        XCTAssertFalse(try decode(#"{"useGPU": true}"#, off).useGPUForMerge, "legacy key true")
        XCTAssertTrue(try decode(#"{"useGPUForMerge": true}"#, ["STAR_USE_GPU_FOR_MERGE": "1"]).useGPUForMerge,
                      "1 leaves the config alone")
    }
}
