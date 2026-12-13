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
}
