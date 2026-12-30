import Foundation
import logging
import StarCppBridge

/// What a ground fit knows about the lens's focal length, in pixels.  Sky sets have none.
public struct GroundFocal: Codable, Sendable, Equatable {
    /// Calibrated from this frame's own correspondences; nil when its ground could not show it.
    public let calibrated: Double?
    /// The sequence's focal length this frame was refitted with, nil when it was not.
    public let refit: Double?

    public init(calibrated: Double? = nil, refit: Double? = nil) {
        self.calibrated = calibrated
        self.refit = refit
    }
}

public struct HomographyResultsCodable: Codable, Sendable {
    public let frameIndex: Int
    public let neighborHomography: [AlignmentWarpInfoCodable]

    /// What the aligner measured, kept beside a `neighborHomography` that validation
    /// substituted, so that a later run judges the measurement again and never reads a
    /// substitute as one.  Nil when `neighborHomography` is the measurement, as it is in every
    /// row an older version wrote.  Empty when the frame had no stored set to measure.
    public let measuredNeighborHomography: [AlignmentWarpInfoCodable]?

    /// The ground fit's focal length, nil for the sky and in rows an older version wrote.
    public let groundFocal: GroundFocal?

    /// The set the aligner measured, nil when it measured none.
    public var measured: HomographyResultsCodable? {
        guard let measuredNeighborHomography else { return self }
        if measuredNeighborHomography.isEmpty { return nil }
        return HomographyResultsCodable(for: frameIndex, with: measuredNeighborHomography,
                                        groundFocal: groundFocal)
    }

    public var total: Int { neighborHomography.count }

    public init(for frameIndex: Int,
                with neighborHomography: [AlignmentWarpInfoCodable],
                measured: [AlignmentWarpInfoCodable]? = nil,
                groundFocal: GroundFocal? = nil)
    {
        self.frameIndex = frameIndex
        self.groundFocal = groundFocal
        self.measuredNeighborHomography = measured?.sorted { $0.frameIndex < $1.frameIndex }
        self.neighborHomography = neighborHomography.sorted { $0.frameIndex < $1.frameIndex }
    }
    
    public init(from result: HomographyResult, groundFocal: GroundFocal? = nil) {
        self.groundFocal = groundFocal
        self.frameIndex = Int(result.frameIndex)
        self.measuredNeighborHomography = nil
        self.neighborHomography = result.warpInfo
          .map { $0.toCodable() }
          .sorted { $0.frameIndex < $1.frameIndex }
    }

    // There is deliberately no `adjust(for:)` here any more.  Shifting every
    // neighbor's frame index by a constant looks like the obvious way to move one
    // frame's set onto another, but it also carries over the source's neighbor *count*
    // and offset shape, and those legitimately vary: frames near the ends of a sequence
    // have fewer neighbors than interior ones.  Re-targeting a set is always relative to
    // the offsets the destination frame actually has — see
    // `extrapolateNeighborHomography` and `retargetNeighborHomography`.

    func mappedHomography() -> [Int: MatWrapper] {
        var ret: [Int: MatWrapper] = [:]
        for homography in neighborHomography {
            let warpInfo = AlignmentWarpInfo.from(codable: homography)
            let offset = homography.frameIndex - frameIndex
            ret[offset] = warpInfo.homography
        }
        return ret
    }

    // the average of the deviation of neighbors by frame distance.  NaN when no neighbor
    // has a matrix; an entry for this frame itself has no distance and is not counted.
    public var compositeDeviation: Double {
        var ret: Double = 0
        var count: Double = 0
        
        for homographyInfo in neighborHomography {
            if let homography = homographyInfo.homography,
               homographyInfo.frameIndex != frameIndex
            {
                let offset = Double(abs(homographyInfo.frameIndex - frameIndex))
                ret += homographyDeviation(homography)/offset
                count += 1
            }
        }

        ret /= count
        
        return ret
    }

    /// How `partitionWarps` sorted one frame's neighbor homographies.
    ///
    /// `suspect` is what the heuristics below distrust, not what is known to be wrong.
    /// Every check in here is internal to this one frame's own set — magnitude, slope
    /// uniformity, and residual from a line fit through its *own* neighbors — so a set
    /// that is smooth but collectively at the wrong rate passes, and a correct set
    /// measured while the pan rate is changing can be flagged.  Callers that can bring
    /// outside evidence to bear should do so before discarding a suspect warp; see
    /// `HomographyReciprocity` and `validateMovingStarAlignment`.
    public struct WarpPartition: Sendable {
        public let good: [AlignmentWarpInfoCodable]
        public let suspect: [AlignmentWarpInfoCodable]
        /// The members of `suspect` that failed on magnitude alone: they passed the slope
        /// and translation tests and only move further than `maxDivergence` allows.
        public let oversized: [AlignmentWarpInfoCodable]
    }

