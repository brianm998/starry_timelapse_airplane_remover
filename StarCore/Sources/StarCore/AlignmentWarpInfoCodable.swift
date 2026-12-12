import Foundation
import logging

/// Swift-only, JSON-safe representation
public struct AlignmentWarpInfoCodable: Codable, Sendable {
    /// Row-major 3x3 homography (length = 9)
    public let homography: [Double]?

    // the same as calling homographyDeviation on the above homography
    public let deviation: Double

    // how this homography was discovered,
    // or what error caused it to not exist
    public let alignmentState: AlignmentState

    // frame index of the warped frame
    public let frameIndex: Int

    private enum CodingKeys: String, CodingKey {
        case homography, deviation, alignmentState, frameIndex
    }

    /// A homography is usable only with exactly 9 finite values.
    public static func usable(_ h: [Double]) -> Bool {
        h.count == 9 && h.allSatisfy { $0.isFinite }
    }

    /// A success state no longer holds once the homography is gone.
    static func downgraded(_ s: AlignmentState) -> AlignmentState {
        switch s {
        case .homographySuccess, .usedExistingHomography: return .noHomographyFound
        default: return s
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let h = try c.decodeIfPresent([Double].self, forKey: .homography)
        let dev = try c.decode(Double.self, forKey: .deviation)
        let state = try c.decode(AlignmentState.self, forKey: .alignmentState)
        let idx = try c.decode(Int.self, forKey: .frameIndex)
        frameIndex = idx
        if let h, !Self.usable(h) {
            Log.w("homography for frame \(idx) has \(h.count) values (or non-finite values); treating it as none")
            homography = nil
            deviation = 0
            alignmentState = Self.downgraded(state)
        } else {
            homography = h
            deviation = dev
            alignmentState = state
        }
    }

    public init(
      homography: [Double]?,
      deviation: Double,
      alignmentState: AlignmentState,
      frameIndex: Int
    ) {
        self.homography = homography
        self.deviation = deviation
        self.alignmentState = alignmentState
        self.frameIndex = frameIndex
    }

    public init(
      homography: [Double]?,
      alignmentState: AlignmentState,
      frameIndex: Int
    ) {
        self.homography = homography
        if let homography {
            self.deviation = homographyDeviation(homography)
        } else {
            self.deviation = 0
        }
        self.alignmentState = alignmentState
        self.frameIndex = frameIndex
    }
}


// calculates how var the passed homography is from identity
public func homographyDeviation(_ h: [Double]) -> Double {
    // Frobenius norm of (H - I)
    let I: [Double] = [
      1, 0, 0,
      0, 1, 0,
      0, 0, 1
    ]

    return zip(h, I)
      .map { ($0 - $1) * ($0 - $1) }
      .reduce(0, +)
      .squareRoot()
}
