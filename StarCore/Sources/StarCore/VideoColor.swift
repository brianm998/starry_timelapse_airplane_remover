import Foundation

/// What a video says about its colours, in ffprobe's names; nil where it does not say.  A render carries it, and both ends of
/// the round trip (decoding to the frames, encoding them back) convert with the same matrix and range (decision 4326).
public struct VideoColor: Sendable, Equatable {
    /// The YUV matrix (`color_space`).
    public var space: String?
    public var primaries: String?
    public var transfer: String?
    /// `tv` (limited) or `pc` (full).
    public var range: String?

    public init(space: String? = nil, primaries: String? = nil, transfer: String? = nil, range: String? = nil) {
        self.space = space
        self.primaries = primaries
        self.transfer = transfer
        self.range = range
    }

    public var isEmpty: Bool { self == VideoColor() }

    /// From ffprobe's `key=value` answers.  The matrix and range of an RGB source describe RGB, which a YUV render has no
    /// use for, so they are not kept.
    init(ffprobeValues values: [String: String]) {
        func value(_ key: String) -> String? {
            guard let value = values[key], !["", "unknown", "unspecified", "reserved", "N/A"].contains(value) else { return nil }
            return value
        }
        let isRGB = values["pix_fmt"].map(Self.isRGB) ?? false
        self.init(space: isRGB ? nil : value("color_space"),
                  primaries: value("color_primaries"),
                  transfer: value("color_transfer"),
                  range: isRGB ? nil : value("color_range"))
    }

    static func isRGB(pixelFormat: String) -> Bool {
        ["rgb", "bgr", "gbr", "argb", "abgr", "0rgb", "0bgr", "x2rgb", "x2bgr", "bayer_", "xyz", "pal8", "mono"]
          .contains { pixelFormat.hasPrefix($0) }
    }

    /// Formats that live on a GPU, which the software `format` filter cannot make.
    private static let hardwarePixelFormats: Set<String> = [
        "amf", "cuda", "d3d11", "d3d11va_vld", "d3d12", "drm_prime", "dxva2_vld", "mediacodec", "mmal", "ohcodec", "opencl",
        "qsv", "vaapi", "vdpau", "videotoolbox_vld", "vulkan", "xvmc",
    ]

    /// The matrices swscale can convert with.  `bt2020c` (constant luminance) is not one, and gets its usual sibling.
    private static let matrices: Set<String> = ["bt709", "fcc", "bt470bg", "smpte170m", "smpte240m", "bt2020nc"]

    private static let knownPrimaries: Set<String> = [
        "bt709", "bt470m", "bt470bg", "smpte170m", "smpte240m", "film", "bt2020", "smpte428", "smpte431", "smpte432",
        "jedec-p22", "ebu3213",
    ]

    private static let knownTransfers: Set<String> = [
        "bt709", "bt470m", "bt470bg", "smpte170m", "smpte240m", "linear", "log100", "log316", "iec61966-2-4", "bt1361e",
        "iec61966-2-1", "bt2020-10", "bt2020-12", "smpte2084", "smpte428", "arib-std-b67",
    ]

    /// What is assumed of a video that says nothing: BT.709 from 720 lines up, BT.601 below.  Nil is taken to be HD.
    static func assumed(lines: Int?) -> String { (lines ?? 720) >= 720 ? "bt709" : "smpte170m" }

    func matrix(lines: Int?) -> String {
        let wanted = space == "bt2020c" ? "bt2020nc" : space
        if let wanted, Self.matrices.contains(wanted) { return wanted }
        return Self.assumed(lines: lines)
    }

    func conversionRange(pixelFormat: String) -> String {
        if pixelFormat.hasPrefix("yuvj") { return "pc" }
        return range == "pc" ? "pc" : "tv"
    }

    private var knownPrimariesValue: String? {
        primaries.flatMap { Self.knownPrimaries.contains($0) ? $0 : nil }
    }

    private var knownTransferValue: String? {
        transfer.flatMap { Self.knownTransfers.contains($0) ? $0 : nil }
    }

    /// Exact enough that a round trip does not drift: swscale's default rounding loses 3 levels of an 8 bit source.
    private static let exactFlags = "flags=accurate_rnd+full_chroma_int"

    /// The ffmpeg output options that turn the RGB frames into `pixelFormat` and tag the stream, `size` being the render's
    /// scaling (`scale`'s own `w:h` argument), if it has any.  An RGB format gets no YUV matrix or range.
    func encodeArguments(pixelFormat: String, size: String?, lines: Int?) -> [String] {
        let primaries = knownPrimariesValue
        let transfer = knownTransferValue

        if Self.isRGB(pixelFormat: pixelFormat) {
            var filters = size.map { ["scale=\($0)"] } ?? []
            let tags = [primaries.map { "color_primaries=\($0)" }, transfer.map { "color_trc=\($0)" }].compactMap { $0 }
            if !tags.isEmpty { filters.append("setparams=" + tags.joined(separator: ":")) }
            return filters.isEmpty ? [] : ["-vf", filters.joined(separator: ",")]
        }

        let matrix = matrix(lines: lines)
        let range = conversionRange(pixelFormat: pixelFormat)
        // untagged primaries and transfer are those that go with what was assumed by size
        let assumed = Self.assumed(lines: lines)
        let tagPrimaries = primaries ?? assumed
        let tagTransfer = transfer ?? assumed

        let scale = "scale=" + (size.map { "\($0):" } ?? "") + "out_color_matrix=\(matrix):out_range=\(range):\(Self.exactFlags)"
        var filters = [scale]
        if !Self.hardwarePixelFormats.contains(pixelFormat) { filters.append("format=\(pixelFormat)") }
        // the encoder takes the tags from the frames, so they are set on the frames; the options below alone lose two of them
        filters.append("setparams=colorspace=\(matrix):color_primaries=\(tagPrimaries):color_trc=\(tagTransfer):range=\(range)")

        return ["-vf", filters.joined(separator: ","),
                "-colorspace", matrix, "-color_primaries", tagPrimaries, "-color_trc", tagTransfer, "-color_range", range]
    }

    /// The filter that turns a source of `sourcePixelFormat` into the decoded frames, with the matrix and range the encode
    /// assumes.  Jpeg frames are read as BT.601 full range whatever they came from, so they are converted to it.  Nil for an
    /// RGB source, or one whose format is not known, which ffmpeg is left to convert.
    func decodeFilter(sourcePixelFormat: String?, lines: Int?, format: FrameDecodeFormat) -> String? {
        guard let sourcePixelFormat, !Self.isRGB(pixelFormat: sourcePixelFormat) else { return nil }
        var scale = "scale=in_color_matrix=\(matrix(lines: lines)):in_range=\(conversionRange(pixelFormat: sourcePixelFormat))"
        let output: String
        switch format.kind {
        case .tiff16: output = "rgb48le"
        case .tiff8:  output = "rgb24"
        case .jpeg:
            output = "yuvj444p"
            scale += ":out_color_matrix=bt601:out_range=pc"
        }
        return "\(scale):\(Self.exactFlags)+full_chroma_inp,format=\(output)"
    }
}
