import Foundation
import logging

/// How far a previous run got on a sequence, read off what it left on disk.
///
/// Taken once, when the sequence is opened, and not updated afterwards — the name says so.
/// A run started from the modal this feeds reports itself through `ProcessingModalView`,
/// which measures live operations; this is the other question, asked before there are any.
public struct SequenceProgress: Equatable, Sendable {

    /// The sequence directory's name, so the panel can say which sequence it is describing.
    public let sequenceName: String

    public let frameCount: Int

    /// Frames whose finished output image is already written.  The headline number, and the
    /// one that decides whether there is anything left to do: it is exactly the test
    /// `MergeOp` skips on, so a sequence where this equals `frameCount` builds no merges.
    public let framesComplete: Int

    /// One entry per step a run under this configuration would take, in the order
    /// `ProcessingSteps.types` gives them.
    public let steps: [ProcessingStepProgress]

    /// The stages whose artifacts on disk were made by other settings, or by an older
    /// version of star's code, than this one would use (`ArtifactInputs.staleStages`).  The
    /// next run throws them away and makes them again, so they are not counted as done:
    /// with any stage stale the output frames go too, and a sequence whose every frame is
    /// written is not finished after all.
    public let staleStages: Set<ArtifactStage>

    public init(sequenceName: String, frameCount: Int, framesComplete: Int,
                steps: [ProcessingStepProgress], staleStages: Set<ArtifactStage> = []) {
        self.sequenceName = sequenceName
        self.frameCount = frameCount
        self.framesComplete = framesComplete
        self.steps = steps
        self.staleStages = staleStages
    }

    /// Work is on disk that the next run will redo, because a setting or star itself changed
    /// since it was made.
    public var needsRebuild: Bool { !staleStages.isEmpty }

    /// Nothing at all has been done to this sequence yet.
    ///
    /// Over every step rather than over `framesComplete`, because the steps are where the
    /// hours go: a sequence with all its keypoints detected and no frames merged has had
    /// most of the work done to it, and calling that "not started" would invite the user to
    /// throw it away.
    public var isUntouched: Bool { steps.allSatisfy { $0.completed == 0 } }

    /// Every frame has its output written, so a run would have nothing to merge.
    ///
    /// Deliberately not "every step is full": the alignment steps are the ones whose
    /// artifacts a changed setting throws away, and a sequence can be finished and still
    /// be missing the keypoint files whose results were folded into it long ago.  What the
    /// user asked for is the finished frames, and those are on disk or they are not.
    public var isComplete: Bool { frameCount > 0 && framesComplete >= frameCount }
}

/// Reads `SequenceProgress` off the disk, and does the arithmetic that turns "how many
/// frames have this artifact" into the bars the panel draws.
///
/// Split from the view for the same reason `ProcessingSteps` is: this is the part that can
/// be wrong without looking wrong.
public enum SequenceProgressSurvey {

    /// One bar per step, with the frames whose artifact is already present at the finished
    /// end of it and the rest of the sequence behind them.
    ///
    /// `alreadyDone` and `queued` rather than `done` and `queued` because nothing here is
    /// this run's work — no run has started — and that is the distinction
    /// `ProcessingStepProgress` draws between the two.
    ///
    /// A step missing from `framesOnDisk` gets a bar at zero rather than no bar at all: it
    /// is a step this configuration takes, and the count of what it has finished is a
    /// number the survey went and looked for.
    public static func steps(
      for types: [OperationType],
      frameCount: Int,
      framesOnDisk: [OperationType: Int]
    ) -> [ProcessingStepProgress] {
        types.map { type in
            let done = min(max(0, framesOnDisk[type] ?? 0), frameCount)
            return ProcessingStepProgress(
              type: type,
              queued: frameCount - done,
              running: 0,
              done: 0,
              alreadyDone: done
            )
        }
    }

