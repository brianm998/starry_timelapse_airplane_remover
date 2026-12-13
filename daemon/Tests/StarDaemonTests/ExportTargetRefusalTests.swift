import XCTest
import Foundation
import StarCore
import StarDaemonMessages

/// `Export.Video` always runs ffmpeg with `-y`, and ffmpeg's own "output same as input" check never
/// sees the frames (they are read through a concat list), so a request whose `output_video_path`
/// names one of the sequence's files used to overwrite it.  The handler refuses such a target
/// before anything is written.
final class ExportTargetRefusalTests: ExportEndToEndTestCase {

    private let frameCount = 3

    /// A small image sequence folder, and its output frames as a finished render leaves them.
    private func makeSequence() throws -> (dir: String, inputFrame: String) {
        let dir = "\(scratch)/seq"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try run("ffmpeg", ["-hide_banner", "-nostdin", "-loglevel", "error", "-y",
                           "-f", "lavfi", "-i", "testsrc2=size=160x90:rate=24",
                           "-frames:v", "\(frameCount)", "\(dir)/image_%04d.tiff"])
        return (dir, "\(dir)/image_0001.tiff")
    }

    private func writeOutputFrames(of info: Star_V1_SessionInfo, from dir: String) throws -> String {
        let rendered = try config(of: info).outputSequenceDirname
        try FileManager.default.createDirectory(atPath: rendered, withIntermediateDirectories: true)
        for number in 1...frameCount {
            let name = String(format: "image_%04d.tiff", number)
            try FileManager.default.copyItem(atPath: "\(dir)/\(name)", toPath: "\(rendered)/\(name)")
        }
        return "\(rendered)/image_0001.tiff"
    }

    func testATargetThatIsAnInputOrOutputFrameIsRefusedAndTheFileIsUntouched() async throws {
        let (dir, inputFrame) = try makeSequence()
        let daemon = try launchDaemon()
        let info = try await openSequence(daemon, dir)
        let outputFrame = try writeOutputFrames(of: info, from: dir)

        for target in [inputFrame, outputFrame] {
            let before = try Data(contentsOf: URL(fileURLWithPath: target))
            let result = try await export(daemon, session: info, to: target,
                                          with: settings(codec: proresInMov.codec, encoder: proresInMov.encoder,
                                                         pixelFormat: proresInMov.pixelFormat, muxer: proresInMov.muxer),
                                          expectingFailure: true)
            let failure = try XCTUnwrap(result.failure, "exporting over \(target) should have been refused")
            XCTAssertTrue(failure.message.contains(target), failure.message)
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: target)), before)
        }
    }

    func testAnUnrelatedTargetStillExports() async throws {
        let (dir, _) = try makeSequence()
        let daemon = try launchDaemon()
        let info = try await openSequence(daemon, dir)
        _ = try writeOutputFrames(of: info, from: dir)

        let target = "\(scratch)/unrelated.mov"
        let result = try await export(daemon, session: info, to: target,
                                      with: settings(codec: proresInMov.codec, encoder: proresInMov.encoder,
                                                     pixelFormat: proresInMov.pixelFormat, muxer: proresInMov.muxer))
        XCTAssertNil(result.failure)
        XCTAssertTrue(FileManager.default.fileExists(atPath: target))
    }
}
