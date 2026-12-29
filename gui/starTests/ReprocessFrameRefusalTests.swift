import XCTest
import StarCore
@testable import Star

/// #4532: Re-process This Frame and Find Outliers refuse, touching nothing, during a run or with the working files gone.
/// The button deleted the frame's images and outliers first and asked afterwards (and never about a run).
final class ReprocessFrameRefusalTests: XCTestCase {

    @MainActor
    func testWithARunGoingNothingIsDeletedAndTheRefusalIsReported() async throws {
        let (model, _, directory) = try await threeFrameModel()
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = try await plantFrameFiles(on: model)
        let frame = try XCTUnwrap(model.frames[0].frame)
        model.isProcessingFrames = true
        defer { model.isProcessingFrames = false }

        await model.reprocessCurrentFrameFromStart()
        assertRefused(model, key: "ui.processing_run_going_stop_or_wait", keeping: files)

        model.showErrorAlert = false
        model.errorMessage = ""
        model.findOutliersAndRender(frame: frame)
        assertRefused(model, key: "ui.processing_run_going_stop_or_wait", keeping: files)
    }

    @MainActor
    func testWithTheWorkingFilesGoneReProcessDeletesNothing() async throws {
        let (model, _, directory) = try await threeFrameModel { $0.intermediateDataDeleted = true }
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertTrue(model.workingFilesGone)
        let files = try await plantFrameFiles(on: model)

        await model.reprocessCurrentFrameFromStart()

        assertRefused(model, key: "ui.working_files_deleted_after_rendering", keeping: files)
    }

    /// The menu items are off during a run.
    func testTheMenuDisablesBothItemsDuringARun() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("star/StarCommands.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        for button in ["ReProcessCurrentFrameButton", "FindOutliersOnCurrentFrameButton"] {
            let pattern = button + #"\(\)\s*\.environment\(viewModel\)\s*\.disabled\(viewModel\.isProcessingFrames\)"#
            XCTAssertNotNil(source.range(of: pattern, options: .regularExpression), button)
        }
    }

    @MainActor
    private func assertRefused(_ model: ImageSequenceViewModel, key: String, keeping files: [String],
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(model.showErrorAlert, file: file, line: line)
        XCTAssertEqual(model.errorMessage, localized(key), file: file, line: line)
        XCTAssertNotNil(model.frames[0].outlierViews, "the re-find started", file: file, line: line)
        for path in files {
            XCTAssertTrue(FileManager.default.fileExists(atPath: path), "deleted \(path)", file: file, line: line)
        }
    }

    /// A rendered output and both outlier files for frame 0, which is current, and outlier views for it.
    @MainActor
    private func plantFrameFiles(on model: ImageSequenceViewModel) async throws -> [String] {
        model.currentIndex = 0
        model.frames[0].outlierViews = []
        let frame = try XCTUnwrap(model.frames[0].frame)
        let output = try XCTUnwrap(frame.imageAccessor.nameForImage(frameIndex: 0, ofType: .final, atSize: .original))
        let files = [output, await frame.blobBinaryFilename, await frame.trashBinaryFilename]
        for file in files {
            try FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent,
                                                    withIntermediateDirectories: true)
            try Data("x".utf8).write(to: URL(fileURLWithPath: file))
        }
        return files
    }
}
