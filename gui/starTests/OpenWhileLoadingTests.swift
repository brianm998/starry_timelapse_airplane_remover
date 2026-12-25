import XCTest
import StarCore
@testable import Star

/// File > Open during the loading view: the load in flight is cancelled, and nothing it does afterwards touches the newer one.
@MainActor
final class OpenWhileLoadingTests: XCTestCase {

    private var dir: URL!
    private var original: UserPreferences!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("star-open-loading-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        original = UserPreferencesStore.shared.preferences
    }

    override func tearDown() async throws {
        UserPreferencesStore.shared.preferences = original
        try? FileManager.default.removeItem(at: dir)
    }

    /// A config whose frames are gone: its load suspends, and then fails.
    private func configThatFailsToLoad() throws -> String {
        let config = Config(outputPath: dir.path, imageSequenceName: "gone", imageSequencePath: dir.path,
                            writeOutlierGroupFiles: false, writeFramePreviewFiles: true,
                            writeFrameProcessedPreviewFiles: false, writeFrameThumbnailFiles: false)
        try config.writeJson(named: "config.json")
        return config.jsonPath(named: "config.json")
    }

    func testChoosingAnotherSourceCancelsTheLoadInFlight() {
        let viewModel = ViewModel()
        viewModel.isLoadingImageSequence = true
        viewModel.isProbingImageSequence = true
        viewModel.loadingImageSequenceFilename = "first"
        let path = dir.appendingPathComponent("second.mov").path

        viewModel.openChosen(.video, path: path)

        XCTAssertFalse(viewModel.isLoadingImageSequence)
        XCTAssertFalse(viewModel.isProbingImageSequence)
        XCTAssertNil(viewModel.loadingImageSequenceFilename)
        XCTAssertEqual(viewModel.pendingVideoImport?.path, path)
    }

    func testAReplacedLoadThatFailsRaisesNoError() async throws {
        let viewModel = ViewModel()
        let path = try configThatFailsToLoad()
        let first = Task { try await viewModel.startup(withConfigFile: path) }
        while !viewModel.isLoadingImageSequence { await Task.yield() }

        viewModel.openChosen(.video, path: dir.appendingPathComponent("second.mov").path)
        // the newer load's state, which the first must leave alone
        viewModel.isLoadingImageSequence = true

        let result = await first.result
        XCTAssertThrowsError(try result.get())
        XCTAssertTrue(viewModel.isLoadingImageSequence)
        XCTAssertFalse(viewModel.showErrorAlert)
        XCTAssertNil(viewModel.imageSequence)
    }

    func testALoadNothingReplacedStillReportsItsFailure() async throws {
        let viewModel = ViewModel()
        let path = try configThatFailsToLoad()
        do {
            try await viewModel.startup(withConfigFile: path)
            XCTFail("a sequence with no frames opened")
        } catch {}
    }
}
