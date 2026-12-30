import XCTest
import Foundation
import StarCore
import StarCppBridge
import StarDaemonMessages
import SwiftProtobuf
@testable import StardLib

/// `Export.Video` of a frame edited moments before: an edit waits in the save queue before the frame's image is
/// rewritten, so the export writes the frames first and never encodes around one that is not written (#4533).
/// The session runs in this process so that what a save does can be stood in for.
final class ExportWaitsForSavesTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ExportWaitsForSaves-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    /// Lets a stubbed save that never ends be ended when its test is over.
    private actor Gate {
        var open = false
        var writes = 0
        func release() { open = true }
        func wrote() { writes += 1 }
        func hold() async {
            while !open { try? await Task.sleep(nanoseconds: 20_000_000) }
        }
    }

    private struct Fixture {
        let session: Session
        let sessions: SessionManager
        let frame: FrameAirplaneRemover
        let video: String
    }

    /// Three frames of which none has a finished image yet, and the middle one edited.
    private func makeFixture() async throws -> Fixture {
        let dir = scratch.appendingPathComponent("seq")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let width = 64, height = 64
        for n in 0..<3 {
            let data = UnsafeMutablePointer<UInt8>.allocate(capacity: width * height * 3)
            for i in 0..<(width * height * 3) { data[i] = UInt8((i * 7 + n) % 256) }
            let mat = MatWrapper(width: width, height: height,
                                 cvType: MatWrapper.cvType(forBitsPerComponent: 8, componentsPerPixel: 3),
                                 bytesPerRow: width * 3, data: UnsafeMutableRawPointer(data), takeOwnership: true)
            mat.write(to: dir.appendingPathComponent("frame\(n).tif").path)
        }
        let sequence = try ImageSequence(dirname: dir.path, supportedImageFileTypes: [".tif", ".tiff"])
        let info = try await sequence.getImageInfo()
        let sessionDir = scratch.appendingPathComponent("session").path
        try FileManager.default.createDirectory(atPath: sessionDir, withIntermediateDirectories: true)
        var config = Config()
        config.outputPath = scratch.appendingPathComponent("output").path
        config.tempOutputPath = scratch.appendingPathComponent("temp").path
        config.imageSequencePath = scratch.path
        config.imageSequenceDirname = "seq"
        config.useGPUForMerge = false
        let finalConfig = config
        let configManager = await MainActor.run {
            ConfigManager(configFilename: "\(sessionDir)/config.json", config: finalConfig)
        }
        let session = Session(sessionID: "s", scratchSessionDir: sessionDir,
                              configJsonPath: "\(sessionDir)/config.json",
                              configManager: configManager, imageSequence: sequence, imageInfo: info)
        try await session.buildFrameGraph()
        let sessions = SessionManager(scratchRoot: scratch.path)
        await sessions.add(session: session)
        let found = await session.frame(at: 1)
        let frame = try XCTUnwrap(found)
        return Fixture(session: session, sessions: sessions, frame: frame,
                       video: scratch.appendingPathComponent("out.mp4").path)
    }

    /// What a save writes: each frame's finished image, under the name the export looks for.
    private static func writeAllImages(rendered: String, from source: String) throws {
        try FileManager.default.createDirectory(atPath: rendered, withIntermediateDirectories: true)
        for n in 0..<3 {
            let target = "\(rendered)/frame\(n).tif"
            try? FileManager.default.removeItem(atPath: target)
            try FileManager.default.copyItem(atPath: "\(source)/frame\(n).tif", toPath: target)
        }
    }

    private func writeAllImages(_ fixture: Fixture) async throws {
        try Self.writeAllImages(rendered: await fixture.session.config().outputSequenceDirname, from: "\(scratch.path)/seq")
    }

    /// An edit as a client's request makes it, returned once it waits for its save timer (ten seconds from now).
    private func edit(_ fixture: Fixture) async throws {
        await fixture.frame.markAsChanged()
        await fixture.session.frameEdited(fixture.frame)
        for _ in 0..<600 where await fixture.frame.savingState() != .inPurgatory {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let saving = await fixture.frame.savingState()
        XCTAssertEqual(saving, .inPurgatory)
    }

    private static func export(_ fixture: Fixture, over transport: StdioTransport) async throws {
        var request = Star_V1_ExportVideoRequest()
        request.sessionID = "s"
        request.outputVideoPath = fixture.video
        request.settings.frameRate = 24
        request.settings.codec = "h264"
        request.settings.encoder = "libx264"
        request.settings.pixelFormat = "yuv420p"
        request.settings.muxer = "mp4"
        await ExportHandlers.video(id: 1, payload: try request.serializedData(), transport: transport,
                                   sessions: fixture.sessions)
    }

    private func drain(_ transport: StdioTransport) async -> [Star_V1_Envelope] {
        var found: [Star_V1_Envelope] = []
        for _ in 0..<(await transport.queuedCount) {
            if let envelope = await transport.firstQueuedEnvelope() { found.append(envelope) }
        }
        return found
    }

    private func savingEvents(_ envelopes: [Star_V1_Envelope]) throws -> [Star_V1_IoProgress] {
        try envelopes.filter { $0.kind == .streamItem }.compactMap { envelope in
            guard case .ioProgress(let io)? = try Star_V1_ProgressEvent(serializedBytes: envelope.payload).kind,
                  io.savingEdits > 0 else { return nil }
            return io
        }
    }

    private func failure(_ envelopes: [Star_V1_Envelope]) -> Star_V1_Envelope? {
        envelopes.first { $0.kind == .error }
    }

    // MARK: - A1

    func testAFrameEditedJustBeforeAnExportIsWrittenBeforeTheFramesAreListed() async throws {
        let fixture = try await makeFixture()
        let gate = Gate()
        let rendered = await fixture.session.config().outputSequenceDirname
        let source = "\(scratch.path)/seq"
        await fixture.session.replaceFrameWrites(stallTimeout: 60) { frame in
            await gate.wrote()
            try Self.writeAllImages(rendered: rendered, from: source)
            await frame.set(state: .complete)
        }
        try await edit(fixture)
        let transport = StdioTransport()

        try await Self.export(fixture, over: transport)

        let writes = await gate.writes
        XCTAssertEqual(writes, 1, "the edited frame was not saved before the export ran")
        let envelopes = await drain(transport)
        XCTAssertEqual(try savingEvents(envelopes).first?.savingEdits, 1, "the client is told what it waits for")
        // With no image when the frames were listed, the export fails for want of frames.  (ffmpeg may not be built.)
        XCTAssertNotEqual(failure(envelopes)?.error, localized("ui.render_video_no_frames"))
        await fixture.session.close()
    }

    /// #4561: with no frames written the client is told so in its own language, not in the daemon's English.
    func testAnExportWithNoFramesIsRefusedInTheChosenLanguage() async throws {
        let before = StarLocalization.shared.languageOverride
        StarLocalization.shared.languageOverride = "de"
        defer { StarLocalization.shared.languageOverride = before }
        let fixture = try await makeFixture()
        let transport = StdioTransport()

        try await Self.export(fixture, over: transport)

        let envelopes = await drain(transport)
        XCTAssertEqual(failure(envelopes)?.error, localized("ui.render_video_no_frames"))
        XCTAssertFalse(failure(envelopes)?.error.contains("export") ?? true, "\(failure(envelopes)?.error ?? "")")
        await fixture.session.close()
    }

    // MARK: - A3

    func testAFrameWhoseSaveNeverEndsFailsTheExportAndWritesNoVideo() async throws {
        let fixture = try await makeFixture()
        try await writeAllImages(fixture)
        let gate = Gate()
        await fixture.session.replaceFrameWrites(stallTimeout: 1) { _ in await gate.hold() }
        try await edit(fixture)
        let transport = StdioTransport()

        try await Self.export(fixture, over: transport)

        let envelopes = await drain(transport)
        XCTAssertEqual(failure(envelopes)?.error, localized("ui.render_video_edits_not_saved", 1))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.video))
        await gate.release()
        await fixture.session.close()
    }

    func testAFrameWhoseSaveFailsFailsTheExport() async throws {
        let fixture = try await makeFixture()
        try await writeAllImages(fixture)
        await fixture.session.replaceFrameWrites(stallTimeout: 60) { frame in
            await frame.set(state: .writingOutputFile)
            throw "the disk is full"
        }
        try await edit(fixture)
        let transport = StdioTransport()

        try await Self.export(fixture, over: transport)

        let envelopes = await drain(transport)
        XCTAssertEqual(failure(envelopes)?.error, localized("ui.render_video_edits_not_saved", 1))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.video))
        await fixture.session.close()
    }

    // MARK: - A4

    func testCancellingTheExportEndsTheWait() async throws {
        let fixture = try await makeFixture()
        try await writeAllImages(fixture)
        let gate = Gate()
        await fixture.session.replaceFrameWrites(stallTimeout: 600) { _ in await gate.hold() }
        try await edit(fixture)
        let transport = StdioTransport()

        let ended = expectation(description: "the export ended")
        let export = Task {
            try await Self.export(fixture, over: transport)
            ended.fulfill()
        }
        for _ in 0..<600 where await transport.queuedCount == 0 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        export.cancel()
        await fulfillment(of: [ended], timeout: 30)

        let envelopes = await drain(transport)
        XCTAssertEqual(failure(envelopes)?.errorCode, 499, "\(failure(envelopes)?.error ?? "no error")")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.video))
        await gate.release()
        await fixture.session.close()
    }
}
