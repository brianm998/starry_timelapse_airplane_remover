import Foundation

/// What the frames of an imported video are written as.
///
/// A video comes in as one image file per frame (see `decodeVideo`).  16 bit tiff is the default: it
/// is lossless and holds everything the decoder produces, but a frame of it is 6 bytes a pixel.
/// 8 bit tiff halves that, and jpeg takes a small fraction of it for a loss of quality that is
/// chosen with `jpegQuality`.
public struct FrameDecodeFormat: Sendable, Equatable, Codable {

    /// How the tiff frames are compressed.  Both are lossless and decode to identical pixels.
    public enum TIFFCompression: String, Sendable, Codable, CaseIterable {
        /// Read about 1.5 to 2 times as fast while star processes the frames (`MatWrapper` has a fast path for it).  On a noisy night sky it
        /// is also no bigger than PackBits (measured: PackBits is 0.8% larger); PackBits only wins where there are large flat areas, such
        /// as a black ground, where it takes about half the space (see `TiffCompressionMeasurement`).
        case none
        /// What ffmpeg's tiff encoder does by default, and what every import before the choice existed wrote.
        case packBits
    }

    public enum Kind: String, Sendable, Codable, CaseIterable {
        case tiff16
        case tiff8
        case jpeg

        /// The extension the decoded frames get.
        public var fileExtension: String { self == .jpeg ? "jpg" : "tiff" }
    }

    public static let defaultJPEGQuality = 80
    public static let jpegQualityRange = 1...100

    public var kind: Kind
    /// 1 (smallest) ... 100 (best).  Only jpeg looks at it.
    public var jpegQuality: Int
    /// Only the tiff kinds look at it, as only jpeg looks at `jpegQuality`.
    public var tiffCompression: TIFFCompression

    public static let defaultTIFFCompression = TIFFCompression.packBits

    public init(kind: Kind = .tiff16,
                jpegQuality: Int = FrameDecodeFormat.defaultJPEGQuality,
                tiffCompression: TIFFCompression = FrameDecodeFormat.defaultTIFFCompression) {
        self.kind = kind
        self.jpegQuality = min(max(jpegQuality, Self.jpegQualityRange.lowerBound), Self.jpegQualityRange.upperBound)
        self.tiffCompression = tiffCompression
    }

    private enum CodingKeys: String, CodingKey { case kind, jpegQuality, tiffCompression }

