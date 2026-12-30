import XCTest
import StarCore
@testable import Star

/// Choosing a folder again with Open keeps the config.json it already has, rather than overwriting it with a fresh one.
@MainActor
final class ReopenFolderKeepsConfigTests: XCTestCase {

    private var dir: URL!
    private var original: UserPreferences!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("star-reopen-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        original = UserPreferencesStore.shared.preferences
    }

    override func tearDown() async throws {
        UserPreferencesStore.shared.preferences = original
        try? FileManager.default.removeItem(at: dir)
    }

    func testOpeningAFolderAgainKeepsItsSavedConfig() async throws {
        let sequence = dir.appendingPathComponent("seq", isDirectory: true)
        try FileManager.default.createDirectory(at: sequence, withIntermediateDirectories: true)
        for index in 0..<3 {
            var bytes = Data("P6\n32 24\n255\n".utf8)
            bytes.append(Data(repeating: UInt8(20 + index), count: 32 * 24 * 3))
            try bytes.write(to: sequence.appendingPathComponent("frame_00\(index).ppm"))
        }

        var saved = Config(outputPath: dir.path, imageSequenceName: "seq", imageSequencePath: dir.path,
                           writeOutlierGroupFiles: true, writeFramePreviewFiles: true,
                           writeFrameProcessedPreviewFiles: true, writeFrameThumbnailFiles: true)
        saved.pixelReplacementOverrides[1] = .selective
        saved.hasStaticReferenceHorizon = true
        try saved.writeJson(named: "config.json")
        let path = saved.jsonPath(named: "config.json")

        let viewModel = ViewModel()
        try await viewModel.startup(withNewImageSequence: sequence.path)
        defer { viewModel.unloadSequence() }

        let onDisk = try Config.read(fromJsonFilename: path)
        XCTAssertEqual(onDisk.pixelReplacementOverrides[1], .selective)
        XCTAssertTrue(onDisk.hasStaticReferenceHorizon)

        let live = try XCTUnwrap(viewModel.imageSequence)
        XCTAssertEqual(live.pixelReplacementOverrides[1], .selective)
    }

    func testOpeningAVideoAgainKeepsTheChosenRenderSettings() async throws {
        let sequence = dir.appendingPathComponent("seq", isDirectory: true)
        try FileManager.default.createDirectory(at: sequence, withIntermediateDirectories: true)
        for index in 0..<3 {
            var bytes = Data("P6\n32 24\n255\n".utf8)
            bytes.append(Data(repeating: UInt8(20 + index), count: 32 * 24 * 3))
            try bytes.write(to: sequence.appendingPathComponent("frame_00\(index).ppm"))
        }
        let clip = dir.appendingPathComponent("clip.mov").path
        try Data([1]).write(to: URL(fileURLWithPath: clip))

        var saved = Config(outputPath: dir.path, imageSequenceName: "seq", imageSequencePath: dir.path,
                           writeOutlierGroupFiles: true, writeFramePreviewFiles: true,
                           writeFrameProcessedPreviewFiles: true, writeFrameThumbnailFiles: true)
        saved.frameRate = .fps_30
        saved.codec = .hevc
        saved.encoder = .libx265
        saved.pixelFormat = .yuv420p
        saved.muxer = .mp4
        saved.sourceVideoPath = clip
        try saved.writeJson(named: "config.json")
        let path = saved.jsonPath(named: "config.json")

        let video = VideoInfo(frameRate: .fps_24, codec: .prores, encoder: .prores,
                              pixelFormat: .yuv444p10le, muxer: .mov, hasAudio: true, sourcePath: clip)
        let viewModel = ViewModel()
        try await viewModel.startup(withNewImageSequence: sequence.path, and: video)
        defer { viewModel.unloadSequence() }

        let onDisk = try Config.read(fromJsonFilename: path)
        XCTAssertEqual(onDisk.frameRate, .fps_30)
        XCTAssertEqual(onDisk.codec, .hevc)
        XCTAssertEqual(onDisk.encoder, .libx265)
        XCTAssertEqual(onDisk.pixelFormat, .yuv420p)
        XCTAssertEqual(onDisk.muxer, .mp4)
        XCTAssertTrue(onDisk.hasAudio)
    }
}
