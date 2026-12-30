import Foundation
import logging

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

/// A cached stage whose artifacts are reused across runs, and which therefore has to be
/// invalidated when the inputs that produced them change.
///
/// Declared in dependency order, because each stage consumes the one before it: the
/// merged horizon is a vote over first-round horizon masks, and keypoint detection is
/// masked with the merged horizon.  `andDownstream` relies on that order.
///
/// `horizonConsensus` reads the first-round masks and the alignment, and is read by both
/// stages after it: the outlier subtraction and the output composite the two aligned layers
/// across the horizon.
///
/// `alignedMerge` is the aligned merges on their own, apart from the homographies it warps
/// by: a setting that changes only how the warped neighbours are combined redoes the merge
/// and keeps the alignment, which is the expensive half.  After `horizonConsensus` because
/// the cloud-aware merge keeps itself off the ground with the final horizon mask, which is
/// the consensus line where there is one.
public enum ArtifactStage: String, Codable, CaseIterable, Sendable {
    case horizon
    case mergedHorizon
    case keypoints
    case alignment
    case horizonConsensus
    case alignedMerge
    case outliers
    case output

    /// This stage plus everything that consumes it.
    ///
    /// A stage whose own settings are unchanged is still stale if an upstream one
    /// changed, since its inputs were produced by the old settings.
    public var andDownstream: [ArtifactStage] {
        let all = ArtifactStage.allCases
        guard let index = all.firstIndex(of: self) else { return [self] }
        return Array(all[index...])
    }

    /// For log lines, which are English by design.  Deliberately not used in the
    /// user-facing warning: substituting an English fragment into a localised sentence
    /// produces a half-translated message, so the warning carries only a frame count and
    /// the specifics stay here in the log.
    public var logDescription: String {
        switch self {
        case .horizon:       return "horizon masks"
        case .mergedHorizon: return "merged horizon masks"
        case .keypoints:     return "keypoint sets"
        case .alignment:     return "alignment results"
        case .horizonConsensus: return "horizon consensus lines"
        case .alignedMerge:  return "star aligned merges"
        case .outliers:      return "outlier groups"
        case .output:        return "output images"
        }
    }

    /// What this stage leaves on disk — the other half of the setting-to-file mapping,
    /// whose first half is `ArtifactInputs.current(from:)`.
    ///
    /// English, and for logs, like `logDescription`.  What actually deletes these is
    /// `FrameGraphBuilder.invalidateStaleArtifacts`, and this is the list that switch has
    /// to keep matching: a stage that records a setting but deletes nothing when it moves
    /// is exactly the bug `ArtifactInputs` exists to fix, one level further down.
    public var artifactDescription: String {
        switch self {
        case .horizon:
            return "<temp>/*-horizon-*.tif (full size and preview)"
        case .mergedHorizon:
            return "<temp>/*-mergedHorizon-*.tif (full size and preview)"
        case .keypoints:
            return "<temp>/keypoints/*.yml, for both star and earth alignment"
        case .alignment:
            return "homography.db rows, the aligned-neighbour count file, and the " +
                   "starAligned / earthAligned / subtraction images and saved aligned reference"
        case .horizonConsensus:
            return "<temp>/horizonConsensus/<frame>.json, the calibration.json beside them, " +
              "and <temp>/consensusHorizon*/ (the lines drawn as masks)"
        case .alignedMerge:
            return "the starAligned and subtraction images and saved aligned reference (and " +
                   "earthAligned, where what changed reaches it), rebuilt from the stored homographies"
        case .outliers:
            return "<outliers>/<frame>/, the classified outlier group binary"
        case .output:
            return "the written output frame, and the autoProcessed / " +
                   "autoSelectiveProcessed / selectiveProcessed previews beside it"
        }
    }
}

/// What each cached stage was built with, recorded alongside the artifacts so a later
/// run can tell whether they are still valid.
///
/// Settings, mostly — but for keypoints also the version of the code that produced them,
/// since that stage's behaviour lives more in `ia_find_features` than in the handful of
/// settings that steer it.  See `detectionAlgorithmVersion`.
///
/// The skip predicates that let a re-run reuse these artifacts ask only whether the file
/// exists (see the note on `FrameAirplaneRemover`'s predicates).  That was as strong as
/// the loads it replaced — the pipeline has always reused whatever was on disk — but it
/// means changing a setting that feeds a stage had no effect on an already-processed
/// sequence.  Raise `alignmentMaxKeypoints` from 2000 to 3000 and every frame kept its
/// 2000-keypoint file; the only setting that ever forced a recompute was
/// `quantizedKeypointDivisor`, and only because it is encoded in the filename.
///
/// Values rather than a hash, deliberately.  A hash would answer "something changed",
/// which is not actionable — and a run that is about to throw away hours of alignment
/// should be able to say *why*.  Stored as strings so the file reads as a record of the
/// run, and so comparison never depends on how a Double happens to serialise.
///
/// Only settings that change what a stage *produces* belong here.  Not
/// `alignmentWriteDebugImages`, not `mergeStreamingThresholdMB`, not concurrency or
/// memory knobs: those change how the work is done or what it costs, and invalidating on
/// them would throw away good artifacts.  Nor `renderVideoAfterProcessing`, `outputResolution`
/// or the other video encode settings: they are about the video made from the finished frames,
/// which no stage caches.  Nor `sourceVideoPath`: only the cleanup after a run reads it.  Nor the `videoColor...` facts of the source video: only a render reads them.  Nor `intermediateDataDeleted`: it records that the cleanup happened.
public struct ArtifactInputs: Codable, Sendable, Equatable {

    /// Bumped when the *set* of recorded settings changes in a way that makes an older
    /// file not comparable — a stage gaining an input it should always have had, say.
    /// A version mismatch is treated like a missing file rather than like a change, so
    /// upgrading star does not invalidate everyone's work.
    ///
    /// Which is exactly why this is not the lever for "the code that built these
    /// artifacts changed".  That is `detectionAlgorithmVersion`: a recorded input like
    /// any other, so it is compared, reported by name, and invalidates the one stage
    /// that contributes it.
    public static let currentVersion = 1

