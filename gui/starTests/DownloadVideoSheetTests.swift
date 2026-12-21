import XCTest
import StarCore
@testable import Star

/// The "Load Video from URL…" sheet's rules, with the download stubbed so no network is used.
@MainActor
final class DownloadVideoSheetTests: XCTestCase {

    private func model(folder: String = "/tmp/videos",
                       downloader: @escaping VideoDownloader,
                       onFinished: @escaping (String) -> Void = { _ in }) -> DownloadVideoModel {
        DownloadVideoModel(folder: folder, downloader: downloader, onFinished: onFinished)
    }

    func testDownloadIsDisabledUntilThereIsALinkAndAFolder() {
        let m = model(folder: "", downloader: { _, _, _ in "" })
        XCTAssertFalse(m.canDownload)
        m.url = "https://example.com/sky.mp4"
        XCTAssertFalse(m.canDownload, "no folder")
        m.folder = "/tmp/videos"
        XCTAssertTrue(m.canDownload)
        m.url = "sky.mp4"
        XCTAssertFalse(m.canDownload, "not a link")
        m.url = "HTTPS://example.com/sky.mp4"
        XCTAssertTrue(m.canDownload)
    }

    func testRefusalShowsInlineAndKeepsTheSheetOpen() async {
        var finished: String? = nil
        let m = model(downloader: { text, _, _ in
            _ = try VideoDownloadPolicy.check(text).get()   // the real policy refuses a YouTube link
            return "/tmp/videos/never.mp4"
        }, onFinished: { finished = $0 })
        m.url = "https://youtu.be/abc"
        m.start()
        await m.task?.value
        XCTAssertEqual(m.errorMessage, VideoDownloadRefusal.youTube.errorDescription)
        XCTAssertNil(finished)
        XCTAssertFalse(m.isDownloading)
        XCTAssertTrue(m.canDownload, "the link can be fixed and tried again")
    }

    func testSuccessHandsOffToImport() async {
        var finished: String? = nil
        let m = model(downloader: { _, _, progress in
            progress(10, 100)
            return "/tmp/videos/sky.mp4"
        }, onFinished: { finished = $0 })
        m.url = "https://example.com/sky.mp4"
        m.start()
        await m.task?.value
        XCTAssertEqual(finished, "/tmp/videos/sky.mp4")
        XCTAssertNil(m.errorMessage)
        XCTAssertFalse(m.isDownloading)
    }

    func testCancel() async {
        let stopped = expectation(description: "the download saw its cancellation")
        let m = model(downloader: { _, _, _ in
            do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { stopped.fulfill(); throw error }
            return "/tmp/videos/never.mp4"
        }, onFinished: { _ in XCTFail("a cancelled download finishes nothing") })
        m.url = "https://example.com/sky.mp4"
        m.start()
        XCTAssertTrue(m.isDownloading)
        m.cancel()
        await fulfillment(of: [stopped], timeout: 5)
        await m.task?.value
        XCTAssertFalse(m.isDownloading)
        XCTAssertNil(m.errorMessage)
    }
}
