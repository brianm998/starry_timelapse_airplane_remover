import XCTest
import ArgumentParser
import StarCore
@testable import star

/// `star <dir>/config.json` used to print a config load failure and then carry on with an
/// empty config, so the user saw an unrelated error about a folder they never named. The
/// load is now a throwing function whose error ends the run.
final class ConfigLoadTests: XCTestCase {

    private func tempFile(_ contents: String?) throws -> String {
        let dir = FileManager.default.temporaryDirectory
          .appendingPathComponent("ConfigLoadTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("config.json").path
        if let contents { try contents.write(toFile: path, atomically: true, encoding: .utf8) }
        return path
    }

    func testInvalidConfigJsonThrowsWithItsPath() async throws {
        let path = try tempFile("{ this is not json")
        do {
            _ = try await loadSavedConfig(at: path)
            XCTFail("an unreadable config must throw")
        } catch {
            let text = "\(error)"
            XCTAssertTrue(text.contains(path), "error should name the file: \(text)")
            XCTAssertTrue(text.contains("DecodingError") || text.contains("dataCorrupted"),
                          "error should carry the decode failure: \(text)")
        }
    }

    func testMissingConfigThrowsWithItsPath() async throws {
        let path = try tempFile(nil)
        do {
            _ = try await loadSavedConfig(at: path)
            XCTFail("a missing config must throw")
        } catch {
            XCTAssertTrue("\(error)".contains(path))
        }
    }

    func testValidConfigLoads() async throws {
        let path = try tempFile(nil)
        var config = Config()
        config.detectionType = .strong
        try config.writeJson(named: path, overwrite: true)
        let manager = try await loadSavedConfig(at: path)
        let loaded = await manager.config()
        XCTAssertEqual(loaded.detectionType, .strong)
    }

    // MARK: - `star <folder>` starting from a saved config

    private func tempOutput() throws -> String {
        let dir = FileManager.default.temporaryDirectory
          .appendingPathComponent("ConfigLoadTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir.path
    }

    /// What `star <output>/seq <flags>` starts from.
    private func sequenceConfig(in output: String,
                                flags: [String] = [],
                                videoInfo: VideoInfo? = nil) throws -> (config: Config, reopenedFrom: String?) {
        let cli = try StarCli.parse(flags + ["\(output)/seq"])
        return configForSequence(outputPath: output,
                                 imageSequenceName: "seq",
                                 imageSequencePath: output,
                                 configOverrides: cli.configOverrides,
                                 videoInfo: videoInfo)
    }

    /// Saves, where `star` would look, a config with settings no flag set.
    private func save(in output: String, _ change: (inout Config) -> Void = { _ in }) throws -> String {
        var saved = try sequenceConfig(in: output).config
        saved.tripodHeadWasMoving = true
        saved.mergeStreamingThresholdMB = 1234
        saved.pixelReplacementOverrides[7] = .selective
        change(&saved)
        try FileManager.default.createDirectory(atPath: saved.tempOutputPath, withIntermediateDirectories: true)
        let path = saved.jsonPath(named: "config.json")
        try saved.writeJson(named: path, overwrite: true)
        return path
    }

    func testSavedSettingsSurviveARunWithNoFlags() throws {
        let output = try tempOutput()
        let path = try save(in: output)

        let (config, reopenedFrom) = try sequenceConfig(in: output)

        XCTAssertEqual(reopenedFrom, path)
        XCTAssertTrue(config.tripodHeadWasMoving)
        XCTAssertEqual(config.mergeStreamingThresholdMB, 1234)
        XCTAssertEqual(config.pixelReplacementOverrides[7], .selective)
    }

    func testAFlagWinsOverTheSavedValueAndIsSaved() async throws {
        let output = try tempOutput()
        let path = try save(in: output) { $0.cleanMethod = .automatic(true) }

        let (config, _) = try sequenceConfig(in: output, flags: ["-c", "selective"])
        XCTAssertEqual(config.cleanMethod, .selective)
        XCTAssertTrue(config.tripodHeadWasMoving)

        let manager = await ConfigManager(configFilename: "config.json", config: config)
        try await manager.save()
        let written = try Config.read(fromJsonFilename: path)
        XCTAssertEqual(written.cleanMethod, .selective)
        XCTAssertEqual(written.pixelReplacementOverrides[7], .selective)
    }

    func testWithNoSavedConfigTheDefaultsAndFlagsAreUsed() throws {
        let output = try tempOutput()

        let (config, reopenedFrom) = try sequenceConfig(in: output, flags: ["--moving-camera"])

        var expected = Config(outputPath: output,
                              imageSequenceName: "seq",
                              imageSequencePath: output,
                              writeOutlierGroupFiles: false,
                              writeFramePreviewFiles: false,
                              writeFrameProcessedPreviewFiles: false,
                              writeFrameThumbnailFiles: false)
        expected.tripodHeadWasMoving = true
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        XCTAssertNil(reopenedFrom)
        XCTAssertEqual(String(decoding: try encoder.encode(config), as: UTF8.self),
                       String(decoding: try encoder.encode(expected), as: UTF8.self))
    }

    private func video(at path: String) -> VideoInfo {
        VideoInfo(frameRate: .fps_30, codec: .prores, encoder: .prores, pixelFormat: .yuv422p10le,
                  muxer: .mov, hasAudio: true, sourcePath: path)
    }

    func testTheSameVideoKeepsTheSavedRenderSettings() throws {
        let output = try tempOutput()
        _ = try save(in: output) {
            $0.frameRate = .fps_24
            $0.sourceVideoPath = "\(output)/clip.mov"
        }

        let (config, _) = try sequenceConfig(in: output, videoInfo: video(at: "\(output)/clip.mov"))

        XCTAssertEqual(config.frameRate, .fps_24)
        XCTAssertTrue(config.hasAudio)
    }

    func testAnotherVideoBringsItsOwnRenderSettings() throws {
        let output = try tempOutput()
        _ = try save(in: output) {
            $0.frameRate = .fps_24
            $0.sourceVideoPath = "\(output)/other.mov"
        }

        let (config, _) = try sequenceConfig(in: output, videoInfo: video(at: "\(output)/clip.mov"))

        XCTAssertEqual(config.frameRate, .fps_30)
        XCTAssertEqual(config.sourceVideoPath, "\(output)/clip.mov")
    }
}
