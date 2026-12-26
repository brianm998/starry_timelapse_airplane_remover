#if !os(Windows)
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// An `ffmpeg` and an `ffprobe` that are shell scripts, for a test of what star does around an extraction: nothing is encoded or
/// decoded, and the extraction is still running for as long as the test wants it to be.
///
/// The video is a text file the fake ffprobe calls `frames` frames of ProRes (so any frame can be jumped to).  A sweep (no
/// `-frames:v`) writes its first frame and then never ends; a jump writes the frames it was asked for and exits.  Anything that is
/// not an extraction goes to the shipped ffmpeg where there is one: StarCore remembers what it says it can encode for the life of
/// the process.
struct StubVideoTools {

    /// Where the two scripts are, for `ToolPaths.directoryOverrideVariable`.
    let directory: URL
    let video: String
    private let pidFile: String
    private let releaseFile: String

    /// With `holdingUntilReleased`, a sweep waits after its first frame for `release()` and then writes three more, a moment apart.
    init(in scratch: URL, frames: Int = 5, holdingUntilReleased: Bool = false) throws {
        directory = scratch.appendingPathComponent("tools")
        video = scratch.appendingPathComponent("clip.mov").path
        pidFile = scratch.appendingPathComponent("pids").path
        releaseFile = scratch.appendingPathComponent("release").path
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let frame = scratch.appendingPathComponent("frame.tiff")
        try Self.tiff(width: 8, height: 8).write(to: frame)
        try Data("not really a video".utf8).write(to: URL(fileURLWithPath: video))
        let times = scratch.appendingPathComponent("times")
        try (0..<frames).map { String(format: "%.2f\n", Double($0) * 0.04) }.joined()
          .write(to: times, atomically: true, encoding: .utf8)

        let shipped = URL(fileURLWithPath: #filePath)
          .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
          .appendingPathComponent("external_binaries/bin/ffmpeg").path
        let held = """
          while [ ! -e '\(releaseFile)' ] && [ -d "$folder" ]; do sleep 0.05; done
          for n in 1 2 3; do
              emit $((start + n)) $((n + 1))
              sleep 0.3
          done
          """
        try write("ffmpeg", """
          start=
          limit=
          previous=
          for argument in "$@"; do
              [ "$previous" = "-start_number" ] && start=$argument
              [ "$previous" = "-frames:v" ] && limit=$argument
              previous=$argument
          done
          if [ -z "$start" ]; then
              [ -x '\(shipped)' ] && exec '\(shipped)' "$@"
              exit 1
          fi
          echo $$ >> '\(pidFile)'
          folder=$(dirname "$previous")
          pattern=$(basename "$previous")
          emit() {
              name=$(printf "$pattern" "$1")
              cp '\(frame.path)' "$folder/$name.part" && mv "$folder/$name.part" "$folder/$name"
              echo "frame=    $2" >&2
          }
          if [ -n "$limit" ]; then
              n=0
              while [ $n -lt $limit ]; do
                  emit $((start + n)) $((n + 1))
                  n=$((n + 1))
              done
              exit 0
          fi
          emit $start 1
          \(holdingUntilReleased ? held : "")
          exec sleep 600
          """)
        try write("ffprobe", """
          case "$*" in
              *stream=width*)     printf 'width=8\\nheight=8\\nnb_frames=\(frames)\\ncodec_name=prores\\n' ;;
              *packet=flags*)     printf 'K_\\nK_\\n' ;;
              *packet=pts_time*)  cat '\(times.path)' ;;
              *r_frame_rate*)     echo 24/1 ;;
              *stream=codec_name*) echo prores ;;
              *stream=pix_fmt*)   echo yuv422p10le ;;
          esac
          """)
    }

    private func write(_ name: String, _ body: String) throws {
        let path = directory.appendingPathComponent(name).path
        try "#!/bin/sh\n\(body)\n".write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    }

    /// Lets a sweep made with `holdingUntilReleased` carry on.
    func release() throws { try Data().write(to: URL(fileURLWithPath: releaseFile)) }

    /// The process of every extraction started so far (a sweep's `exec sleep` keeps the script's pid).
    func ffmpegPids() -> [pid_t] {
        let text = (try? String(contentsOfFile: pidFile, encoding: .utf8)) ?? ""
        return text.split(whereSeparator: \.isNewline).compactMap { pid_t($0) }
    }

    func runningPids() -> [pid_t] { ffmpegPids().filter { kill($0, 0) == 0 } }

    func forgetPids() { try? FileManager.default.removeItem(atPath: pidFile) }

    func killAll() { for pid in ffmpegPids() { kill(pid, SIGKILL) } }

    /// An uncompressed, black, 16 bit RGB tiff.
    private static func tiff(width: Int, height: Int) -> Data {
        var data = Data()
        func u16(_ value: Int) { data.append(contentsOf: [UInt8(value & 0xff), UInt8(value >> 8 & 0xff)]) }
        func u32(_ value: Int) { u16(value & 0xffff); u16(value >> 16) }
        let entries = 9
        let bitsOffset = 8 + 2 + entries * 12 + 4
        let pixelsOffset = bitsOffset + 6
        let bytes = width * height * 6
        data.append(contentsOf: Array("II".utf8)); u16(42); u32(8)
        u16(entries)
        for (tag, type, count, value) in [(256, 3, 1, width), (257, 3, 1, height), (258, 3, 3, bitsOffset), (259, 3, 1, 1),
                                          (262, 3, 1, 2), (273, 4, 1, pixelsOffset), (277, 3, 1, 3), (278, 3, 1, height),
                                          (279, 4, 1, bytes)] {
            u16(tag); u16(type); u32(count); u32(value)
        }
        u32(0)
        u16(16); u16(16); u16(16)
        data.append(Data(count: bytes))
        return data
    }
}
#endif