    /// A value stored before the compression was a choice has no `tiffCompression`: it keeps meaning what it always did.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(kind: try container.decode(Kind.self, forKey: .kind),
                  jpegQuality: try container.decodeIfPresent(Int.self, forKey: .jpegQuality) ?? Self.defaultJPEGQuality,
                  tiffCompression: try container.decodeIfPresent(TIFFCompression.self, forKey: .tiffCompression)
                    ?? Self.defaultTIFFCompression)
    }

    /// 16 bit tiff, what star has always written.
    public static let tiff16 = FrameDecodeFormat(kind: .tiff16)
    public static let tiff8 = FrameDecodeFormat(kind: .tiff8)
    /// jpeg at the default quality.
    public static let jpeg = FrameDecodeFormat(kind: .jpeg)

    public var fileExtension: String { kind.fileExtension }

    /// Whether frames extracted in `other` are the frames this format asks for: the same kind, and the setting that kind looks at
    /// (jpeg quality, or tiff compression) the same.
    public func producesSameFrames(as other: FrameDecodeFormat) -> Bool {
        guard kind == other.kind else { return false }
        switch kind {
        case .jpeg: return jpegQuality == other.jpegQuality
        case .tiff16, .tiff8: return tiffCompression == other.tiffCompression
        }
    }

    /// For a log line: `tiff16 (packBits)`, `jpeg (quality 80)`.
    public var description: String {
        switch kind {
        case .jpeg: return "jpeg (quality \(jpegQuality))"
        case .tiff16, .tiff8: return "\(kind.rawValue) (\(tiffCompression.rawValue))"
        }
    }

    /// ffmpeg's name for the quality: its jpeg encoder takes `-q:v` from 2 (best) to 31 (worst).
    var ffmpegQualityScale: Int {
        let fraction = Double(jpegQuality) / 100
        return Int((31 - fraction * 29).rounded())
    }

    /// `path` as the folder part of an image2 output pattern: ffmpeg expands `%` in the whole pattern (`%%` is a literal `%`, any
    /// other `%x` is an error), so every `%` of the folder is doubled and only the frame-number placeholder stays live.
    static func image2Escaped(_ path: String) -> String {
        path.replacingOccurrences(of: "%", with: "%%")
    }

    /// The ffmpeg arguments that turn the decoded video into this format, ending in the output pattern
    /// inside `folder`, and not including the input.
    func ffmpegOutputArguments(in folder: String, digits: Int = 4) -> [String] {
        let pattern = "\(Self.image2Escaped(folder))/\(FrameNaming.pattern(digits: digits, fileExtension: fileExtension))"
        // Said both ways: ffmpeg's own default is packbits, and a default can change.
        let compression = ["-compression_algo", tiffCompression == .none ? "raw" : "packbits"]
        switch kind {
        case .tiff16: return ["-pix_fmt", "rgb48le"] + compression + [pattern]
        case .tiff8:  return ["-pix_fmt", "rgb24"] + compression + [pattern]
        // yuvj444p: full range, and chroma is not subsampled, which would smear the colour of a star.
        case .jpeg:   return ["-pix_fmt", "yuvj444p", "-q:v", "\(ffmpegQualityScale)", pattern]
        }
    }

    // MARK: disk usage

    /// Roughly how many bytes one pixel of a frame takes on disk.
    ///
    /// Uncompressed tiffs are exact (6 and 3 bytes a pixel, plus a header).  PackBits barely compresses a noisy sky
    /// (measured 3.03 and 5.9 bytes a pixel), and the estimate keeps the values that lean high.  Jpeg depends on what is in the frame, so this is a measurement of night sky
    /// frames at each quality, with half as much again on top so that the estimate errs towards
    /// more space than is needed.
    public var estimatedBytesPerPixel: Double {
        switch kind {
        case .tiff16: return tiffCompression == .none ? 6.0 : 6.1
        case .tiff8:  return tiffCompression == .none ? 3.0 : 3.1
        case .jpeg:   return Self.jpegBytesPerPixel(quality: jpegQuality) * 1.5
        }
    }

    /// bytes per pixel measured for ffmpeg jpeg (4:4:4) of 4240x2832 night sky frames, by quality.
    private static let jpegMeasured: [(quality: Double, bytesPerPixel: Double)] = [
        (1, 0.0315), (10, 0.0327), (30, 0.0361), (50, 0.0422), (60, 0.0452), (70, 0.0518),
        (80, 0.0627), (85, 0.0774), (90, 0.0888), (95, 0.1215), (100, 0.1529),
    ]

    static func jpegBytesPerPixel(quality: Int) -> Double {
        let q = Double(quality)
        let table = jpegMeasured
        if q <= table[0].quality { return table[0].bytesPerPixel }
        for (low, high) in zip(table, table.dropFirst()) where q <= high.quality {
            let t = (q - low.quality) / (high.quality - low.quality)
            return low.bytesPerPixel + t * (high.bytesPerPixel - low.bytesPerPixel)
        }
        return table[table.count - 1].bytesPerPixel
    }

    /// The disk space the frames of a video of this size will take, or nil when either is not known.
    public func estimatedBytes(width: Int, height: Int, frameCount: Int) -> Int64? {
        guard width > 0, height > 0, frameCount > 0 else { return nil }
        return Int64((Double(width) * Double(height) * Double(frameCount) * estimatedBytesPerPixel).rounded())
    }
}

/// What can be learned about a video quickly, without decoding it: enough to say how much disk its
/// frames will need.
public struct VideoProbe: Sendable, Equatable {
    public let width: Int
    public let height: Int
    /// The frames in the video, or nil if the file does not say and has no duration to work it out from.
    public let frameCount: Int?
    /// Whether `frameCount` is the header's own count (true) or an estimate from the duration and the rate (false).
    public let frameCountIsExact: Bool
    /// The codec's name, as ffprobe says it.
    public let codecName: String?
    /// Whether every frame is a keyframe, so that any one can be extracted on its own; nil when that could not be told.
    public let seekable: Bool?
    /// The video stream's pixel format, as ffprobe says it, and its colour description.
    public let pixelFormat: String?
    public let color: VideoColor

    public init(width: Int, height: Int, frameCount: Int?, frameCountIsExact: Bool = false,
                codecName: String? = nil, seekable: Bool? = nil,
                pixelFormat: String? = nil, color: VideoColor = VideoColor()) {
        self.width = width
        self.height = height
        self.frameCount = frameCount
        self.frameCountIsExact = frameCountIsExact
        self.codecName = codecName
        self.seekable = seekable
        self.pixelFormat = pixelFormat
        self.color = color
    }