    /// Which version of the keypoint detection *code* produced a keypoint file.
    ///
    /// Everything else recorded here is a `Config` setting, which is enough for a stage
    /// whose behaviour lives in its settings.  Keypoint detection's largely does not:
    /// the settings only steer `ia_find_features`, and what decides where the features
    /// actually land — the mask handling, the contrast stretch the detector is handed,
    /// the star mask, SIFT and AKAZE and the cap applied to them — is code.  Change any
    /// of that and every cached keypoint file is a record of the old code, with nothing
    /// in the settings to say so.
    ///
    /// Not hypothetical: 485c4e04 moved `toGray8UWithMask`'s contrast stretch from
    /// min/max to percentiles, because one bright light in a near-black ground was
    /// quantising the whole ground to zero before AKAZE ever saw it.  That changes the
    /// image handed to detection on every frame, and so changes every keypoint set — and
    /// a user resuming an existing `star_temp_*` directory with the fixed build would
    /// otherwise keep the keypoints the old stretch produced and see the fix do nothing.
    ///
    /// Bump this whenever a change to `ia_find_features`, or to anything it calls,
    /// changes which keypoints come out.  Not for a change to cost, logging or debug
    /// images: a bump discards every cached keypoint file and every homography fitted to
    /// one, and that is the whole of a sequence's alignment.
    ///
    /// Safe to bump *because* nothing upstream of `keypoints` depends on it.
    /// `andDownstream` reaches the alignment, the outlier groups and the frames rendered
    /// from them, and stops there — the horizon stages, which cost far more to rebuild,
    /// are untouched.  (This used to say "because `keypoints` is last"; the three stages
    /// after it were split out of what `invalidateStaleArtifacts` did in one lump, so the
    /// reach is the same work, now named.)
    ///
    /// - 1: the min/max stretch — everything up to and including 0.11.5.  Never written
    ///      by anything: it is what a record that omits this key means, which is why the
    ///      key's mere appearance is what invalidates those records, once.
    /// - 2: percentile stretch (485c4e04).
    /// - 3: sky keypoints kept `kSkyKeypointCutMargin` clear of the sky mask's edge, where
    ///      the black step the masking leaves is ground-locked (ImageAligner.cpp).  This
    ///      bump also carries the sky RANSAC tolerance going from 10px to 3px: that is a
    ///      change to the fit rather than to the keypoints, but it shipped with this one,
    ///      and invalidating the keypoints already takes every homography with them.  A
    ///      fitting change that ships on its own needs a lever on the alignment stage.
    /// - 4: sky feature files keep the frame's star centroids, and the sky homography is
    ///      refined against them (ImageAligner.cpp, refineSkyHomographyWithStars).  A
    ///      version-3 file has no stars, so it would quietly skip the refinement.
    /// - 5: 8-bit to 16-bit promotion scales by 257 (255 -> 65535) rather than 256, so 8-bit
    ///      sources threshold slightly differently, and 16-bit previews and thumbnails are no
    ///      longer min/max stretched (MatWrapper.cpp).
    public static let detectionAlgorithmVersion = 5

    /// Which version of the homography *fitting* code produced the stored alignment —
    /// `detectionAlgorithmVersion`'s counterpart for the stage after it, for a change to
    /// `ia_compute_homography` that leaves the keypoints alone.  Bumping the keypoint lever
    /// for one of those would also work, and would re-run every frame's SIFT for nothing.
    ///
    /// Recorded unconditionally, so a record that predates the key counts as changed and
    /// its alignment, outliers and output are rebuilt once.  Every such record also
    /// predates `detectionAlgorithmVersion` 3, which rebuilds those anyway.
    ///
    /// - 1: everything before this key existed.  Never written.
    /// - 2: a sky keypoint fit that plentiful stars refuse, standing on a thin RANSAC
    ///      consensus, is dropped rather than kept (ImageAligner.cpp,
    ///      starsOverruleThinSkyFit).
    public static let alignmentAlgorithmVersion = 2

    /// Which version of the *ground* fit produced the stored earth homographies — the
    /// lever for a change to how `ia_compute_homography` fits the ground alone.
    ///
    /// Not `alignmentAlgorithmVersion`, because only a moving camera with earth alignment
    /// and horizon detection on has earth homographies (`FrameGraphBuilder` builds no
    /// earth homography op otherwise), and bumping the shared lever would re-fit every
    /// static sequence's sky for a change that cannot reach it.  So this is recorded only
    /// where the ground is fitted, the way `cloudAwareMerge` once was only while on: a
    /// record that predates the key, from a sequence that does fit its ground, counts as
    /// changed and is re-aligned once; every other record is the one it always was.
    ///
    /// - 1: a 4-DOF similarity (cv::estimateAffinePartial2D).  Never written.
    /// - 2: a camera rotation, K R K^-1, about the frame's centre, with each frame's focal
    ///      length calibrated from its own correspondences (ImageAligner.cpp,
    ///      calibrateGroundFocalLength).
    /// - 3: a frame whose ground cannot show the focal length is refitted with the median of
    ///      the sequence's calibrated frames, when enough of them agree
    ///      (AlignmentValidationOp.validateMovingEarthAlignment, GroundFocalConsensus).
    public static let earthAlignmentAlgorithmVersion = 3

    /// Which version of the frame-size scaling of the alignment tolerances
    /// (`HomographyResultsCodable.frameScale`) fitted and judged the stored homographies.
    ///
    /// Recorded only for frames the scaling changes (above 24 MP), so their sequences are
    /// re-aligned once on resume and no other record moves.
    ///
    /// - 1: the first scaled limits.  A record without the key, from such a sequence, was made
    ///      with the unscaled ones.
    public static let frameScaledAlignmentVersion = 1

    /// Which version of the outlier detection *code* (blob finding, connecting, trimming and the
    /// features computed for each group) produced the stored outlier groups: the lever for a
    /// change there, which invalidates the groups and the output painted from them and keeps the
    /// alignment.
    ///
    /// A record that lacks the key was made by version 1 (`valuesAssumedWhenMissing`), so it is
    /// kept until this is raised.
    ///
    /// - 1: everything before this key existed, and the first recorded value.
    /// - 2: the blob steps' pixel values and the small-group floor scale with the frame's size.
    ///   A 6000 pixel sequence stores the same groups, but is rebuilt once all the same.
    /// - 3: the subtraction image holds the largest colour channel's difference rather than the
    ///   grey images' at clearly coloured pixels (`pib_subtract_image`), and a blob
    ///   processor's detection level rises with the frame's noise (`SubtractionNoise`).
    public static let outlierAlgorithmVersion = 3

    /// Which version of `CombinedHorizonDetector`, as `FrameHorizonProcessor` runs it on each
    /// frame of a moving sequence, produced the stored first-round horizon masks.
    ///
    /// Recorded only for a moving camera with combined detection on, the one place
    /// per-frame masks are still detected with it (see `horizonInputs`).  A record that
    /// predates the key, from such a sequence, counts as changed and is rebuilt from
    /// scratch once — the whole sequence, since every later stage reads these masks.
    ///
    /// The bump covers frames detected without references, which is what changed; a run
    /// guided by painted references searches the band they give, which did not, but it is
    /// rebuilt too: this record cannot tell the two apart without flipping every time the
    /// first reference is painted, which would cost a full rebuild each time instead of once.
    ///
    /// - 1: everything before this key existed.  Never written.
    /// - 2: the base methods search down to 0.99 of the height rather than 0.85/0.95, so a
    ///      low horizon can be found at all, and an unguided frame is detected on a copy
    ///      `TemporalHorizonDetector.workingWidth` wide (6804f8f3).
    public static let movingHorizonDetectionAlgorithmVersion = 2

