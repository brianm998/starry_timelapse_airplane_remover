import XCTest
@testable import StarCore

final class FrameSourceTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("FrameSourceTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    func testADirectorySourceHasEveryFrameAtOnceInTheOrderImageSequenceUsed() async throws {
        for name in ["image_0002.tiff", "image_0001.tiff", "image_0003.tiff", "notes.txt"] {
            XCTAssertTrue(FileManager.default.createFile(atPath: scratch.appendingPathComponent(name).path, contents: Data([0])))
        }
        let source = try DirectoryFrameSource(dirname: scratch.path, supportedImageFileTypes: [".tiff"])
        XCTAssertEqual(source.frameCount, 3)
        XCTAssertEqual(source.path(forFrame: 0), "\(scratch.path)/image_0001.tiff")
        XCTAssertTrue((0..<3).allSatisfy(source.isAvailable))
        XCTAssertFalse(source.isAvailable(3))
        XCTAssertEqual(source.availableFrames, IndexSet(0..<3))
        XCTAssertTrue(source.progress.isComplete)
        XCTAssertEqual(source.estimatedSecondsUntilAvailable(1), 0)

        let sequence = try ImageSequence(dirname: scratch.path, supportedImageFileTypes: [".tiff"])
        let names = await sequence.filenames
        XCTAssertEqual(names, (0..<3).map { source.path(forFrame: $0) })
    }

    func testTheSortKeyIsThePlainName() throws {
        touch(["a!b_1.tif", "a b_1.tif", "frame_10.tif", "frame_2.tif"])
        let source = try DirectoryFrameSource(dirname: scratch.path, supportedImageFileTypes: listedTypes)
        let names = (0..<source.frameCount).map { (source.path(forFrame: $0) as NSString).lastPathComponent }
        XCTAssertEqual(names, ["a b_1.tif", "a!b_1.tif", "frame_2.tif", "frame_10.tif"])
    }

    private let listedTypes = [".tif", ".tiff", "jpg", "jpeg", "png", "bmp", "ndr", "ppm", "pgm", "pdm"]

    private func touch(_ names: [String]) {
        for name in names {
            XCTAssertTrue(FileManager.default.createFile(atPath: scratch.appendingPathComponent(name).path, contents: Data([0])))
        }
    }

    func testUppercaseExtensionsAreListed() throws {
        touch(["A_0003.Tiff", "A_0001.JPG", "A_0002.TIF"])
        let source = try DirectoryFrameSource(dirname: scratch.path, supportedImageFileTypes: listedTypes)
        XCTAssertEqual(source.filenames, ["A_0001.JPG", "A_0002.TIF", "A_0003.Tiff"].map { "\(scratch.path)/\($0)" })
    }

    func testFramesDifferingOnlyByExtensionAreRefused() throws {
        touch(["IMG_0001.jpg", "IMG_0001.tif", "IMG_0002.jpg"])
        XCTAssertThrowsError(try DirectoryFrameSource(dirname: scratch.path, supportedImageFileTypes: listedTypes)) { error in
            let message = "\(error)"
            XCTAssertTrue(message.contains("IMG_0001.jpg"), message)
            XCTAssertTrue(message.contains("IMG_0001.tif"), message)
        }
    }

    func testTheStemCheckIgnoresCase() throws {
        touch(["a_0001.jpg", "A_0001.TIF"])
        XCTAssertThrowsError(try DirectoryFrameSource(dirname: scratch.path, supportedImageFileTypes: listedTypes))
    }

    func testOnlyFilesWithARealImageExtensionAreFrames() throws {
        try FileManager.default.createDirectory(at: scratch.appendingPathComponent("rejects_jpg"), withIntermediateDirectories: true)
        touch(["notes_png", "a.JPG", "b.tif"])
        let source = try DirectoryFrameSource(dirname: scratch.path, supportedImageFileTypes: listedTypes)
        XCTAssertEqual(source.filenames, ["a.JPG", "b.tif"].map { "\(scratch.path)/\($0)" })
    }

    func testDottedAndBareTypesMatchTheSame() throws {
        touch(["a.jpg", "b.JPG", "c.png", "d_jpg"])
        let dotted = try DirectoryFrameSource(dirname: scratch.path, supportedImageFileTypes: [".jpg"])
        let bare = try DirectoryFrameSource(dirname: scratch.path, supportedImageFileTypes: ["jpg"])
        XCTAssertEqual(dotted.filenames, bare.filenames)
        XCTAssertEqual(dotted.filenames.count, 2)
    }

    func testDotFilesAreNotFrames() throws {
        touch(["._A_0001.tif", ".hidden.jpg", "A_0001.tif"])
        let source = try DirectoryFrameSource(dirname: scratch.path, supportedImageFileTypes: listedTypes)
        XCTAssertEqual(source.filenames, ["\(scratch.path)/A_0001.tif"])
    }

    func testLowercaseListingIsUnchanged() throws {
        touch(["b_0002.tiff", "b_0010.tif", "b_0001.jpg", "b_0003.png", "notes.txt", "b_0004.jpeg"])
        let source = try DirectoryFrameSource(dirname: scratch.path, supportedImageFileTypes: listedTypes)
        XCTAssertEqual(source.filenames, ["b_0001.jpg", "b_0002.tiff", "b_0003.png", "b_0004.jpeg", "b_0010.tif"].map { "\(scratch.path)/\($0)" })
    }

    func testUnpaddedNumbersSortNumerically() throws {
        touch(["frame_10.tif", "frame_2.tif", "frame_11.tif", "frame_1.tif"])
        let source = try DirectoryFrameSource(dirname: scratch.path, supportedImageFileTypes: listedTypes)
        XCTAssertEqual(source.filenames, ["frame_1.tif", "frame_2.tif", "frame_10.tif", "frame_11.tif"].map { "\(scratch.path)/\($0)" })
    }

    func testPaddedNamesKeepTheirOrder() throws {
        let names = (80...98).map { "LRT_\(String(format: "%05d", $0)).tif" }
        touch(names.reversed())
        let source = try DirectoryFrameSource(dirname: scratch.path, supportedImageFileTypes: listedTypes)
        XCTAssertEqual(source.filenames, names.map { "\(scratch.path)/\($0)" })
    }

    func testADirectorySourceWaitReturnsAtOnceAndAnOutOfRangeFrameFails() async throws {
        XCTAssertTrue(FileManager.default.createFile(atPath: scratch.appendingPathComponent("image_0001.tiff").path, contents: Data([0])))
        let source = try DirectoryFrameSource(dirname: scratch.path, supportedImageFileTypes: [".tiff"])
        try await source.waitUntilAvailable(0)
        try source.waitUntilAvailableBlocking(0)
        do { try await source.waitUntilAvailable(5); XCTFail("should have thrown") } catch {}
        var first: FrameSourceEvent?
        for await event in source.events() { first = event; break }
        if case .snapshot(let available, let count, _)? = first {
            XCTAssertEqual(count, 1)
            XCTAssertEqual(available, IndexSet(integer: 0))
        } else {
            XCTFail("the first event is a snapshot")
        }
    }

    func testFrameNamesFollowTheCountAndKeepFourDigitsForShortVideos() {
        XCTAssertEqual(FrameNaming.digits(forFrameCount: 24), 4)
        XCTAssertEqual(FrameNaming.digits(forFrameCount: 9999), 4)
        XCTAssertEqual(FrameNaming.digits(forFrameCount: 10_000), 5)
        XCTAssertEqual(FrameNaming.digits(forFrameCount: 123_456), 6)
        XCTAssertEqual(FrameNaming.baseName(forFrame: 0, digits: 4), "image_0001")
        XCTAssertEqual(FrameNaming.baseName(forFrame: 9999, digits: 5), "image_10000")
        XCTAssertEqual(FrameNaming.fileName(forFrame: 41, digits: 4, fileExtension: "jpg"), "image_0042.jpg")
        XCTAssertEqual(FrameNaming.pattern(digits: 5, fileExtension: "tiff"), "image_%05d.tiff")
        // frame 10000 sorts after 2000 by index, which is what the source relies on instead of sorting names
        XCTAssertGreaterThan(FrameNaming.baseName(forFrame: 9999, digits: 5), FrameNaming.baseName(forFrame: 1999, digits: 5))
    }

    func testABookResumesItsWaitersAsFramesArriveAndFailsThemWhenTheCountSettles() throws {
        let book = FrameAvailabilityBook(frameCount: 10)
        let arrived = LockedBox<[Int]>([])
        let failed = LockedBox<[Int]>([])
        for index in [2, 8] {
            _ = book.addWaiter(index) { result in
                if case .success = result { arrived.withValue { $0.append(index) } } else { failed.withValue { $0.append(index) } }
            }
        }
        book.markAvailable(IndexSet(0...3), progress: FrameExtractionProgress(extracted: 4, total: 10, isComplete: false))
        XCTAssertEqual(arrived.get(), [2])
        XCTAssertTrue(book.isAvailable(3))
        XCTAssertFalse(book.isAvailable(4))
        book.settleCount(6)
        XCTAssertEqual(failed.get(), [8])
        XCTAssertEqual(book.frameCount, 6)
    }

    func testCancellingAWaiterRemovesItAndCallsBackWithCancellation() {
        let book = FrameAvailabilityBook(frameCount: 10)
        let outcome = LockedBox<String>("")
        let token = book.addWaiter(5) { result in
            if case .failure(let error) = result, error is CancellationError { outcome.set("cancelled") } else { outcome.set("other") }
        }
        token.cancel()
        XCTAssertEqual(outcome.get(), "cancelled")
        XCTAssertTrue(book.waitingFrames.isEmpty)
        book.markAvailable(IndexSet(integer: 5), progress: FrameExtractionProgress(extracted: 1, total: 10, isComplete: false))
        XCTAssertEqual(outcome.get(), "cancelled", "a cancelled waiter is not called a second time")
    }

    func testAFailedBookFailsEveryWaiterAndEveryLaterOne() {
        let book = FrameAvailabilityBook(frameCount: 10)
        let failures = LockedBox(0)
        _ = book.addWaiter(4) { if case .failure = $0 { failures.withValue { $0 += 1 } } }
        book.failEverything("ffmpeg died")
        XCTAssertEqual(failures.get(), 1)
        _ = book.addWaiter(6) { if case .failure = $0 { failures.withValue { $0 += 1 } } }
        XCTAssertEqual(failures.get(), 2)
        XCTAssertEqual(book.availability(6), .failed("ffmpeg died"))
    }

    func testTheAsyncWaitIsCancellableAndDoesNotLeaveAWaiterBehind() async {
        let book = FrameAvailabilityBook(frameCount: 10)
        let source = BookOnlySource(book: book)
        let task = Task { try await source.waitUntilAvailable(7) }
        while book.waitingFrames.isEmpty { try? await Task.sleep(nanoseconds: 2_000_000) }
        task.cancel()
        do { try await task.value; XCTFail("should have thrown") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertTrue(book.waitingFrames.isEmpty)
    }

    func testAfterAStopAMissingFrameFailsAtOnceAndAnAvailableOneSucceeds() {
        let book = FrameAvailabilityBook(frameCount: 10, available: IndexSet(integer: 2))
        book.cancelAll()
        let missing = LockedBox("")
        _ = book.addWaiter(5) { result in
            if case .failure(let error) = result, error is CancellationError { missing.set("cancelled") } else { missing.set("other") }
        }
        XCTAssertEqual(missing.get(), "cancelled")
        XCTAssertTrue(book.waitingFrames.isEmpty)
        let present = LockedBox(false)
        _ = book.addWaiter(2) { if case .success = $0 { present.set(true) } }
        XCTAssertTrue(present.get())
        XCTAssertEqual(book.availability(2), .available)
        XCTAssertEqual(book.availability(5), .failed(localized("ui.extraction_stopped")))
    }

    func testTheBlockingWaitReturnsAfterAStop() {
        let book = FrameAvailabilityBook(frameCount: 10)
        let source = BookOnlySource(book: book)
        let before = expectation(description: "a wait begun before the stop")
        DispatchQueue.global().async {
            do { try source.waitUntilAvailableBlocking(4); XCTFail("should have thrown") } catch { XCTAssertTrue(error is CancellationError) }
            before.fulfill()
        }
        while book.waitingFrames.isEmpty { usleep(1000) }
        book.cancelAll()
        let after = expectation(description: "a wait begun after the stop")
        DispatchQueue.global().async {
            do { try source.waitUntilAvailableBlocking(5); XCTFail("should have thrown") } catch { XCTAssertTrue(error is CancellationError) }
            after.fulfill()
        }
        wait(for: [before, after], timeout: 1)
    }

    func testASubscriberAfterAStopGetsAStreamThatEnds() {
        let book = FrameAvailabilityBook(frameCount: 10)
        book.cancelAll()
        let stream = book.events { FrameExtractionProgress(extracted: 0, total: 10, isComplete: false) }
        let ended = expectation(description: "the stream ends")
        let reading = Task {
            for await _ in stream {}
            if !Task.isCancelled { ended.fulfill() }
        }
        wait(for: [ended], timeout: 1)
        reading.cancel()
    }

    func testManyWaitsRacingOneStopAllFinish() {
        for _ in 0..<50 {
            let book = FrameAvailabilityBook(frameCount: 64)
            let finished = expectation(description: "every wait finishes, once")
            finished.expectedFulfillmentCount = 65
            finished.assertForOverFulfill = true
            DispatchQueue.global().async {
                DispatchQueue.concurrentPerform(iterations: 65) { i in
                    if i == 32 {
                        book.cancelAll()
                        finished.fulfill()
                    } else {
                        _ = book.addWaiter(i < 32 ? i : i - 1) { _ in finished.fulfill() }
                    }
                }
            }
            guard XCTWaiter().wait(for: [finished], timeout: 5) == .completed else { return XCTFail("a wait was left behind") }
            XCTAssertTrue(book.waitingFrames.isEmpty)
        }
    }

    func testTheLoaderDoesNotReadAFrameThatWillNotCome() throws {
        let book = FrameAvailabilityBook(frameCount: 10)
        let source = BookOnlySource(book: book)
        let store = DecodedFrameStore()
        let decodes = LockedBox(0)
        store.decoder = { _ in decodes.withValue { $0 += 1 }; return nil }
        store.register(source: source, folder: "/x")
        book.cancelAll()
        let path = source.path(forFrame: 3)
        let loaded = expectation(description: "the load returns")
        DispatchQueue.global().async {
            XCTAssertNil(store.load(path))
            loaded.fulfill()
        }
        wait(for: [loaded], timeout: 1)
        XCTAssertEqual(decodes.get(), 0)
    }
}

/// The part of a source the async wait needs, over a bare book.
private final class BookOnlySource: FrameSource, @unchecked Sendable {
    let book: FrameAvailabilityBook
    init(book: FrameAvailabilityBook) { self.book = book }
    var frameCount: Int { book.frameCount }
    func path(forFrame index: Int) -> String { "/x/\(FrameNaming.baseName(forFrame: index, digits: 4)).tif" }
    func isAvailable(_ index: Int) -> Bool { book.isAvailable(index) }
    func availability(_ index: Int) -> FrameAvailability { book.availability(index) }
    var availableFrames: IndexSet { book.availableSet }
    func whenAvailable(_ index: Int, _ callback: @escaping @Sendable (Result<Void, Error>) -> Void) -> FrameWaitToken {
        book.addWaiter(index, callback)
    }
    func prioritize(_ indices: [Int], reason: FramePriorityReason) {}
    func events() -> AsyncStream<FrameSourceEvent> { AsyncStream { $0.finish() } }
    var progress: FrameExtractionProgress { FrameExtractionProgress(extracted: 0, total: 0, isComplete: false) }
    func estimatedSecondsUntilAvailable(_ index: Int) -> Double? { nil }
    var sweepHead: Int? { nil }
    func stop() {}
}
