/// Which frames of a moving sequence should have their ground refitted with a focal length
/// measured elsewhere in it.
///
/// The focal length belongs to the lens, but each frame calibrates its own from its ground,
/// and a dark ground cannot show it (ImageAligner.cpp, calibrateGroundFocalLength).  Such a
/// frame is fitted with almost no curvature, which is pixels out at the frame's edges; the
/// rest of the sequence usually knows better.  A zoom lens moved during the shoot must not be
/// forced to one value, so the calibrated frames have to agree, and so do the ones nearest
/// the frame in question.
public enum GroundFocalConsensus {

    public struct Frame: Sendable {
        public let frameIndex: Int
        /// What this frame's own ground measured, nil when it could not.
        public let calibrated: Double?
        /// What it has already been refitted with, nil when it has not been.
        public let refit: Double?

        public init(frameIndex: Int, calibrated: Double?, refit: Double? = nil) {
            self.frameIndex = frameIndex
            self.calibrated = calibrated
            self.refit = refit
        }
    }

    /// Fewer calibrated frames than this do not speak for a sequence.
    public static let minimumCalibrated = 5
    /// How far from the median a calibrated focal length may be and still agree with it.
    public static let agreement = 0.05
    /// The share of the calibrated frames that has to agree.
    public static let minimumAgreeingShare = 0.8
    /// A frame refitted within this of the median is left as it is.
    public static let refitTolerance = 0.005

    /// The median focal length of the calibrated frames, nil when there are too few of them or
    /// they disagree.
    public static func focalLength(of frames: [Frame]) -> Double? {
        let calibrated = frames.compactMap(\.calibrated).sorted()
        guard calibrated.count >= minimumCalibrated else { return nil }
        let middle = calibrated.count / 2
        let median = calibrated.count % 2 == 1
          ? calibrated[middle]
          : (calibrated[middle - 1] + calibrated[middle]) / 2
        let agreeing = calibrated.filter { agrees($0, with: median) }.count
        guard Double(agreeing) >= minimumAgreeingShare * Double(calibrated.count) else { return nil }
        return median
    }

    /// The frames to refit, by frame index, with the focal length to fit them at.  Never a
    /// calibrated frame, and never one whose nearest calibrated frame before or after it
    /// disagrees with the median.
    public static func refits(for frames: [Frame]) -> [Int: Double] {
        guard let median = focalLength(of: frames) else { return [:] }
        let ordered = frames.sorted { $0.frameIndex < $1.frameIndex }

        // false where the nearest calibrated frame on one side disagrees
        var supported = [Bool](repeating: true, count: ordered.count)
        for indices in [Array(ordered.indices), ordered.indices.reversed()] {
            var nearest: Double?
            for i in indices {
                if let calibrated = ordered[i].calibrated {
                    nearest = calibrated
                } else if let nearest, !agrees(nearest, with: median) {
                    supported[i] = false
                }
            }
        }

        var refits: [Int: Double] = [:]
        for (i, frame) in ordered.enumerated() where frame.calibrated == nil && supported[i] {
            if let refit = frame.refit, abs(refit - median) <= refitTolerance * median { continue }
            refits[frame.frameIndex] = median
        }
        return refits
    }

    private static func agrees(_ focalLength: Double, with median: Double) -> Bool {
        abs(focalLength - median) <= agreement * median
    }
}