    /// What a pixel limit tuned on 6000x4000 frames is multiplied by on a frame of this
    /// size: the ratio of the diagonals, so the limit stays the same angle on the sky.  Never
    /// below 1 (small frames keep the tuned value), and 1 when the size is not known.  Only
    /// for limits that measure motion or disagreement between fits, not star size or centroid
    /// noise (docs/decisions/4403).  `ImageAligner.cpp`'s `alignmentFrameScale` is its twin.
    public static func frameScale(imageWidth: Int, imageHeight: Int) -> Double {
        guard imageWidth > 0, imageHeight > 0 else { return 1 }
        return max(1, hypot(Double(imageWidth), Double(imageHeight)) / hypot(6000, 4000))
    }

    /// How far, in pixels per frame of distance, a warp may move before it is distrusted.
    /// `deviation` is roughly a shift in full resolution pixels, so the 20px that suits a
    /// 6000x4000 frame is scaled by the frame's diagonal.  20 when the size is not known.
    public static func maxDivergence(imageWidth: Int, imageHeight: Int) -> Double {
        let limit: Double = 20
        guard imageWidth > 0, imageHeight > 0 else { return limit }
        return limit * (hypot(Double(imageWidth), Double(imageHeight)) / hypot(6000, 4000))
    }

    // apply some basic heurstics to the neighbor homography to see if it looks ok
    // weeds out some obvously bad homographies
    public var alignmentLooksOk: Bool {
        looksAligned(imageWidth: 0, imageHeight: 0)
    }

    /// `alignmentLooksOk` for a frame of a known size.
    public func looksAligned(imageWidth: Int, imageHeight: Int) -> Bool {
        let partition = partitionWarps(imageWidth: imageWidth, imageHeight: imageHeight)
        return !partition.good.isEmpty && partition.suspect.isEmpty
    }