    /// Which version of the cloud-aware stage (ImageAligner.cpp, cloudAwareRefine) made the
    /// stored star aligned merges.
    ///
    /// Recorded only while the stage is on, like `earthAlignmentAlgorithmVersion` only where
    /// the ground is fitted: a merge made with it off never ran this code.  A record from a
    /// run with it on that predates the key counts as changed, and its merges, outliers and
    /// output are rebuilt once; the alignment is kept.
    ///
    /// - 1: the first version.  Never written.
    /// - 2: the pre-filter runs the full test on one neighbour instead of a median over
    ///      every other tile, which stopped frames with a band of cloud along the horizon on
    ///      some frames and not the next, so the band flashed; and the relative test is
    ///      averaged over 48px, which steadies the weight from one frame to the next.
    public static let cloudAwareMergeAlgorithmVersion = 2

    /// Which version of the star and earth median merges (ImageAligner.cpp) made the stored
    /// merges.  A record without the key predates it, which counts as changed: the merges,
    /// outliers and output are rebuilt once and the alignment is kept.
    ///
    /// - 1: every source merged at its own exposure.  Never written.
    /// - 2: each source is first scaled to the level the base frame has on the window's
    ///      brightness ramp (ExposureMatch.hpp), so the first and last frames at dusk and
    ///      dawn are no longer darkened or brightened by their one-sided neighbours.
    /// - 3: the CPU star merge takes no samples from a neighbour's ground warped into the sky,
    ///      so stars survive down to the horizon.
    /// - 4: sources are scaled only where the window's ramp puts its middle off the base frame
    ///      (the ends of a sequence), not wherever the level moves across the window.
    public static let mergeAlgorithmVersion = 4

    /// Which on-disk format the full-size intermediates are written in (aligned and
    /// earth-aligned merges, the subtraction, horizon and merged-horizon masks).
    ///
    /// - 1: named with the source frame's extension, so a JPEG sequence cached lossy JPEGs.
    /// - 2: lossless TIFF whatever the source (`FrameViewMode.isLosslessIntermediate`).
    ///
    /// Recorded in the stages that own those files.  A record from before it lacks the key,
    /// which reads as a change, so a sequence with JPEG caches is rebuilt once instead of
    /// mixing old JPEGs with new TIFFs.  The painted references are not rebuilt: they live in
    /// `horizonReference/`, which no stage deletes.
    public static let intermediateFormatVersion = 2

    public let version: Int

    /// stage rawValue → setting name → value.  Nested rather than flat so a stage can be
    /// compared, reported and invalidated as a unit.
    public let stages: [String: [String: String]]

    /// The input files this record was made from, in frame order.
    ///
    /// Outside the stages on purpose: `current(from:)` is also called with only a config
    /// (the settings-change previews), and a key present on one side and absent on the
    /// other would read as a change.  It is compared only when both sides have it, so every
    /// record written before it existed loads as "no fingerprint" and invalidates nothing.
    ///
    /// Frame-index keyed stores (keypoints, homographies, outlier groups) are only valid
    /// while frame N is still the same file.  Names differing before the end of the shorter
    /// list means frames shifted: rebuild from keypoints down.  Frames only appended or cut
    /// at the end shift nothing, so that is not a change (the last few old frames keep merges
    /// made without the new neighbours, as before).  Same names with a different size or
    /// mtime means the contents changed: rebuild everything.  A copy that resets mtimes
    /// (`cp` without `-p`) rebuilds the sequence once.
    public let inputFrames: [InputFrame]?

    public init(version: Int = ArtifactInputs.currentVersion,
                stages: [String: [String: String]],
                inputFrames: [InputFrame]? = nil) {
        self.version = version
        self.stages = stages
        self.inputFrames = inputFrames
    }

    // MARK: - Reading the current settings

    public static func current(from config: Config,
                               inputFrames: [InputFrame]? = nil,
                               customProcessor: CustomBlobProcessor = customBlobProcessor)
      -> ArtifactInputs
    {
        ArtifactInputs(stages: [
            ArtifactStage.horizon.rawValue:       horizonInputs(config),
            ArtifactStage.mergedHorizon.rawValue: mergedHorizonInputs(config),
            ArtifactStage.keypoints.rawValue:     keypointInputs(config),
            ArtifactStage.alignment.rawValue:     alignmentInputs(config),
            ArtifactStage.horizonConsensus.rawValue: horizonConsensusInputs(config),
            ArtifactStage.alignedMerge.rawValue: alignedMergeInputs(config),
            ArtifactStage.outliers.rawValue:      outlierInputs(config, customProcessor),
            ArtifactStage.output.rawValue:        outputInputs(config),
        ], inputFrames: inputFrames)
    }

    /// What `FrameHorizonProcessor.loadOrCreateHorizonMask` reads.
    ///
    /// The combined+RW detector takes no config at all — `CombinedHorizonDetector.detect(image:)`
    /// is fully parameterised in code — so the inputs are whether it runs and the code's version.
    ///
    /// That version is `movingHorizonDetectionAlgorithmVersion`, recorded only where
    /// per-frame masks are detected with it: a moving camera.  `horizon` is first in the dependency order, so
    /// bumping it takes the merged masks and every keypoint set and every homography with
    /// it, i.e. the entire sequence — a lever for a change that moves masks, not for one
    /// that is output-neutral by its own measurement (8364ff9e, 97928062).
    private static func horizonInputs(_ config: Config) -> [String: String] {
        var inputs: [String: String] = [
            "horizonDetectionEnabled":    str(config.horizonDetectionEnabled),
            "intermediateFormatVersion":  str(intermediateFormatVersion),
            // What the source frames are: a video extracted again in another format must not mix with what was built from the old one.
            "sourceFrameFormat":          "\(config.fileExtension)/\(config.imageBitsPerComponent)",
        ]
        // A static sequence detects no per-frame masks at all — its merge reads the
        // temporal median or the painted reference — so the version means nothing there,
        // and recording it would rebuild a static sequence for a change it never sees.
        if config.horizonDetectionEnabled && config.tripodHeadWasMoving {
            inputs["movingHorizonDetectionAlgorithmVersion"] =
              str(movingHorizonDetectionAlgorithmVersion)
        }
        return inputs
    }