    /// The default for "extract in the background": on where any frame can be had cheaply.
    public var extractInBackgroundByDefault: Bool {
        seekable ?? (VideoAccess.guess(fromCodecName: codecName) == .seekable)
    }

    /// nil when the size of the video is not known.
    public func estimatedBytes(for format: FrameDecodeFormat) -> Int64? {
        guard let frameCount else { return nil }
        return format.estimatedBytes(width: width, height: height, frameCount: frameCount)
    }

    /// Reads the video's header with ffprobe (no decoding, so it is quick); nil if that fails or
    /// gives no size.
    public static func probe(videoAt path: String) -> VideoProbe? {
        guard let output = try? shellOut(
          to: ToolPaths.ffprobe,
          arguments: [
            "-v", "error", "-select_streams", "v:0",
            "-show_entries", "stream=width,height,nb_frames,duration,r_frame_rate,avg_frame_rate,codec_name,pix_fmt,color_space,color_primaries,color_transfer,color_range",
            "-of", "default=noprint_wrappers=1",
            path
          ]) else { return nil }
        guard let probe = parse(ffprobeOutput: output) else { return nil }
        return VideoProbe(width: probe.width, height: probe.height, frameCount: probe.frameCount,
                          frameCountIsExact: probe.frameCountIsExact, codecName: probe.codecName,
                          seekable: VideoAccess.isIntraOnly(videoAt: path),
                          pixelFormat: probe.pixelFormat, color: probe.color)
    }

    /// A header is only what the file claims, and these values size arrays and buffers: far beyond any real video, what is past
    /// them is taken to be wrong.
    static let maxFrameCount = 100_000_000
    static let maxDimension = 65_536

    /// The `key=value` lines ffprobe prints.
    static func keyValues(_ output: String) -> [String: String] {
        var values: [String: String] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { values[parts[0]] = parts[1].trimmingCharacters(in: .whitespaces) }
        }
        return values
    }

    /// Parses `key=value` lines as ffprobe prints them.
    static func parse(ffprobeOutput output: String) -> VideoProbe? {
        let values = keyValues(output)
        guard let width = values["width"].flatMap({ Int($0) }),
              let height = values["height"].flatMap({ Int($0) }),
              (1...maxDimension).contains(width), (1...maxDimension).contains(height) else { return nil }

        var frames = values["nb_frames"].flatMap { Int($0) }.flatMap { (1...maxFrameCount).contains($0) ? $0 : nil }
        var exact = true
        if frames == nil {
            exact = false
            if let duration = values["duration"].flatMap({ Double($0) }),
               let rate = ["r_frame_rate", "avg_frame_rate"].lazy
                 .compactMap({ values[$0].flatMap(FrameRate.framesPerSecond(parsing:)) }).first,
               duration.isFinite, duration > 0 {
                // Checked as a Double: converting one that is infinite or past `Int.max` traps.
                let estimate = (duration * rate).rounded()
                if estimate >= 1, estimate <= Double(maxFrameCount) { frames = Int(estimate) }
            }
        }
        return VideoProbe(width: width, height: height, frameCount: frames, frameCountIsExact: exact && frames != nil,
                          codecName: values["codec_name"], pixelFormat: values["pix_fmt"],
                          color: VideoColor(ffprobeValues: values))
    }
}

extension FrameDecodeFormat {
    /// Parses the command line spelling of the tiff compression: `none` or `packbits`.
    public static func tiffCompression(argument: String) -> TIFFCompression? {
        switch argument.lowercased() {
        case "none", "raw", "uncompressed": return TIFFCompression.none
        case "packbits": return .packBits
        default: return nil
        }
    }

    /// Parses the command line spelling: `tiff16`, `tiff8`, `jpeg`, or `jpeg:<quality>` with the quality 1...100.
    /// Case-insensitive; nil for anything else, including a quality out of range (silently clamping would hide a typo).
    public init?(argument: String) {
        let parts = argument.lowercased().split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let kind = Kind(rawValue: parts[0]) else { return nil }
        if parts.count == 1 {
            self.init(kind: kind)
        } else {
            guard kind == .jpeg, let quality = Int(parts[1]), Self.jpegQualityRange.contains(quality) else { return nil }
            self.init(kind: .jpeg, jpegQuality: quality)
        }
    }
}
