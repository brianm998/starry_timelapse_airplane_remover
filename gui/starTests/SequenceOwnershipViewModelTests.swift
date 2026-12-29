import XCTest
import StarCore
@testable import Star

/// The app on a sequence another star has: the question instead of the sequence, nothing written, and Open Anyway.
@MainActor
final class SequenceOwnershipViewModelTests: XCTestCase {

    private var dir: URL!
    private var original: UserPreferences!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("star-ownership-gui-\(UUID().uuidString)", isDirectory: true)
        let folder = dir.appendingPathComponent("night", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for index in 0..<3 {
            var bytes = Data("P6\n32 24\n255\n".utf8)
            bytes.append(Data(repeating: UInt8(20 + index), count: 32 * 24 * 3))
            try bytes.write(to: folder.appendingPathComponent("frame_00\(index).ppm"))
        }
        original = UserPreferencesStore.shared.preferences
    }

    override func tearDown() async throws {
        UserPreferencesStore.shared.preferences = original
        try? FileManager.default.removeItem(at: dir)
    }

    private var sequence: String { dir.appendingPathComponent("night").path }
    private var working: String { dir.appendingPathComponent("star_temp_night").path }

    func testAnotherOwnerAsksAndOpenAnywayOpens() async throws {
        let other = try XCTUnwrap(SequenceOwnership.holdAsAnotherProcess(folder: working, client: .cli))
        defer { other.release() }
        let viewModel = ViewModel()

        do {
            try await viewModel.startup(withNewImageSequence: sequence)
            XCTFail("the open should have been refused")
        } catch {}

        let notice = try XCTUnwrap(viewModel.sequenceInUse)
        XCTAssertEqual(notice.refusal.client, .cli)
        XCTAssertEqual(notice.refusal.description,
                       localized("error.sequence_in_use", localized("sequence_client.cli")))
        XCTAssertFalse(viewModel.showErrorAlert)
        XCTAssertNil(viewModel.imageSequence)
        XCTAssertFalse(viewModel.isLoadingImageSequence)
        XCTAssertFalse(FileManager.default.fileExists(atPath: "\(working)/config.json"))

        viewModel.openSequenceAnyway(notice)
        await viewModel.eraserTask?.value

        XCTAssertNil(viewModel.sequenceInUse)
        XCTAssertNotNil(viewModel.imageSequence)
        XCTAssertTrue(SequenceOwnership.holds(folder: working))

        viewModel.unloadSequence()
        await viewModel.closingSequence?.value
        XCTAssertFalse(SequenceOwnership.holds(folder: working))
    }

    func testTheAppMayCloseAndReopenASequence() async throws {
        let viewModel = ViewModel()
        try await viewModel.startup(withNewImageSequence: sequence)
        viewModel.unloadSequence()
        try await viewModel.startup(withNewImageSequence: sequence)
        XCTAssertNil(viewModel.sequenceInUse)
        await viewModel.closingSequence?.value
        XCTAssertTrue(SequenceOwnership.holds(folder: working), "the close of the first must not give up the second's")
        viewModel.unloadSequence()
        await viewModel.closingSequence?.value
        XCTAssertFalse(SequenceOwnership.holds(folder: working))
    }
}