    /// What `FrameHorizonProcessor.createMergedHorizonMask` reads.
    ///
    /// Includes the aligned neighbour count and its per-frame overrides, since those decide
    /// which masks a moving sequence votes over (a static one votes over every frame).  Not
    /// `pixelThreshold`: the mask merge counts every source, where the threshold rejects
    /// nothing.  The override maps are recorded whole and compared frame by frame
    /// (`changedOverrideFrames`).
    private static func mergedHorizonInputs(_ config: Config) -> [String: String] {
        var inputs: [String: String] = [
            "tripodHeadWasMoving":          str(config.tripodHeadWasMoving),
            "hasStaticReferenceHorizon":    str(config.hasStaticReferenceHorizon),
            "numberAlignedNeighborFrames":  str(config.numberAlignedNeighborFrames),
            "alignedNeighborFrameOverrides": str(config.alignedNeighborFrameOverrides),
            "intermediateFormatVersion":     str(intermediateFormatVersion),
        ]

        // A static sequence's merged mask is made by one of two methods (see
        // `Config.useTemporalStaticHorizon`), and they give different masks — on a black
        // ground under the Milky Way, masks 15% of the frame apart.  Recorded with the
        // temporal method's own version, so a change to it rebuilds what it made.
        //
        // Only where the merge actually runs: a painted reference replaces it outright,
        // and recording the method there would rebuild a sequence's keypoints and
        // alignment over a mask nothing reads.
        if !config.tripodHeadWasMoving && !config.hasStaticReferenceHorizon {
            inputs["useTemporalStaticHorizon"] = str(config.useTemporalStaticHorizon)
            if config.useTemporalStaticHorizon {
                inputs["temporalHorizonSampleCount"] = str(config.temporalHorizonSampleCount)
                inputs["temporalHorizonAlgorithmVersion"] =
                  str(TemporalHorizonDetector.algorithmVersion)
            }
        }

        // The reference-horizon passes are moving-sequence only.
        guard config.tripodHeadWasMoving else { return inputs }

        inputs["useReferenceHorizonSmoothing"] = str(config.useReferenceHorizonSmoothing)
        if config.useReferenceHorizonSmoothing {
            inputs["referenceHorizonSmoothingMaxDistance"] =
              str(config.referenceHorizonSmoothingMaxDistance)
        }
        inputs["useReferenceHorizonBrightnessRefinement"] =
          str(config.useReferenceHorizonBrightnessRefinement)
        // Read by both the smoothing and the brightness-refinement passes.
        inputs["referenceHorizonNeighborhoodSize"] = str(config.referenceHorizonNeighborhoodSize)
        inputs["referenceHorizonBrightnessRefinementHistogramBuckets"] =
          str(config.referenceHorizonBrightnessRefinementHistogramBuckets)

        guard config.useReferenceHorizonBrightnessRefinement else { return inputs }

        inputs["referenceHorizonBrightnessRefinementSearchRadius"] =
          str(config.referenceHorizonBrightnessRefinementSearchRadius)
        inputs["horizonSpikeRemovalEnabled"] = str(config.horizonSpikeRemovalEnabled)
        if config.horizonSpikeRemovalEnabled {
            inputs["horizonSpikeMaxWidth"] = str(config.horizonSpikeMaxWidth)
            inputs["horizonSpikeMaxDeviationFraction"] =
              str(config.horizonSpikeMaxDeviationFraction)
            inputs["horizonSpikeWindowHalf"] = str(config.horizonSpikeWindowHalf)
        }
        return inputs
    }

    /// What `FrameAlignmentProcessor.loadOrCreateOCVFeatures` passes to
    /// `ImageAligner.findFeatures` — and, unlike the other two stages, the version of
    /// the code on the far side of that call.  See `detectionAlgorithmVersion` for why
    /// this stage needs one and what bumping it costs.
    ///
    /// `keypointDetectionScale` is recorded even though it is also encoded in the
    /// filename: the filename makes a divisor change invalidate on its own, but a run
    /// that changes several settings at once should still be able to report it.
    private static func keypointInputs(_ config: Config) -> [String: String] {
        [
            "detectionAlgorithmVersion":       str(detectionAlgorithmVersion),
            "keypointDetectionScale":          str(config.keypointDetectionScale),
            "alignmentMaxKeypoints":           str(config.alignmentMaxKeypoints),
            "alignmentSkyHorizonExtension":    str(config.alignmentSkyHorizonExtension),
            "alignmentBaseImageDilateSize":    str(config.alignmentBaseImageDilateSize),
            "alignmentBaseImageThresholdValue": str(config.alignmentBaseImageThresholdValue),
            // Decides whether detection is masked with a horizon at all.
            "horizonDetectionEnabled":         str(config.horizonDetectionEnabled),
        ]
    }

    /// What `FrameAlignmentProcessor`, `HomographyOp` and `AlignmentValidationOp` read.
    ///
    /// The stored homography is fitted to the keypoints and to a particular set of
    /// neighbours, so which neighbours and how many is an input to it.  What only the merges
    /// read — `pixelThreshold`, the static neighbour counts — is `alignedMergeInputs`'s.
    ///
    /// `alignmentNeighborDilateSize` and `alignmentNeighborThresholdValue` are absent on
    /// purpose: they are `Config` fields with a `FocusedField` case each and no reader
    /// anywhere in the pipeline.  Recording a setting nothing consumes would throw away
    /// alignment when it moved, for no change in what came out.
    private static func alignmentInputs(_ config: Config) -> [String: String] {
        var inputs: [String: String] = [
            "tripodHeadWasMoving":           str(config.tripodHeadWasMoving),
            "allowEarthAlignment":           str(config.allowEarthAlignment),
            "numberAlignedNeighborFrames":   str(config.numberAlignedNeighborFrames),
            "alignedNeighborFrameOverrides": str(config.alignedNeighborFrameOverrides),
            // Whether the merge is masked with a horizon, and so whether the sky and the
            // ground are aligned separately at all.
            "horizonDetectionEnabled":       str(config.horizonDetectionEnabled),
            "alignmentAlgorithmVersion":     str(alignmentAlgorithmVersion),
            "intermediateFormatVersion":     str(intermediateFormatVersion),
        ]
        // Only a moving camera with a horizon has a ground to align or not.  A fixed one median
        // merges the static neighbours instead, and reads none of the earth settings.
        if !(config.tripodHeadWasMoving && config.horizonDetectionEnabled) {
            inputs.removeValue(forKey: "allowEarthAlignment")
        }
        // The ground fit's version, where there is a ground fit: see
        // `earthAlignmentAlgorithmVersion`, and `Config.alignsEarth`, which FrameGraphBuilder
        // builds the earth homography ops under.
        if config.alignsEarth {
            inputs["earthAlignmentAlgorithmVersion"] = str(earthAlignmentAlgorithmVersion)
        }
        if HomographyResultsCodable.frameScale(imageWidth: config.imageWidth,
                                               imageHeight: config.imageHeight) > 1
        {
            inputs["frameScaledAlignmentVersion"] = str(frameScaledAlignmentVersion)
        }
        return inputs
    }