    /// Sort this frame's neighbor homographies by the heuristics `alignmentLooksOk`
    /// applies, but report the split instead of collapsing it to one Bool.  Same
    /// checks, same thresholds — `alignmentLooksOk` is defined in terms of this.
    public func partitionWarps(imageWidth: Int = 0, imageHeight: Int = 0) -> WarpPartition {

        let maxHomographyDivergence = Self.maxDivergence(imageWidth: imageWidth,
                                                         imageHeight: imageHeight)

        // A warp to this frame itself has no distance to take a slope over, and says
        // nothing about a neighbor, so it is in neither half of the split.
        let neighbors = neighborHomography.filter { $0.frameIndex != frameIndex }

        // Only measured warps have a say in the median.  A failed one carries deviation 0,
        // and counting that as a slope dragged the median down, to zero once more than half
        // of the set had failed, which condemned the good warps beside it.
        let slopes = neighbors.compactMap { warp -> Double? in
            guard warp.homography != nil else { return nil }
            return warp.deviation/Double(abs(frameIndex - warp.frameIndex))
        }.sorted()

        var goodWarps: [AlignmentWarpInfoCodable] = []
        var badWarps: [AlignmentWarpInfoCodable] = []
        var oversizedWarps: [AlignmentWarpInfoCodable] = []

        // Translation smoothness check: in a well-aligned moving timelapse,
        // each neighbor's tx and ty should track a roughly linear function of
        // signed distance.  A bad RANSAC fit can produce a matrix whose
        // overall L2 deviation falls in the right range (because ty
        // dominates) but whose tx is off by several pixels in the wrong
        // direction — exactly the failure that turns a frame into a
        // "brightest-stars-only" flash in the rendered video.  Fit
        // tx ≈ ax·d + bx and ty ≈ ay·d + by across all neighbors with a
        // homography and flag any neighbor whose residual exceeds the
        // threshold below.
        //
        // We need a meaningful regression to do this; with fewer than four
        // points the line is over-fit and we skip the check.
        let translationPoints: [(d: Double, tx: Double, ty: Double)] =
          neighbors.compactMap { h in
              guard let m = h.homography, m.count >= 6 else { return nil }
              let d = Double(h.frameIndex - self.frameIndex)
              return (d: d, tx: m[2], ty: m[5])
          }
        let translationFit: (txLine: (a: Double, b: Double),
                             tyLine: (a: Double, b: Double))?
        if translationPoints.count >= 4 {
            let xs = translationPoints.map(\.d)
            let txLine = linearFit(x: xs, y: translationPoints.map(\.tx))
            let tyLine = linearFit(x: xs, y: translationPoints.map(\.ty))
            translationFit = (txLine, tyLine)
        } else {
            translationFit = nil
        }
        // 3 px: empirically larger than the typical residual on a well-aligned
        // frame (≤ ~1.5 px in our test sequences) but well below the multi-px
        // RANSAC outlier signatures we want to catch.  Scaled up on frames above 24 MP.
        let maxTranslationResidual: Double =
          3.0 * Self.frameScale(imageWidth: imageWidth, imageHeight: imageHeight)

        // A sky that does not move between frames gives a median of (nearly) zero, and a
        // ±8% band around that is narrower than the noise of the fit: identity warps would
        // all fail it.  There the other checks decide alone.
        let minimumMedianSlope: Double = 0.1

        // With no measured warp there is no median and nothing to trust: all are suspect.
        //
        // Deliberately not logged.  The gui's alignment deviation chart partitions every
        // frame of the sequence each time it redraws, and every frame not yet aligned
        // lands here — so a line here was two thousand lines per redraw at `.debug`,
        // 2.4 million of the 2.6 million lines in one session's log, and a log writer
        // that fell twenty minutes behind trying to keep up.
        let medianSlope = slopes.isEmpty ? 0 : slopes[slopes.count/2]
        let slopeTestApplies = medianSlope >= minimumMedianSlope

        for homography in neighbors {
            guard homography.homography != nil else {
                badWarps.append(homography)
                continue
            }
            let frameDistance = abs(self.frameIndex-Int(homography.frameIndex))
            let alignmentSlope = homography.deviation/Double(frameDistance)
            /*
             three checks here:
             - deviation isn't too large in general
               fast clouds without stars can get large deviation
             - alignment slope is close to constant
               deviation should be evenly spaced by frame distance
             - tx and ty are close to the line fit through all neighbors,
               to catch RANSAC outliers whose deviation magnitude is in
               range but whose translation direction is wrong
             */

            let maxSlopeDivergence: Double = 1.08    // XXX make this a parameter

            let slopeOk = !slopeTestApplies ||
              (alignmentSlope < medianSlope * maxSlopeDivergence &&
               alignmentSlope > medianSlope / maxSlopeDivergence)

            var translationOk = true
            if let translationFit,
               let m = homography.homography,
               m.count >= 6
            {
                let d = Double(homography.frameIndex - self.frameIndex)
                let predictedTx = translationFit.txLine.a * d + translationFit.txLine.b
                let predictedTy = translationFit.tyLine.a * d + translationFit.tyLine.b
                if abs(m[2] - predictedTx) > maxTranslationResidual ||
                   abs(m[5] - predictedTy) > maxTranslationResidual {
                    translationOk = false
                }
            }

            if homography.deviation < maxHomographyDivergence*Double(frameDistance),
               slopeOk,
               translationOk
            {
                // rough estimate
                goodWarps.append(homography)
            } else {
                badWarps.append(homography)
                if slopeOk, translationOk { oversizedWarps.append(homography) }
            }
        }

        return WarpPartition(good: goodWarps, suspect: badWarps, oversized: oversizedWarps)
    }

    // There is deliberately no way to drop individual neighbors from a set here.  It was
    // built, used, measured and removed: a warp that disagrees with its partner is
    // exactly what the merge kernel's outlier trimming absorbs, so dropping it gains no
    // more sharpness than dropping a *correct* warp does and costs a sample everywhere.
    // See `StarHomographyVerdict.keepAsMeasured` for the numbers.  A set is either
    // trustworthy and used whole, or it is not and gets repaired.
}

/// Ordinary least-squares fit of `y = a·x + b`.  Returns `(0, mean(y))`
/// when `x` is constant or fewer than 2 points are given.
private func linearFit(x: [Double], y: [Double]) -> (a: Double, b: Double) {
    guard x.count >= 2, x.count == y.count else {
        let meanY = y.isEmpty ? 0 : y.reduce(0, +) / Double(y.count)
        return (0, meanY)
    }
    let n = Double(x.count)
    let sumX = x.reduce(0, +)
    let sumY = y.reduce(0, +)
    let sumXY = zip(x, y).reduce(0.0) { $0 + $1.0 * $1.1 }
    let sumXX = x.reduce(0.0) { $0 + $1 * $1 }
    let denom = n * sumXX - sumX * sumX
    guard abs(denom) > 1e-9 else { return (0, sumY / n) }
    let a = (n * sumXY - sumX * sumY) / denom
    let b = (sumY - a * sumX) / n
    return (a, b)
}

