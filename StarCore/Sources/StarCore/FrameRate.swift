import Foundation

public enum FrameRate: Equatable, CaseIterable, Hashable, Codable, Sendable {
    case fps_24
    case fps_25
    case fps_30
    case fps_50
    case fps_60
    case fps_23_976
    case fps_29_97
    case fps_59_94
    case custom(Double)
    
    public var rawValue: Double {
        switch self {
        case .fps_24:
            24
        case .fps_25:
            25
        case .fps_30:
            30
        case .fps_50:
            50
        case .fps_60:
            60
        case .fps_23_976:
            23.976
        case .fps_29_97:
            29.97
        case .fps_59_94:
            59.94
        case .custom(let value):
            value
        }
    }

    public var rawString: String {
        String(format: "%g", self.rawValue)
    }
    
    public init(rawValue: Double) {
        switch rawValue {
        case 24:
            self = .fps_24
        case 25:
            self = .fps_25
        case 30:
            self = .fps_30
        case 50:
            self = .fps_50
        case 60:
            self = .fps_60
        case 23.976:
            self = .fps_23_976
        case 29.97:
            self = .fps_29_97
        case 59.94:
            self = .fps_59_94
        default:
            self = .custom(rawValue)
        }
    }

    /// A rate as ffprobe prints it (`30000/1001`, `24/1`, or a plain number) in frames per second.
    /// nil when it says nothing: `0/0`, `N/A`, a zero denominator or anything else that is no positive number.
    /// Only the first line counts: ffprobe lists a stream again under each program that holds it.
    public static func framesPerSecond(parsing text: String) -> Double? {
        guard let line = text.split(whereSeparator: \.isNewline).first else { return nil }
        let parts = line.split(separator: "/", omittingEmptySubsequences: false)
          .map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count <= 2, let numerator = parts[0] else { return nil }
        var denominator = 1.0
        if parts.count == 2 {
            guard let value = parts[1], value != 0 else { return nil }
            denominator = value
        }
        let rate = numerator / denominator
        return rate.isFinite && rate > 0 ? rate : nil
    }

    /// The case for a measured rate. The NTSC rates are fractions (30000/1001 is 29.97003), so
    /// within 0.01 of a named one of those is that case rather than a custom rate.
    public init(measured rate: Double) {
        let ntsc: [FrameRate] = [.fps_23_976, .fps_29_97, .fps_59_94]
        self = ntsc.first { abs($0.rawValue - rate) < 0.01 } ?? FrameRate(rawValue: rate)
    }

    /// How far apart, as a fraction of `r_frame_rate`, ffprobe's two rates may be for a video still to count as constant.
    static let constantRateTolerance = 0.005

    /// The rate to import a video at, from its `r_frame_rate` and `avg_frame_rate` as ffprobe prints them.
    ///
    /// `r_frame_rate` is the finest step the timestamps keep to, which for a variable rate is often 30 or 120 whatever the real
    /// rate is.  Every picture decoded becomes one frame and a render gives them all the same length, so only the average gives
    /// back the video's length (and keeps its sound in step).  `evenedOut` says the average was taken for that reason.
    static func imported(rFrameRate: String, avgFrameRate: String) -> (rate: FrameRate, evenedOut: Bool) {
        let real = framesPerSecond(parsing: rFrameRate)
        let average = framesPerSecond(parsing: avgFrameRate)
        if let real, let average, abs(real - average) > real * constantRateTolerance {
            return (FrameRate(measured: average), true)
        }
        return ((real ?? average).map { FrameRate(measured: $0) } ?? .fps_24, false)
    }

    /// star used to keep only the numerator of 24000/1001, 30000/1001 and 60000/1001, and saved
    /// that. This gives back the rate that was meant, and any other rate as it is.
    public var repairingDroppedDenominator: FrameRate {
        switch rawValue {
        case 24000: .fps_23_976
        case 30000: .fps_29_97
        case 60000: .fps_59_94
        default: self
        }
    }

    public static var allCases: [FrameRate] {
        [.fps_24, .fps_25, .fps_30, .fps_50, .fps_60, .fps_23_976, .fps_29_97, .fps_59_94, .custom(24)]
    }
    
    public var description: String {
        switch self {
        case .fps_24:
            "Cinema standard. Most movies and scripted content."
        case .fps_25:
            "PAL video standard (Europe, parts of Asia/Africa)."
        case .fps_30:
            "NTSC standard (North America, Japan); also used for YouTube, streaming."
        case .fps_50:
            "High frame rate for PAL; used in sports and smooth motion."
        case .fps_60:
            "High frame rate for NTSC; used in gaming, sports, YouTube, and modern broadcasts."
        case .fps_23_976:
            "Actual frame rate used in digital cinema and Blu-ray (approximation of 24 fps)."
        case .fps_29_97:
            "NTSC broadcast frame rate (drop-frame). Common in TV and DVDs."
        case .fps_59_94:
            "Double of 29.97; used for high frame rate NTSC broadcasting."
        case .custom(_):
            "Any Custom frame rate you desire"
        }
    }
}