    /// What the merges read beyond the homographies they warp by: the outlier threshold the
    /// neighbours are median merged under, the version of the merge code
    /// (`mergeAlgorithmVersion`), the static earth merge's neighbour counts, and
    /// whether the cloud-aware stage runs, and while it does, the version of its code.
    ///
    /// The static counts only where that merge is built: a fixed camera with horizon
    /// detection on.  Its image is in the subtraction and the output.  A change to these
    /// (not to the cloud-aware keys) also discards the earth aligned merge, see
    /// `earthMergeIsStale`.
    ///
    /// It used to be recorded under `alignment`, and only while on, which threw away every
    /// homography — and the horizon consensus fitted along them — to change how the warped
    /// frames are combined.  Recorded here unconditionally: every record written before this
    /// stage existed is given it by `load` (`movingMergeInputsToTheirOwnStage`), so the key
    /// appearing is not a change to any of them.  See `cloudAwareMergeAlgorithmVersion` for
    /// the other key.
    private static func alignedMergeInputs(_ config: Config) -> [String: String] {
        var inputs = [
            "cloudAwareMerge": str(config.cloudAwareMerge),
            "pixelThreshold":  str(config.pixelThreshold),
            "mergeAlgorithmVersion": str(mergeAlgorithmVersion),
        ]
        if !config.tripodHeadWasMoving && config.horizonDetectionEnabled {
            inputs["numberStaticNeighborFrames"] = str(config.numberStaticNeighborFrames)
            inputs["staticNeighborFrameOverrides"] = str(config.staticNeighborFrameOverrides)
        }
        // Whether the star merge left warped ground out, which the composite mask is made to
        // match.  A stored merge recorded "false" (made by a GPU merge before the kernels
        // read the mask) is rebuilt.
        if config.horizonDetectionEnabled {
            inputs["mergeExcludesWarpedGround"] = str(config.starMergeExcludesWarpedGround)
        }
        if config.cloudAwareMerge {
            inputs["cloudAwareMergeAlgorithmVersion"] = str(cloudAwareMergeAlgorithmVersion)
        }
        return inputs
    }

    /// What `HorizonConsensus` reads beyond the stages before it: whether it runs, and the
    /// version of the code.
    ///
    /// Only the camera's motion where it cannot run — a fixed camera, or a run without earth
    /// alignment — so its switch moving there invalidates nothing.  A record from before the
    /// stage existed has no entry for it at all, which counts as no change: the output
    /// already written for such a sequence was composited with its merged masks, and is kept.
    private static func horizonConsensusInputs(_ config: Config) -> [String: String] {
        var inputs: [String: String] = [
            "tripodHeadWasMoving": str(config.tripodHeadWasMoving),
        ]
        guard config.alignsEarth else { return inputs }
        inputs["useHorizonConsensus"] = str(config.useHorizonConsensus)
        if config.useHorizonConsensus {
            inputs["horizonConsensusAlgorithmVersion"] = str(HorizonConsensus.algorithmVersion)
        }
        return inputs
    }

    /// What outlier detection reads.
    ///
    /// `detectionType` picks the blob processor — `FrameOutlierProcessor` reads it from
    /// `constants` rather than from here, but it is `Config` that seeds those (see
    /// `Session.swift` and the gui's `applySettings`), and it is `Config` that persists
    /// it across runs.
    ///
    /// Recorded only for a clean method that has outliers at all: for `.automatic(false)`
    /// no outlier group is ever written, so nothing about their detection can be stale.
    ///
    /// The custom type's steps are not in `Config`: they are read from `customProcessor`, and
    /// recorded as a digest.
    private static func outlierInputs(_ config: Config,
                                      _ customProcessor: CustomBlobProcessor) -> [String: String] {
        var inputs: [String: String] = [
            "cleanMethod": str(config.cleanMethod),
        ]
        guard config.cleanMethod.usesOutliers else { return inputs }

        // The subtraction image outlier detection reloads first is one of the intermediates.
        inputs["intermediateFormatVersion"] = str(intermediateFormatVersion)

        inputs["detectionType"] = config.detectionType.rawValue
        inputs["outlierAlgorithmVersion"] = str(outlierAlgorithmVersion)
        if config.detectionType == .custom {
            inputs["customStepsDigest"] = digest(of: customProcessor.stepsToRun())
        }
        inputs["ignoreLowerPixels"] = str(config.ignoreLowerPixels)
        // The radius of neighbouring frames each group is classified against.
        inputs["numberFinalProcessingNeighborsNeeded"] =
          str(config.numberFinalProcessingNeighborsNeeded)
        // How far the line connector follows neighbours decides which blobs get joined. Recorded
        // only when it is not the default: a record that lacks a key counts as changed, so an unconditional key would throw away every
        // existing temp dir's outliers once. Off the default (including 0, the old unbounded
        // behaviour) it invalidates, and so does returning to the default.
        if config.linearConnectorNeighborHops != Config().linearConnectorNeighborHops {
            inputs["linearConnectorNeighborHops"] = str(config.linearConnectorNeighborHops)
        }
        return inputs
    }

    /// What `FrameAirplaneRemover` reads while writing the finished frame.
    ///
    /// The last stage, so everything upstream cascades into it and only what it reads
    /// *itself* belongs here: how the removed pixels are painted, which layer the frame is
    /// composited from, and the per-frame clean method overrides the user sets from the
    /// right panel.
    private static func outputInputs(_ config: Config) -> [String: String] {
        // The sizes as applied to this frame size, not as stored: a record made before they
        // scaled holds the stored numbers, so it differs only where the applied size does.
        // A code version key would also rebuild frames whose mask did not change.
        let border = config.appliedPaintBorder(width: config.imageWidth,
                                               height: config.imageHeight)
        var inputs: [String: String] = [
            "cleanMethod":                          str(config.cleanMethod),
            "pixelReplacementOverrides":            str(config.pixelReplacementOverrides),
            "outlierGroupPaintBorderPixels":        str(border.radius),
            "outlierGroupPaintBorderInnerWallPixels": str(border.innerWall),
            // Decides whether the sky is composited back over the ground at all.
            "horizonDetectionEnabled":              str(config.horizonDetectionEnabled),
        ]
        // Which layer the sky is composited over — but only where the setting chooses it.
        // A fixed camera never aligns the ground, whatever this says.
        if config.tripodHeadWasMoving && config.horizonDetectionEnabled {
            inputs["allowEarthAlignment"] = str(config.allowEarthAlignment)
        }
        // The quality the output JPEGs are written at, when the user overrode the input's.
        // Absent while unset, so a record written before the setting existed still matches.
        if let quality = config.outputJPEGQuality {
            inputs["outputJPEGQuality"] = str(quality)
        }
        return inputs
    }

    // MARK: - Per-frame overrides

    /// Recorded maps of frame index to a setting for that frame alone.  `differences` leaves
    /// them out; `changedOverrideFrames` compares them frame by frame, so that one frame's
    /// override does not rebuild the sequence.
    static let overrideKeys: Set<String> = [
        "alignedNeighborFrameOverrides", "staticNeighborFrameOverrides",
        "pixelReplacementOverrides",
    ]

    /// An override map as `str` records it, `[3:4,7:selective]`.  Nil for anything else.
    static func parseOverrides(_ recorded: String) -> [Int: String]? {
        guard recorded.hasPrefix("["), recorded.hasSuffix("]") else { return nil }
        var ret: [Int: String] = [:]
        for entry in recorded.dropFirst().dropLast().split(separator: ",") {
            let parts = entry.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, let frameIndex = Int(parts[0]) else { return nil }
            ret[frameIndex] = String(parts[1])
        }
        return ret
    }

