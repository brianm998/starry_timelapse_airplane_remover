import XCTest
import StarCore
import logging
@testable import star

/// The disk warning before a video is extracted, the last line of a successful run, and output to a pipe.
final class CliOutputTests: XCTestCase {

    // MARK: - Disk space before extraction

    /// 3000 4K frames of 16 bit tiff, about 150GB.
    private let probe = VideoProbe(width: 3840, height: 2160, frameCount: 3000)
    private let video = NSTemporaryDirectory() + "CliOutputTests-\(UUID().uuidString).mov"

    func testTooLittleSpaceGivesOneWarning() throws {
        let warning = try XCTUnwrap(videoExtractionDiskWarning(
            probe: probe, format: .tiff16, videoPath: video, availableBytes: { _ in 10_000_000_000 }))
        XCTAssertEqual(warning.components(separatedBy: "⚠️").count, 2)
        XCTAssertFalse(warning.contains("\n"))
        XCTAssertTrue(warning.contains(UInt64(10_000_000_000).humanReadableBytes), warning)
    }

    func testEnoughSpaceGivesNoWarning() {
        XCTAssertNil(videoExtractionDiskWarning(
            probe: probe, format: .tiff16, videoPath: video, availableBytes: { _ in 1_000_000_000_000 }))
    }

    func testAnUnknownSizeOrFreeSpaceGivesNoWarning() {
        XCTAssertNil(videoExtractionDiskWarning(
            probe: nil, format: .tiff16, videoPath: video, availableBytes: { _ in 0 }))
        XCTAssertNil(videoExtractionDiskWarning(
            probe: probe, format: .tiff16, videoPath: video, availableBytes: { _ in nil }))
    }

    func testTheWarningComesBeforeEitherExtraction() throws {
        let source = try starCliSource()
        let warning = try offset(of: "if let warning = videoExtractionDiskWarning(", in: source)
        XCTAssertLessThan(warning, try offset(of: "try await startVideoExtraction(", in: source))
        XCTAssertLessThan(warning, try offset(of: "try await decodeVideo(", in: source))
    }

    // MARK: - Plain output

    private final class Sink: @unchecked Sendable {
        private let lock = NSLock()
        private var text = ""
        func write(_ s: String) { lock.lock(); text += s; lock.unlock() }
        var all: String { lock.lock(); defer { lock.unlock() }; return text }
    }

    func testPlainOutputHasNoEscapeCodesAndPrintsAtAModestRate() async {
        let sink = Sink()
        let log = UpdatableLog(redrawInterval: 100, plain: true, output: { sink.write($0) })
        for step in 0..<50 {
            await log.log(name: "progress", message: "  " + progressBar(length: 4, progress: 0.5) + " step \(step)", value: 1)
        }
        await log.flush()
        await log.finish(name: "star", message: "done, output in /x")

        XCTAssertFalse(sink.all.contains("\u{1b}"), sink.all)
        let lines = sink.all.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines, ["[**--] step 0", "[**--] step 49", "done, output in /x"])
    }

    func testNothingLoggedLaterTakesTheLastLine() async {
        let sink = Sink()
        let log = UpdatableLog(redrawInterval: 0, plain: true, output: { sink.write($0) })
        await log.log(name: "star", message: "processing", value: -1)
        await log.finish(name: "star", message: "done, output in /x")
        await log.logEvent(name: "late", message: "a late error", value: 5)
        await log.log(name: "star", message: "processing", value: -1)
        await log.flush()

        XCTAssertTrue(sink.all.contains("a late error"))
        XCTAssertTrue(sink.all.hasSuffix("done, output in /x\n"), sink.all)
    }

    func testTheSuccessLineNamesWhereTheOutputIs() {
        XCTAssertTrue(runSuccessMessage(outputFolder: "/out/seq", removedFrames: false, videoPath: nil).contains("/out/seq"))
        let removed = runSuccessMessage(outputFolder: "/out/seq", removedFrames: true, videoPath: "/out/seq.mov")
        XCTAssertTrue(removed.contains("/out/seq.mov"), removed)
    }
}

#if canImport(Darwin) || canImport(Glibc)
extension CliOutputTests {
    /// The built binary with its output in a pipe, on a few generated frames.
    func testARunIntoAPipeHasNoEscapeCodesAndEndsWithTheOutputFolder() throws {
        try XCTSkipUnless(ToolPaths.isAvailable, "ffmpeg unavailable")
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("CliOutputTests-\(UUID().uuidString)")
        let sequence = root.appendingPathComponent("frames")
        try fm.createDirectory(at: sequence, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let make = Process()
        make.executableURL = URL(fileURLWithPath: ToolPaths.ffmpeg)
        make.arguments = ["-v", "error", "-f", "lavfi", "-i", "testsrc=size=640x480:rate=10",
                          "-frames:v", "3", "-pix_fmt", "rgb48le", sequence.appendingPathComponent("f_%04d.tif").path]
        try make.run()
        make.waitUntilExit()
        XCTAssertEqual(make.terminationStatus, 0)

        #if os(macOS)
        let products = Bundle(for: CliOutputTests.self).bundleURL.deletingLastPathComponent()
        #else
        let products = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        #endif
        let process = Process()
        process.executableURL = products.appendingPathComponent("star")
        process.arguments = ["--language", "en", "--no-use-gpu", "--no-horizon", "--last-frame", "1", sequence.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()

        XCTAssertEqual(process.terminationStatus, 0, output)
        XCTAssertFalse(output.contains("\u{1b}"), output)
        let last = try XCTUnwrap(output.split(separator: "\n").last.map(String.init))
        XCTAssertTrue(last.contains("output sequence is in"), output)
        XCTAssertTrue(last.contains(root.lastPathComponent), output)
        // --last-frame 1 of 3 frames stopped short, which is said above the last line
        XCTAssertTrue(output.contains("Working files were kept"), output)
    }
}
#endif
