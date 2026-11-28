import XCTest
import StarCore
@testable import Star

/// A frame whose original comes out of its video after the sequence has opened offers it, without a reopen.
@MainActor
final class ExtractedOriginalsTests: XCTestCase {

    private final class StubSource: FrameSource, @unchecked Sendable {
        let frameCount: Int
        var availableFrames: IndexSet
        private let stream: AsyncStream<FrameSourceEvent>
        let continuation: AsyncStream<FrameSourceEvent>.Continuation

        init(frameCount: Int, available: IndexSet) {
            self.frameCount = frameCount
            self.availableFrames = available
            (stream, continuation) = AsyncStream.makeStream()
        }

        var progress: FrameExtractionProgress {
            FrameExtractionProgress(extracted: availableFrames.count, total: frameCount,
                                    isComplete: availableFrames.count == frameCount)
        }
        func path(forFrame index: Int) -> String { "/nonexistent/\(index).jpg" }
        func isAvailable(_ index: Int) -> Bool { availableFrames.contains(index) }
        func availability(_ index: Int) -> FrameAvailability { isAvailable(index) ? .available : .failed("not yet") }
        func whenAvailable(_ index: Int,
                           _ callback: @escaping @Sendable (Result<Void, Error>) -> Void) -> FrameWaitToken { .none }
        func prioritize(_ indices: [Int], reason: FramePriorityReason) {}
        func events() -> AsyncStream<FrameSourceEvent> { stream }
        func estimatedSecondsUntilAvailable(_ index: Int) -> Double? { nil }
        var sweepHead: Int? { nil }
        func stop() {}
    }

    private func sequence(over source: StubSource) -> ImageSequenceViewModel {
        var config = Config()
        config.useGPUForMerge = false
        let manager = ConfigManager(configFilename: NSTemporaryDirectory() + "originals-\(UUID().uuidString).json",
                                    config: config)
        let model = ImageSequenceViewModel(viewModel: nil, configManager: manager, trashLevel: 0.5, smallTrashMax: 0)
        model.set(numberOfFrames: source.frameCount)
        model.frameSource = source
        return model
    }

    private func originals(_ model: ImageSequenceViewModel) -> [Bool] {
        model.frames.map { $0.hasImage(type: .original) }
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition())
    }

    func testFramesOfferTheirOriginalAsTheyArrive() async throws {
        let source = StubSource(frameCount: 4, available: IndexSet(integer: 0))
        let model = sequence(over: source)
        model.startWatchingExtraction()
        XCTAssertEqual(originals(model), [true, false, false, false])

        // arrived between the first look and the subscription: only the snapshot says so
        source.continuation.yield(.snapshot(available: IndexSet(integersIn: 0..<2), frameCount: 4,
                                            progress: source.progress))
        try await wait { originals(model) == [true, true, false, false] }

        source.continuation.yield(.framesAvailable(IndexSet(integersIn: 2..<4)))
        try await wait { originals(model) == [true, true, true, true] }
        XCTAssertTrue(model.frames.allSatisfy(\.isExtracted))
        XCTAssertTrue(model.availableModes.contains(.original))
    }

    func testAVideoThatFinishedWhileTheSequenceLoadedOffersEveryOriginal() {
        let source = StubSource(frameCount: 3, available: IndexSet(integersIn: 0..<3))
        let model = sequence(over: source)
        model.startWatchingExtraction()
        XCTAssertEqual(originals(model), [true, true, true])
        XCTAssertFalse(model.isExtractingFrames)
    }
}