    /// The frames whose override differs from `stored`, under each stage that records the
    /// map.  Empty where `staleStages` would say nothing: no record, or another version.
    ///
    /// A map that only one side has, or that cannot be read, is not compared here:
    /// `differences` reports it and the whole stage is stale.
    public func changedOverrideFrames(comparedTo stored: ArtifactInputs?)
      -> [ArtifactStage: Set<Int>]
    {
        guard let stored, stored.version == version else { return [:] }
        let older = stored.inCurrentShape()
        var ret: [ArtifactStage: Set<Int>] = [:]
        for stage in ArtifactStage.allCases {
            guard let mine = stages[stage.rawValue],
                  let theirs = older.stages[stage.rawValue]
            else { continue }
            for key in Self.overrideKeys {
                guard let after = mine[key].flatMap(Self.parseOverrides),
                      let before = theirs[key].flatMap(Self.parseOverrides)
                else { continue }
                let changed = Set(after.keys).union(before.keys)
                  .filter { after[$0] != before[$0] }
                if !changed.isEmpty { ret[stage, default: []].formUnion(changed) }
            }
        }
        return ret
    }

    /// The frames whose artifacts of each stage the changed overrides reach.
    ///
    /// A clean method is read only by its frame's output, and a static neighbour count by its
    /// frame's merge and what follows.  An aligned neighbour count changes its frame's
    /// alignment.  On a moving camera with horizon detection it also decides which masks that
    /// frame's merged horizon votes over, and its keypoints are masked with that: so every
    /// frame that aligns against it (`alignmentNeighbours`) has a homography fitted to
    /// keypoints that are rebuilt, and is re-aligned too.
    public func framesAffectedByOverrides(
      comparedTo stored: ArtifactInputs?,
      alignmentNeighbours: [Int: [Int]]
    ) -> [ArtifactStage: Set<Int>] {
        let changed = changedOverrideFrames(comparedTo: stored)
        var ret: [ArtifactStage: Set<Int>] = [:]
        func add(_ frames: Set<Int>, to stages: [ArtifactStage]) {
            guard !frames.isEmpty else { return }
            for stage in stages { ret[stage, default: []].formUnion(frames) }
        }

        add(changed[.output] ?? [], to: ArtifactStage.output.andDownstream)
        add(changed[.alignedMerge] ?? [], to: ArtifactStage.alignedMerge.andDownstream)

        var aligned = (changed[.alignment] ?? []).union(changed[.mergedHorizon] ?? [])
        if stages[ArtifactStage.mergedHorizon.rawValue]?["tripodHeadWasMoving"] == Self.str(true),
           stages[ArtifactStage.alignment.rawValue]?["horizonDetectionEnabled"] == Self.str(true)
        {
            add(aligned, to: [.mergedHorizon, .keypoints])
            let rekeyed = aligned
            for (frameIndex, neighbours) in alignmentNeighbours
              where neighbours.contains(where: rekeyed.contains)
            {
                aligned.insert(frameIndex)
            }
        }
        add(aligned, to: ArtifactStage.alignment.andDownstream)
        return ret
    }

    /// Whether anything at all, sequence-wide or for single frames, differs from `stored`.
    func hasChanges(comparedTo stored: ArtifactInputs?) -> Bool {
        !staleStages(comparedTo: stored).isEmpty
          || !changedOverrideFrames(comparedTo: stored).isEmpty
    }

    // MARK: - Comparison

    /// Keys that were added to a stage's inputs after records already existed on disk.  When the stored record lacks one, it
    /// is skipped by `differences`, or every existing sequence would be rebuilt once on upgrade just for the key appearing.
    /// Add a key here when a new input is recorded that an old record could not have had.
    static let keysAddedLater: Set<String> = ["sourceFrameFormat", "outlierAlgorithmVersion",
                                              "customStepsDigest"]

    /// For a key in `keysAddedLater` that is a code version: what a record lacking it was made with.  Such a record is
    /// skipped only while the current value is still this one, so raising the version reaches it too.
    static let valuesAssumedWhenMissing: [String: String] = ["outlierAlgorithmVersion": "1"]

    /// Keys a stage used to record and no longer does.  A stored record that still has one
    /// where the current record does not is not a change, or every existing sequence would be
    /// rebuilt once on upgrade just for the key leaving.  A key that moved to another stage is
    /// carried there by `inCurrentShape` first, so its value is still compared.
    static let retiredKeys: [ArtifactStage: Set<String>] = [
        // the legacy detector's mode flag and search settings, and before them its edge ones
        .horizon: ["useCannyForHorizonDetection", "cannyMinThreshold",
                   "cannyMaxThreshold", "cannyUseL2Gradient", "useCombinedHorizonDetection",
                   "horizonSearchCropBounds", "horizonSearchCropCount1", "horizonSearchCropCount2",
                   "horizonSearchNarrowingRange", "horizonSearchSize",
                   "dpHorizonSmoothnessLambdaValues", "dpHorizonSobelWeightValues",
                   "dpHorizonCannyWeightValues"],
        .mergedHorizon: ["pixelThreshold", "numberStaticNeighborFrames",
                         "staticNeighborFrameOverrides"],
        .keypoints: ["alignmentGroundHorizonExtension"],
        // `allowEarthAlignment` is only recorded where it is read (a moving camera with a
        // horizon); leaving that state changes a recorded key of its own.
        .alignment: ["homographySmoothingEpsilon", "pixelThreshold",
                     "numberStaticNeighborFrames", "staticNeighborFrameOverrides",
                     "allowEarthAlignment"],
        .output: ["allowEarthAlignment"],
        // a fixed camera's counts, carried over from the alignment of a record whose current
        // one builds no static earth merge
        .alignedMerge: ["numberStaticNeighborFrames", "staticNeighborFrameOverrides"],
    ]

    /// Settings the merges read that older records kept under `alignment`.
    static let keysMovedToTheMergeStage = [
        "pixelThreshold", "numberStaticNeighborFrames", "staticNeighborFrameOverrides",
    ]

    /// The indices of the input frames that are still under the same name as in `other` but whose size or modification
    /// time differ, in frame order.  Stops at the first name that differs: past it the indices no longer line up.
    public func changedInputFrames(comparedTo other: ArtifactInputs) -> [Int] {
        guard let new = inputFrames, let old = other.inputFrames else { return [] }
        var ret: [Int] = []
        for i in 0..<min(old.count, new.count) {
            guard old[i].name == new[i].name else { break }
            guard let s0 = old[i].size, let m0 = old[i].mtime,
                  let s1 = new[i].size, let m1 = new[i].mtime,
                  s0 != s1 || m0 != m1 else { continue }
            ret.append(i)
        }
        return ret
    }