    /// Survey a loaded sequence.
    ///
    /// Every per-frame question is one `stat` — the same predicates `FrameGraphBuilder`
    /// surveys with before it decides which operations to build, for the same reason: the
    /// alternative is to answer "has this already been done?" by doing it (see the note on
    /// `FrameAirplaneRemover`'s predicates).  At ~6us each a 1300 frame sequence costs
    /// tens of milliseconds, which is why this can run on the way in.
    ///
    /// Takes what is on disk at face value, except where the record of what it was made with
    /// (`ArtifactInputs`) says the next run will throw it away: a run started afterwards
    /// deletes every stage whose recorded inputs differ from the current ones
    /// (`FrameGraphBuilder.invalidateStaleArtifacts`), and those count as not done here.
    /// The settings are the ones in the config file just opened, so a difference is star's
    /// own code having changed — a new algorithm version — or a file edited by hand.
    public static func survey(
      frames: [FrameAirplaneRemover],
      config: Config,
      homographyDatabase: HomographyDatabase
    ) async -> SequenceProgress {
        // As the run will see it: `FrameGraphBuilder` repairs the flag before it plans.
        let config = StaticReferenceHorizon.repaired(config)
        let types = ProcessingSteps.types(for: config)
        var framesOnDisk: [OperationType: Int] = [:]

        // What the next run will throw away is not done: whole stages, and the single
        // frames a per-frame override reaches.
        var inputFrames: [InputFrame]? = nil
        if let seq = frames.first?.imageAccessor.imageSequence {
            inputFrames = await InputFrames.read(seq)
        }
        let current = ArtifactInputs.current(from: config, inputFrames: inputFrames)
        let stored = ArtifactInputs.load(fromTempOutputPath: config.tempOutputPath)
        let stale = current.staleStages(comparedTo: stored)
        var neighbours: [Int: [Int]] = [:]
        if !current.changedOverrideFrames(comparedTo: stored).isEmpty {
            for frame in frames {
                neighbours[frame.frameIndex] = await frame.getAlignmentFrameIndices()
            }
        }
        let overridden = current.framesAffectedByOverrides(comparedTo: stored,
                                                           alignmentNeighbours: neighbours)
        func framesToRedo(_ type: OperationType) -> Set<Int> {
            overridden.reduce(into: []) { ret, entry in
                if entry.key.operationTypes.contains(type) { ret.formUnion(entry.value) }
            }
        }

        func count(_ type: OperationType,
                   _ isOnDisk: (FrameAirplaneRemover) -> Bool)
        {
            guard types.contains(type) else { return }
            let redone = framesToRedo(type)
            framesOnDisk[type] = frames.filter {
                !redone.contains($0.frameIndex) && isOnDisk($0)
            }.count
        }

        count(.horizon)        { $0.horizonDetectionIsDone(config: config) }
        // Per frame, even for a static sequence, where one merge op produces the mask for
        // the whole sequence and hard-links it to every frame.  The question here is how
        // much of the sequence has a merged horizon, not how many operations ran.
        count(.mergedHorizon)  { $0.horizonMergeIsDone(config: config) }
        count(.starKeypoints)  { $0.keypointsExistOnDisk(ofType: .starAligned, config: config) }
        count(.earthKeypoints) { $0.keypointsExistOnDisk(ofType: .earthAligned, config: config) }
        count(.horizonConsensus) {
            HorizonConsensusStore.exists(frameIndex: $0.frameIndex, config: config)
        }
        count(.outliers)       { $0.outliersExistOnDisk(config: config) }
        count(.merge) {
            $0.outputFileExistsOnDisk() && !$0.outputPredatesDecisions(config: config)
        }

        // The two alignment steps keep their results in one database for the whole
        // sequence rather than a file per frame, so they are surveyed with a query each.
        let sequenceIndices = Set(frames.map(\.frameIndex))
        let alignmentSteps: [(OperationType, HomographyDatabase.HomographyType)] =
          [(.starHomography, .star), (.earthHomography, .earth)]
        for (type, stored) in alignmentSteps where types.contains(type) {
            do {
                let indices = try await homographyDatabase.storedFrameIndices(type: stored)
                framesOnDisk[type] = indices.intersection(sequenceIndices)
                  .subtracting(framesToRedo(type)).count
            } catch {
                // Unreadable is not the same as absent, and neither is worth failing an
                // open over: the bar sits at zero and the run recomputes, which is what
                // would happen anyway.
                Log.w("could not survey stored \(stored.rawValue) homographies: \(error)")
            }
        }

        for stage in stale {
            for type in stage.operationTypes { framesOnDisk[type] = 0 }
        }
        if !stale.isEmpty {
            Log.i("opened sequence will rebuild \(stale.map(\.rawValue).sorted()): what it " +
                  "was made with has changed since")
        }

        return SequenceProgress(
          sequenceName: config.imageSequenceDirname,
          frameCount: frames.count,
          framesComplete: framesOnDisk[.merge] ?? 0,
          steps: steps(for: types, frameCount: frames.count, framesOnDisk: framesOnDisk),
          staleStages: stale
        )
    }
}

extension ArtifactStage {
    /// The processing steps whose artifacts this stage is.
    public var operationTypes: [OperationType] {
        switch self {
        case .horizon:          [.horizon]
        case .mergedHorizon:    [.mergedHorizon]
        case .keypoints:        [.starKeypoints, .earthKeypoints]
        case .alignment:        [.starHomography, .earthHomography]
        case .horizonConsensus: [.horizonConsensus]
        // No step of its own: the merge runs inside the outlier and output steps, which
        // follow it and so are stale with it.
        case .alignedMerge:     []
        case .outliers:         [.outliers]
        case .output:           [.merge]
        }
    }
}