    /// Which recorded settings differ from `other`, per stage, as
    /// `"name 2000 -> 3000"` strings ready for a log line.
    ///
    /// The per-frame override maps are not here: see `changedOverrideFrames`.
    ///
    /// A stage missing from either side yields no differences: that is the shape of an
    /// older record, and a stage that was never recorded is not evidence of a change.
    /// Compare via `staleStages(comparedTo:)` rather than reading this directly, so the
    /// version check and the downstream cascade are not skipped.
    public func differences(from other: ArtifactInputs) -> [ArtifactStage: [String]] {
        var ret: [ArtifactStage: [String]] = [:]
        // Here as well as in `load`: `PartialBuilds` decodes its records without it.
        let older = other.inCurrentShape()
        for stage in ArtifactStage.allCases {
            guard let mine = stages[stage.rawValue],
                  let theirs = older.stages[stage.rawValue]
            else { continue }

            // Settings that moved come before settings that merely started or stopped
            // being recorded.  That ordering carries real information: because the input
            // sets branch on mode, flipping one mode flag makes a dozen settings appear
            // at once, and the flag is the only one of the thirteen that explains
            // anything.  Reported in this order, the cause reads first.
            var moved: [String] = []
            var appearedOrLeft: [String] = []
            for key in Set(mine.keys).union(theirs.keys).sorted() {
                var before = theirs[key]
                let after = mine[key]
                // A record written before this key existed does not say what it was: not evidence of a change,
                // unless the key is a code version, where it was the first one.
                if before == nil, Self.keysAddedLater.contains(key) {
                    guard let assumed = Self.valuesAssumedWhenMissing[key] else { continue }
                    before = assumed
                }
                // A record made by the legacy detector has no version of this one.  Its masks are kept.
                if before == nil, stage == .horizon, key == "movingHorizonDetectionAlgorithmVersion",
                   theirs["useCombinedHorizonDetection"] == "false" { continue }
                guard before != after else { continue }
                if Self.overrideKeys.contains(key),
                   before.flatMap(Self.parseOverrides) != nil,
                   after.flatMap(Self.parseOverrides) != nil
                { continue }
                if after == nil, Self.retiredKeys[stage]?.contains(key) == true { continue }
                let described = "\(key) \(before ?? "<unset>") -> \(after ?? "<unset>")"
                if before != nil, after != nil {
                    moved.append(described)
                } else {
                    appearedOrLeft.append(described)
                }
            }
            let changes = moved + appearedOrLeft
            if !changes.isEmpty { ret[stage] = changes }
        }
        if let new = inputFrames, let old = other.inputFrames {
            var common = 0
            while common < min(old.count, new.count), old[common].name == new[common].name {
                common += 1
            }
            if common < min(old.count, new.count) {
                ret[.keypoints, default: []].append(
                  "input frames: frame \(common) was \(old[common].name), now " +
                  "\(new[common].name) (\(old.count) -> \(new.count) frames)")
            }
            let changed = changedInputFrames(comparedTo: other)
            if let first = changed.first {
                ret[.horizon, default: []].append(
                  "input frame contents changed for \(changed.count) frame(s), first \(new[first].name)")
            }
        }
        return ret
    }

    /// The stages whose artifacts `stored` can no longer be trusted for, including
    /// everything downstream of each change.
    ///
    /// Nil `stored`, or a record from a different `version`, yields no stale stages.
    /// That is the deliberate choice for the sequences that already exist on disk: they
    /// have no record, and treating "I cannot tell" as "everything is stale" would make
    /// upgrading star silently reprocess every sequence anyone still has temp files for.
    /// The cost is that a setting changed *before* this ever ran is not caught, which is
    /// exactly the behaviour those sequences have today.
    public func staleStages(comparedTo stored: ArtifactInputs?) -> Set<ArtifactStage> {
        guard let stored else { return [] }
        guard stored.version == version else {
            Log.i("artifact input record is version \(stored.version), this star writes " +
                  "\(version) — treating it as absent rather than as a change, so nothing " +
                  "is invalidated on the strength of a format difference alone")
            return []
        }
        var stale: Set<ArtifactStage> = []
        for stage in differences(from: stored).keys {
            stale.formUnion(stage.andDownstream)
        }
        return stale
    }

    /// Whether the earth aligned merge made under `stored` has to be discarded, for every
    /// frame, along with the star aligned one: something both merges read has changed, not only the cloud-aware
    /// stage, which the earth merge never runs.
    public func earthMergeIsStale(comparedTo stored: ArtifactInputs?) -> Bool {
        guard let stored, stored.version == version,
              let changes = differences(from: stored)[.alignedMerge]
        else { return false }
        return changes.contains { change in
            (Self.keysMovedToTheMergeStage + ["mergeAlgorithmVersion"])
              .contains { change.hasPrefix("\($0) ") }
        }
    }

    // MARK: - Persistence

    /// Where the record lives, next to the artifacts it describes.
    public static func filename(inTempOutputPath tempOutputPath: String) -> String {
        "\(tempOutputPath)/artifact_inputs.json"
    }

    /// Read the record for this run's temp output, or nil when there is none to read.
    ///
    /// An unreadable or unparseable file is nil too: it means the same thing here as an
    /// absent one — no trustworthy record of what these artifacts were built with — and
    /// failing the run over it would be worse than not invalidating.
    public static func load(fromTempOutputPath tempOutputPath: String) -> ArtifactInputs? {
        let path = filename(inTempOutputPath: tempOutputPath)
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            return try JSONDecoder().decode(ArtifactInputs.self, from: data)
              .inCurrentShape()
        } catch {
            Log.w("could not read \(path): \(error) — treating it as absent")
            return nil
        }
    }

    /// A record written before `alignedMerge` existed, in the shape that stage's inputs
    /// would have had: `cloudAwareMerge` taken out of `alignment`, where it was recorded only
    /// while on, and put in a stage of its own, `false` where it was absent.
    ///
    /// Left as it was, such a record would cost twice.  Its `alignment` still holds the key
    /// the current one no longer does, which reads as a change and re-aligns the whole
    /// sequence once for nothing; and it has no `alignedMerge` at all, which reads as no
    /// change whatever the flag now says (a stage missing from either side is skipped), so
    /// turning the cloud-aware merge on would not redo a single merge.  Moved, it compares
    /// as the record it would have been, and only the merge follows the flag.
    func movingMergeInputsToTheirOwnStage() -> ArtifactInputs {
        guard stages[ArtifactStage.alignedMerge.rawValue] == nil,
              var alignment = stages[ArtifactStage.alignment.rawValue]
        else { return self }
        let merge = ["cloudAwareMerge":
                       alignment.removeValue(forKey: "cloudAwareMerge") ?? Self.str(false)]
        var moved = stages
        moved[ArtifactStage.alignment.rawValue] = alignment
        moved[ArtifactStage.alignedMerge.rawValue] = merge
        return ArtifactInputs(version: version, stages: moved, inputFrames: inputFrames)
    }

    /// A stored record with each setting under the stage that records it now.
    func inCurrentShape() -> ArtifactInputs {
        let record = movingMergeInputsToTheirOwnStage()
        guard var alignment = record.stages[ArtifactStage.alignment.rawValue],
              var merge = record.stages[ArtifactStage.alignedMerge.rawValue]
        else { return record }
        for key in Self.keysMovedToTheMergeStage {
            guard let value = alignment.removeValue(forKey: key) else { continue }
            if merge[key] == nil { merge[key] = value }
        }
        var moved = record.stages
        moved[ArtifactStage.alignment.rawValue] = alignment
        moved[ArtifactStage.alignedMerge.rawValue] = merge
        return ArtifactInputs(version: version, stages: moved, inputFrames: inputFrames)
    }

    /// Persist this record, overwriting any existing one.
    ///
    /// Sorted keys and pretty printing on purpose: this file is meant to be readable,
    /// and a stable key order makes `diff` between two runs' records useful.
    public func save(toTempOutputPath tempOutputPath: String) throws {
        let path = Self.filename(inTempOutputPath: tempOutputPath)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        StarCore.mkdir(tempOutputPath)
        // atomically: a crash part way through a plain write left a torn record, which reads as
        // absent and so invalidates nothing and rebuilds nothing, for the whole temp dir
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        Log.d("wrote \(path)")
    }

    // MARK: - Value formatting

    /// The steps a custom run would execute, in order with their parameters; a disabled step is not among them, so
    /// disabling one changes this and editing a disabled one does not.  Sorted keys, so the same steps give the same
    /// digest in every run.
    private static func digest(of steps: [BlobProcessingType]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            return HorizonSubmissionBuilder.sha256Hex(try encoder.encode(steps))
        } catch {
            Log.w("could not encode the custom detection steps: \(error)")
            return "unencodable"
        }
    }

    /// One place that turns a setting into its recorded form, so a value cannot be
    /// written one way and compared another.
    ///
    /// `%.10g` for Doubles: enough digits to separate any two settings a user could
    /// mean, few enough that the same number never records two ways because it arrived
    /// via different arithmetic.
    private static func str(_ value: Bool) -> String { value ? "true" : "false" }
    private static func str(_ value: Int) -> String { "\(value)" }
    private static func str(_ value: Double) -> String { String(format: "%.10g", value) }
    private static func str(_ values: [Int]) -> String {
        "[" + values.map { str($0) }.joined(separator: ",") + "]"
    }
    private static func str(_ values: [Double]) -> String {
        "[" + values.map { str($0) }.joined(separator: ",") + "]"
    }
    /// Sorted by key so an unordered dictionary cannot record two ways.
    private static func str(_ values: [Int: Int]) -> String {
        "[" + values.keys.sorted().map { "\($0):\(values[$0]!)" }.joined(separator: ",") + "]"
    }

    /// Spelled here rather than taken from `String(describing:)`, which is a debug
    /// description and free to change with the compiler — this string is compared against
    /// one written by an earlier version of star.
    private static func str(_ value: CleanMethod) -> String {
        switch value {
        case .automatic(let selective): return "automatic(\(str(selective)))"
        case .selective:                return "selective"
        case .dirty:                    return "dirty"
        }
    }

    private static func str(_ values: [Int: CleanMethod]) -> String {
        "[" + values.keys.sorted()
                .map { "\($0):\(str(values[$0]!))" }
                .joined(separator: ",") + "]"
    }
}

/// What each finished image of one frame was made from, so that decisions stored after it was
/// written (an edit, then a forced quit before the delayed save) show the frame as edited.
///
/// Its own small file in the frame's outlier directory, not `artifact_inputs.json`: that one
/// is per sequence, and frames render concurrently.  An output with no record was made by an
/// older star and is taken as it is.
///
/// Synchronous, because `FrameAirplaneRemover.init` and the sequence survey both ask.
public struct OutputDecisions: Sendable {

    public struct Entry: Codable, Sendable, Equatable {
        /// The groups the render treated specially: painted over for selective, restored
        /// from the original for automatic with outliers.
        public var ids: [UInt16]
        /// Sizes of `outliers.bin` and `dust.bin`.  Sizes, not hashes: the blobs are written
        /// in no particular order, and only adding, removing or cutting groups changes them.
        public var outlierBytes: Int?
        public var trashBytes: Int?
    }

    static let filename = "output_decisions.json"

    let frameDir: String

    public init(frameIndex: Int, config: Config) {
        self.frameDir = "\(config.outlierOutputDirname)/\(frameIndex)"
    }

    private var path: String { "\(frameDir)/\(Self.filename)" }

    var paintDataPath: String { "\(frameDir)/\(OutlierGroups.outlierGroupPaintJsonFilename)" }

    /// An entry for a render that treats `ids` specially, made from the groups on disk now.
    func entry(ids: [UInt16]) -> Entry {
        Entry(ids: ids.sorted(),
              outlierBytes: size(of: BlobBinarySaver.outlierBinaryFilename),
              trashBytes: size(of: BlobBinarySaver.trashBinaryFilename))
    }

    private func size(of name: String) -> Int? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: "\(frameDir)/\(name)")
        return (attributes?[.size] as? NSNumber)?.intValue
    }

    private func entries() -> [String: Entry] {
        guard let data = FileManager.default.contents(atPath: path) else { return [:] }
        return (try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]
    }

    /// Records what the image of `type` was made from; nil forgets it.
    func record(_ entry: Entry?, for type: FrameViewMode) {
        var all = entries()
        if entry == nil, all[type.rawValue] == nil { return }
        all[type.rawValue] = entry
        do {
            mkdir(frameDir)
            try JSONEncoder().encode(all).write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            Log.w("could not record what \(type) was made from in \(path): \(error)")
        }
    }

    /// True when the stored decisions or groups are no longer what the output of
    /// `cleanMethod` was made from.  False whenever that cannot be told.
    func isStale(cleanMethod: CleanMethod) -> Bool {
        let type: FrameViewMode
        let selection: FrameAirplaneRemover.RemovalMaskSelection
        switch cleanMethod {
        case .selective:
            type = .selectiveProcessed
            selection = .remove
        case .automatic(true):
            type = .autoSelectiveProcessed
            selection = .keep
        case .automatic, .dirty:
            return false
        }
        guard let recorded = entries()[type.rawValue],
              let outlierBytes = size(of: BlobBinarySaver.outlierBinaryFilename)
        else { return false }

        if outlierBytes != recorded.outlierBytes ||
             size(of: BlobBinarySaver.trashBinaryFilename) != recorded.trashBytes
        {
            return true
        }

        // Only decisions that are stored can disagree.  A render can use classifier decisions
        // that are never saved (writeOutlierGroupFiles off), and a client that later loads the
        // groups then writes a file without them.
        guard let stored = try? OutlierGroups.decodeOutlierGroupPaintData(from: paintDataPath)
        else { return false }
        let used = Set(recorded.ids)
        return stored.contains { id, reason in selection.covers(reason) != used.contains(id) }
    }
}
