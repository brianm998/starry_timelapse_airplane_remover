import Foundation
import logging
import StarCppBridge

public let frameGraphBuilder = FrameGraphBuilder()

public enum OperationType: String, CaseIterable, Sendable {
    case preview
    case horizon
    case mergedHorizon
    case starKeypoints = "star kp"
    case earthKeypoints = "earth kp"
    case starHomography = "star align"
    case earthHomography = "earth align"
    case alignmentValidation
    case horizonConsensus
    case outliers
    case merge
}

extension OperationType {
    /// Multiplier applied to `Config.workingFrameBytes` to estimate how much memory this
    /// operation type needs.
    ///
    /// Every non-zero value here is a FALLBACK: FrameGraphBuilder passes the
    /// corresponding `Config` value explicitly at each construction site, so these only
    /// apply to an op built without one. They are kept at or above the config defaults so
    /// that path can never be quietly cheaper than the gated one.
    ///
    /// 0 means the op works on small data — homographies, validation — and needs no
    /// reservation. Note the homography ops can still run keypoint detection on a cache
    /// miss; that path gates itself rather than relying on this (see
    /// `FrameAlignmentProcessor.loadOrCreateOCVFeatures(of:selfGating:)`).
    ///
    /// The per-case notes live with the config properties these mirror, since that is
    /// where the measurements are recorded.
    var memoryMultiplier: UInt64 {
        switch self {
        case .preview:             return 2
        // Fallbacks only — FrameGraphBuilder passes config.effectiveHorizonMemoryMultiplier()
        // explicitly.  Not 7, the config default: that default is only honest at 24MP and
        // up, because a horizon op's cost is mostly fixed rather than per-pixel and the
        // config applies a byte floor (horizonReservationFloorMB) to cover the small end.
        // A fallback cannot see the frame size, so it cannot apply a floor, and takes the
        // worst measured ratio instead — 12.3x, at 6MP, rounded up.
        case .horizon:             return 13
        case .mergedHorizon:       return 13
        // Fallback only — FrameGraphBuilder always passes effectiveKeypointMemoryMultiplier()
        // explicitly when building KeypointOps.  Kept in step with that default (42,
        // measured) so this cannot become a stale second opinion.
        case .starKeypoints:       return 42
        case .earthKeypoints:      return 42
        case .starHomography:      return 0
        case .earthHomography:     return 0
        case .alignmentValidation: return 0
        // Unused — `HorizonConsensusOp` reserves nothing as an op, and its shared build and
        // its drawing reserve what they decode while they decode it.
        case .horizonConsensus:    return 2
        // Fallbacks only — FrameGraphBuilder passes config.effective*MemoryMultiplier
        // explicitly, with the frame's actual neighbour counts.  These are the config
        // defaults (9 and 6) plus the largest residentBuildExtraMultiplier those defaults
        // can produce (numberStaticNeighborFrames - 1 = 15): a fallback can see neither
        // the frame size nor the neighbour counts, so it assumes the worst of both — no
        // merge inside the op streams, and every neighbour is present.  Not counting the
        // cloud-aware stage's one extra frame (Config.residentBuildExtraMultiplier): that
        // is a margin on the explicit figure, which is always what is passed.
        case .outliers:            return 24
        case .merge:               return 21
        }
    }
}

public enum OperationState: String, CaseIterable, Sendable {
    case queued
    case running
    case done
}

// uses OperationQueues to allow processing with dependencies and configurable max processing
public final actor FrameGraphBuilder {

    // MARK: Queues (user adjustable)
    let queue = OperationQueue()

    // Dedicated queue for preview/thumbnail ops so they are never blocked
    // behind heavy frame-processing operations that fill the main queue slots.
    let previewQueue = OperationQueue()

    // Where `FrameAvailableOp`s wait for a video's frames to be extracted.  Its own, unbounded queue: a wait on ffmpeg must not
    // take one of the frame queue's slots.
    let frameAvailabilityQueue = OperationQueue()

    // Every cancel goes through this, so no cancelled operation is freed while one it depends on is still running (it crashes
    // the Linux and Windows Foundation otherwise; see `CancelledOperationKeeper`).
    let cancelledOperations = CancelledOperationKeeper()

    let keypointLimiter = KeypointLimiter(max: max(1, ProcessInfo.processInfo.processorCount / 2))

    public init(trimGPUPools: @escaping @Sendable () -> Void = { GPUOps.trimTexturePool() }) {
        self.trimGPUPools = trimGPUPools
        queue.name = "operations"
        previewQueue.name = "previews"
        previewQueue.maxConcurrentOperationCount = 3
        frameAvailabilityQueue.name = "frame availability"
    }

    var configManager: ConfigManager? = nil

    // MARK: - GPU pools

    /// Empties the GPU resource pools. Replaced by tests.
    private let trimGPUPools: @Sendable () -> Void
    private var idleTrimPending = false

    /// Empty the GPU pools now if no run is using them, else as soon as none is. Called when a run
    /// ends however it ends, and by a client closing a sequence: what the pools hold between
    /// frames of a run is memory an idle app has no use for.
    public func trimGPUPoolsWhenIdle() {
        if trimGPUPoolsIfIdle() || idleTrimPending { return }
        idleTrimPending = true
        Task {
            // polled, like `cancelAllOperationsAndWait`: a cancelled operation runs on for a while
            while !trimGPUPoolsIfIdle() { try? await Task.sleep(for: .milliseconds(200)) }
            idleTrimPending = false
        }
    }

    /// For a completion op. A `@Sendable` closure so that capturing it does not tie the completion,
    /// and the caller's closure it runs, to this actor.
    private var trimAfterRun: @Sendable () async -> Void {
        { await self.trimGPUPoolsAfterRun() }
    }

    /// An aborted run reports while the operations it has just cancelled are still on their way
    /// out, so the report waits (a few seconds at most) for them and can follow an emptied pool.
    /// Only for cancelled ones: a report is never held for a run that is still going.
    private func trimGPUPoolsAfterRun() async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !trimGPUPoolsIfIdle() {
            let blockers = blockingOperations
            guard !blockers.isEmpty, blockers.allSatisfy(\.isCancelled),
                  ContinuousClock.now < deadline
            else { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        // trims now, or leaves it to the poll
        trimGPUPoolsWhenIdle()
    }

    /// The operations that may still be using the GPU pools. A completion op only reports, and may
    /// still be on the queue while it does.
    private var blockingOperations: [Operation] {
        queue.operations.filter { !$0.isFinished && !($0 is GraphCompletionOp) }
    }

    @discardableResult
    private func trimGPUPoolsIfIdle() -> Bool {
        // a build that has enqueued is covered by its operations; only one still being set up is not
        guard buildsInProgress == buildsEnqueued, blockingOperations.isEmpty
        else { return false }
        trimGPUPools()
        return true
    }

    public func set(configManager: ConfigManager) async {
        // Called again for every session opened, run started and sequence loaded, usually with the
        // manager it already has. Each call used to add another update callback to that manager,
        // so a long-lived one ended up applying every config change to this builder once per call
        // so far, and a manager the builder had moved on from kept applying ITS config to it.
        let alreadyRegistered = self.configManager === configManager
        self.configManager = configManager
        self.update(from: await configManager.config())
        guard !alreadyRegistered else { return }
        await configManager.onUpdate { [weak self, weak configManager] config in
            Task {
                await self?.apply(config, from: configManager)
            }
        }
    }

    /// An update from `manager`, applied only while it is still the builder's own.
    private func apply(_ config: Config, from manager: ConfigManager?) {
        guard let manager, manager === configManager else { return }
        update(from: config)
    }

    public func update(from config: Config) {
        // Every per-resource limit, live: CPU/IO/GPU gates, QoS, I/O policy. The queue
        // below is wide by design — memory decides how much is in flight.
        ResourceControl.apply(config)
        Task {
            await ResourceGovernor.shared.configure(for: config)
            await ResourceGovernor.shared.start()
        }
        queue.maxConcurrentOperationCount = config.pipelineDepth
        applyKeypointLimit(from: config, context: "configure")

        Task {
            await MemoryMonitor.shared.configure(budgetFraction: config.effectiveMemoryFraction)
            await keypointCache.configure(maxBytes: config.keypointCacheMaxMB * 1024 * 1024)
            await finalHorizonMaskBudget.configure(
              limit: FinalHorizonMaskBudget.limit(
                forConcurrency: config.frameConcurrency))
        }
    }

    /// Apply the keypoint concurrency cap, and say which term decided it.
    ///
    /// Called both when the config is set and again when the graph is built, since the
    /// config can change in between. One implementation for both, so the two cannot
    /// disagree — they previously computed the same thing twice with slightly different
    /// arithmetic.
    private func applyKeypointLimit(from config: Config, context: String) {
        let kc = config.keypointConcurrency(
          physicalMemory: MachineMemory.budgetBytes
        )
        keypointLimiter.set(max: kc.limit)

        guard let budgetLimit = kc.budgetLimit else {
            // Whoever built this config never called Config.set(imageInfo:).  Everything
            // downstream degrades silently: rawImageBytes is 0, so every op's
            // estimatedMemoryBytes is 0 and AsyncOperation skips reserve() altogether,
            // and the keypoint limiter falls back to the frame concurrency count.  On
            // high-resolution sequences that means N concurrent SIFT ops with no gating
            // whatsoever.  Loud, because it is invisible otherwise.
            //
            // Appended a piece at a time: as one `+` chain this still compiles, but one more
            // piece takes it past what the Swift 6.4 type checker will solve in time, and the
            // build fails on it outright.
            var message = "MEMORY GATING DISABLED [\(context)]: config has no image dimensions "
            message += "(\(config.imageWidth)×\(config.imageHeight)×\(config.imageBytesPerPixel)B). "
            message += "Call config.set(imageInfo:) before building the frame graph. "
            message += "Every operation will reserve 0 bytes and the keypoint limiter is "
            message += "capped only by numberOfFramesToProcessConcurrently (\(kc.limit))."
            Log.e(message)
            // Also a user-facing warning, not only a log line: this is the exact defect
            // that shipped in 0.11.1 and got a user's cli killed on a high-resolution
            // sequence. A run in this state has no memory gating at all, so if it is going
            // to die it will, and the user should hear about it before it does.
            Task {
                await StarWarnings.shared.post(StarWarning(
                  kind: .memoryGatingDisabled,
                  severity: .critical,
                  message: localized("warning.memory_gating_disabled.message"),
                  suggestion: localized("warning.memory_gating_disabled.suggestion")
                ))
            }
            return
        }

        let explicit = config.maxConcurrentKeypointOps > 0
            ? ", explicit cap \(config.maxConcurrentKeypointOps)"
            : ""
        // Appended a piece at a time, for the same reason as `MemoryMonitor.configure`'s log
        // line: as one `+` chain this is more than the Swift 6.4 type checker will solve in
        // time, and the build fails on it outright.
        var message = "KeypointLimiter[\(context)]: \(kc.limit) concurrent keypoint ops — "
        message += "budget fits \(budgetLimit) "
        message += "(image \(config.imageWidth)×\(config.imageHeight)×\(config.imageBytesPerPixel)B, "
        message += "working frame \(config.workingFrameBytes / (1024 * 1024))MB × "
        message += "sky \(config.effectiveKeypointMemoryMultiplier(for: .sky)) / "
        message += "earth \(config.effectiveKeypointMemoryMultiplier(for: .earth)) "
        message += "(divisor \(config.quantizedKeypointDivisor)) = "
        message += "\(kc.bytesPerOp / (1024 * 1024))MB/op of \(kc.budget / (1024 * 1024))MB budget), "
        message += "frames cap \(config.frameConcurrency)\(explicit) "
        message += "→ bound by \(kc.binding)"
        // The values in the line only; "context" says who asked and is not a value.
        if LogOnChange.configBlock.changed("KeypointLimiter", String(message.drop(while: { $0 != "]" }))) {
            Log.i(message)
        }
    }

    public func add(operation: Operation) {
        if let asyncOp = operation as? AsyncOperation, asyncOp.type == .preview {
            previewQueue.addOperation(operation)
        } else {
            queue.addOperation(operation)
        }
    }
    
    /// Delete the shared horizon masks a previous static merge left in `horizonReference/`:
    /// its `computed.tiff`, and a `reference.tiff` that an older version wrote rather than one
    /// the user painted.  True when it deleted either.
    ///
    /// A painted static reference writes a marker named after the frame it was painted on beside
    /// it (`saveHorizonReferenceMask`), and the startup painter sets
    /// `hasStaticReferenceHorizon` — either one means the user made it, and it stays.
    static func removeAutomaticStaticReference(config: Config) async -> Bool {
        guard let directory = config.dirForImage(ofType: .userHorizon, atSize: .original)
        else { return false }
        var names = [StaticReferenceHorizon.computedName]
        if !HorizonAutomaticMask.staticReferenceIsPainted(
             config: config, referenceDir: URL(fileURLWithPath: directory))
        {
            names.append(StaticReferenceHorizon.paintedName)
        }
        var removed = false
        for name in names {
            let path = "\(directory)/\(name)"
            guard FileManager.default.fileExists(atPath: path) else { continue }
            do {
                try FileManager.default.removeItem(atPath: path)
            } catch {
                Log.w("could not delete stale \(path): \(error)")
                continue
            }
            await horizonReferenceMaskCache.invalidate(path: path)
            removed = true
        }
        if removed {
            // The same caches the writer drops, for the same reason: each would otherwise
            // keep serving the mask just deleted.
            await starAlignedHorizonMaskCache.invalidateAll()
            ReferenceMaskIndex.shared.invalidate(directory: URL(fileURLWithPath: directory))
        }
        return removed
    }

    /// Decide which cached stages this run may no longer reuse, and undo the work that
    /// depended on them.
    ///
    /// The skip predicates ask only whether an artifact exists, which is as strong as the
    /// loads they replaced but means a settings change had no effect on an
    /// already-processed sequence: raising `alignmentMaxKeypoints` left every frame with
    /// its old feature file.  `ArtifactInputs` closes that by recording what each stage
    /// was built with; anything that differs makes that stage — and everything downstream
    /// of it — ineligible for reuse.
    ///
    /// A stale artifact is deleted, not merely left unused.
    ///
    /// Declining to reuse it here is not enough, and that mistake is worth recording: the
    /// loaders reuse whatever is on disk independently of this. `loadOrCreateOCVFeatures`
    /// returns the file if it can parse it, and `KeypointOp.hasWorkToDo()` skips on the
    /// file existing — so a stale feature file that is left in place gets loaded by the
    /// homography stage anyway, and the settings change still does nothing. Measured that
    /// exact outcome before deleting: the keypoint files came out byte-identical after
    /// dropping `alignmentMaxKeypoints` from 2000 to 600.
    ///
    /// Deleting is also what makes an interrupted run consistent rather than mixed. Every
    /// artifact is a regenerable cache under `star_temp_*`, and the frames whose rebuild
    /// this run does not reach simply have none — so the next run builds them from the
    /// current settings instead of finding old ones and trusting them.
    ///
    /// Confined to the frames this run will actually rebuild. Deleting the whole
    /// sequence's artifacts when asked to process a hundred frames of it would throw away
    /// work this run has no intention of redoing.
    ///
    /// Each stage takes only what it owns — `ArtifactStage.artifactDescription` says what
    /// that is, and the cascade through `andDownstream` is what carries a change forward.
    /// The split matters at both ends: a setting read only while the finished frame is
    /// painted redoes the merge and keeps the alignment, which is the expensive half of a
    /// run, and a setting read during detection still reaches the written output, which is
    /// what the user can actually see.
    ///
    /// The alignment stage is why this warns the user rather than only logging: a stored
    /// homography was fitted to the old keypoints and `homography.db` is keyed by frame
    /// index alone, so there is no version of it to keep.
    ///
    /// All of it is skipped when `Config.reprocessOnSettingsChange` is off, which is the
    /// answer to "some frames were processed with the old settings — redo them?" being no.
    ///
    /// Not `private` only so `ArtifactInvalidationTests` can drive it over a
    /// `FrameHarness`: it deletes real files from real frames, which is not a thing to
    /// verify by reading.
    func invalidateStaleArtifacts(
      frames: [FrameAirplaneRemover],
      range: FrameGraphRange,
      framesByIndex: [Int: FrameAirplaneRemover],
      config: Config
    ) async {
        var inputFrames: [InputFrame]? = nil
        if let seq = frames.first?.imageAccessor.imageSequence {
            inputFrames = await InputFrames.read(seq)
        }
        let current = ArtifactInputs.current(from: config, inputFrames: inputFrames)
        let stored = ArtifactInputs.load(fromTempOutputPath: config.tempOutputPath)
        let stale = current.staleStages(comparedTo: stored)
        // The pictures of an input frame that was re-exported under the same name are of the old one.  They are only
        // display copies, made again when next missing, so this does not wait on `reprocessOnSettingsChange`.
        if let stored {
            for frameIndex in current.changedInputFrames(comparedTo: stored) {
                framesByIndex[frameIndex]?.imageAccessor.deleteImages(frameIndex: frameIndex,
                                                                     ofTypes: [.original],
                                                                     atSizes: [.preview, .thumbnail])
            }
        }
        // Single frames whose override moved, apart from the sequence-wide stages.
        let overridden = await framesAffectedByOverrides(current, comparedTo: stored,
                                                         frames: frames)

        guard !stale.isEmpty || !overridden.isEmpty, let stored else {
            if stored == nil {
                // Every sequence processed before this existed is in this state.  Adopt
                // the current settings rather than assuming the worst — see
                // `staleStages(comparedTo:)`.
                Log.i("no artifact input record in \(config.tempOutputPath), recording " +
                      "this run's settings without invalidating anything")

                // Narrower than "no record": an output whose own sky keypoints are
                // not in this temp folder cannot have been made from it.
                var orphaned: [FrameAirplaneRemover] = []
                for frame in frames where range.output.contains(frame.frameIndex) {
                    guard frame.mergeOutputExistsOnDisk(),
                          !frame.keypointsExistOnDisk(ofType: .starAligned, config: config)
                    else { continue }
                    orphaned.append(frame)
                }
                if !orphaned.isEmpty {
                    if config.reprocessOnSettingsChange {
                        Log.i("""
                              \(orphaned.count) output image(s) in \(config.outputPath) \
                              have no record and none of their inputs in \
                              \(config.tempOutputPath): they came from an earlier run, \
                              rebuilding them
                              """)
                        for frame in orphaned {
                            await frame.deleteMergeOutput()
                            await frame.resetStateFromDisk(config: config)
                        }
                    } else {
                        Log.i("""
                              \(orphaned.count) output image(s) in \(config.outputPath) \
                              have no record and none of their inputs in \
                              \(config.tempOutputPath), but reprocessOnSettingsChange is \
                              off: keeping them
                              """)
                    }
                }
            }
            let partial = await rebuildPartialBuilds(current: current, frames: frames,
                                                     range: range,
                                                     framesByIndex: framesByIndex,
                                                     config: config)
            await finishInvalidation(touched: partial.touched,
                                     alignmentInvalidated: partial.alignmentInvalidated,
                                     frames: frames, config: config)
            persistArtifactInputs(current,
                                  stored: stored,
                                  toTempOutputPath: config.tempOutputPath,
                                  range: range,
                                  frames: frames,
                                  reprocessOnSettingsChange: config.reprocessOnSettingsChange)
            return
        }

        // Which inputs, not just which stages: a run about to discard alignment should
        // say what it is doing that for.  Not always a setting the user touched —
        // `detectionAlgorithmVersion` moving means this build detects keypoints
        // differently than the one that filled this temp directory.
        //
        // Logged before the opt-out below, because the list of what changed is exactly as
        // interesting when nothing is being deleted.
        let differences = current.differences(from: stored)
        for stage in ArtifactStage.allCases {
            guard let changes = differences[stage] else { continue }
            // Truncated, because a mode flag flipping brings a dozen settings into the
            // record with it and the whole list buries the one that matters.
            // `differences` orders the settings that actually moved first, so the head of
            // the list is the informative part.
            let shown = 4
            let described = changes.count > shown
              ? changes.prefix(shown).joined(separator: ", ")
                  + ", and \(changes.count - shown) more"
              : changes.joined(separator: ", ")
            Log.i("\(stage.logDescription) inputs changed: \(described)")
        }
        for stage in ArtifactStage.allCases where !stale.contains(stage) {
            guard let indices = overridden[stage] else { continue }
            Log.i("\(stage.logDescription) changed by per-frame overrides for " +
                  "\(indices.count) frame(s)")
        }
        let described = ArtifactStage.allCases
          .filter { stale.contains($0) || overridden[$0] != nil }
          .map { $0.logDescription }
          .joined(separator: ", ")

        guard config.reprocessOnSettingsChange else {
            // The user was asked and said to keep what is already written.  The frames
            // still to be processed get the new settings — nothing here is what applies
            // them — and the ones already done keep the look they were given.
            //
            // The record is written all the same, so this is a decision taken once rather
            // than a question asked again at the start of every subsequent run.  What that
            // costs is that the mixed sequence is now on record as consistent; that is the
            // choice the user made, and `reprocessOnSettingsChange` is how they unmake it.
            Log.i("inputs changed for \(described), but reprocessOnSettingsChange is " +
                  "off — keeping what is already written and processing the rest with " +
                  "the new settings")
            persistArtifactInputs(current,
                                  stored: stored,
                                  toTempOutputPath: config.tempOutputPath,
                                  range: range,
                                  frames: frames,
                                  reprocessOnSettingsChange: false)
            return
        }

        Log.i("rebuilding \(described) — stages downstream of a change are stale too, " +
              "since their inputs were built under the old ones")
        for stage in ArtifactStage.allCases where stale.contains(stage) {
            Log.d("  \(stage.rawValue): \(stage.artifactDescription)")
        }

        let main = await deleteArtifacts(of: stale,
                                         discardEarthMerge: current.earthMergeIsStale(comparedTo: stored),
                                         horizonFrames: range.horizon,
                                         keypointFrames: range.keypoint,
                                         outputFrames: range.output,
                                         frames: frames,
                                         framesByIndex: framesByIndex,
                                         config: config)
        var touched = main.touched
        var aligned = main.alignmentInvalidated
        let single = await deleteArtifacts(ofFrames: overridden,
                                           except: stale,
                                           horizonFrames: range.horizon,
                                           keypointFrames: range.keypoint,
                                           outputFrames: range.output,
                                           frames: frames,
                                           framesByIndex: framesByIndex,
                                           config: config)
        touched.formUnion(single.touched)
        aligned += single.alignmentInvalidated
        let partial = await rebuildPartialBuilds(current: current, frames: frames,
                                                 range: range,
                                                 framesByIndex: framesByIndex,
                                                 config: config)
        touched.formUnion(partial.touched)
        aligned += partial.alignmentInvalidated
        await finishInvalidation(touched: touched, alignmentInvalidated: aligned,
                                 frames: frames, config: config)

        persistArtifactInputs(current,
                              stored: stored,
                              toTempOutputPath: config.tempOutputPath,
                              range: range,
                              frames: frames,
                              reprocessOnSettingsChange: config.reprocessOnSettingsChange)
    }

    /// `ArtifactInputs.framesAffectedByOverrides` over these frames' alignment neighbours.
    private func framesAffectedByOverrides(
      _ current: ArtifactInputs,
      comparedTo stored: ArtifactInputs?,
      frames: [FrameAirplaneRemover]
    ) async -> [ArtifactStage: Set<Int>] {
        guard !current.changedOverrideFrames(comparedTo: stored).isEmpty else { return [:] }
        var neighbours: [Int: [Int]] = [:]
        for frame in frames {
            neighbours[frame.frameIndex] = await frame.getAlignmentFrameIndices()
        }
        return current.framesAffectedByOverrides(comparedTo: stored,
                                                 alignmentNeighbours: neighbours)
    }

    /// `deleteArtifacts(of:)` for single frames: each stage in `affected` over its own frames
    /// within the given ranges.  Stages in `except` were already deleted over the whole range,
    /// though a merge deleted there may have kept its earth image.
    private func deleteArtifacts(
      ofFrames affected: [ArtifactStage: Set<Int>],
      except: Set<ArtifactStage>,
      horizonFrames: [Int],
      keypointFrames: [Int],
      outputFrames: [Int],
      frames: [FrameAirplaneRemover],
      framesByIndex: [Int: FrameAirplaneRemover],
      config: Config
    ) async -> (touched: Set<Int>, alignmentInvalidated: Int) {
        var touched: Set<Int> = []
        var aligned = 0
        // `.alignedMerge` even when excepted: a sequence-wide change the earth merge does not
        // read (the cloud-aware merge) keeps it, while a frame's static neighbour count does not.
        for stage in ArtifactStage.allCases
          where stage == .alignedMerge || !except.contains(stage)
        {
            guard let indices = affected[stage] else { continue }
            let h = horizonFrames.filter(indices.contains)
            let k = keypointFrames.filter(indices.contains)
            let o = outputFrames.filter(indices.contains)
            let used: [Int]
            switch stage {
            case .horizon: used = h
            case .mergedHorizon, .keypoints: used = k
            default: used = o
            }
            guard !used.isEmpty else { continue }
            // The only per-frame change to a merge is a static neighbour count, which the
            // earth merge reads (an aligned one discards both merges with the alignment).
            let r = await deleteArtifacts(of: [stage],
                                          discardEarthMerge: true,
                                          horizonFrames: h,
                                          keypointFrames: k,
                                          outputFrames: o,
                                          frames: frames,
                                          framesByIndex: framesByIndex,
                                          config: config)
            touched.formUnion(r.touched)
            aligned += r.alignmentInvalidated
        }
        return (touched, aligned)
    }

    /// Deletes the artifacts of the `stale` stages over the given frames: horizon masks over
    /// `horizonFrames`, merged masks and keypoints over `keypointFrames`, everything from
    /// alignment on over `outputFrames`.  Returns the frames whose state needs putting back
    /// from disk and how many alignments were discarded; the caller posts the warning once.
    private func deleteArtifacts(
      of stale: Set<ArtifactStage>,
      discardEarthMerge: Bool,
      horizonFrames: [Int],
      keypointFrames: [Int],
      outputFrames: [Int],
      frames: [FrameAirplaneRemover],
      framesByIndex: [Int: FrameAirplaneRemover],
      config: Config
    ) async -> (touched: Set<Int>, alignmentInvalidated: Int) {
        let outputSet = Set(outputFrames)
        // Same ranges the reuse survey uses, so a deleted artifact is always one this run
        // goes on to rebuild.
        if stale.contains(.horizon) {
            var deleted = 0
            for frameIndex in horizonFrames {
                guard let frame = framesByIndex[frameIndex] else { continue }
                guard frame.horizonMaskExistsOnDisk() else { continue }
                frame.imageAccessor.deleteImages(frameIndex: frameIndex,
                                                 ofTypes: [.horizon],
                                                 atSizes: [.original, .preview])
                deleted += 1
            }
            Log.i("deleted \(deleted) stale horizon mask(s)")
        }
        if stale.contains(.mergedHorizon) {
            var deleted = 0
            for frameIndex in keypointFrames {
                guard let frame = framesByIndex[frameIndex] else { continue }
                guard frame.mergedHorizonMaskExistsOnDisk() else { continue }
                frame.imageAccessor.deleteImages(frameIndex: frameIndex,
                                                 ofTypes: [.mergedHorizon],
                                                 atSizes: [.original, .preview])
                deleted += 1
            }
            Log.i("deleted \(deleted) stale merged horizon mask(s)")

            // A static sequence's merge also leaves its mask behind as
            // `horizonReference/computed.tiff`, and every later load serves that ahead of
            // the merged file — so deleting only the merged masks would rebuild nothing: the
            // merge would come straight back with the old mask.
            if !config.tripodHeadWasMoving,
               await Self.removeAutomaticStaticReference(config: config)
            {
                Log.i("deleted the static reference horizon the previous merge left behind")
            }
        }
        if stale.contains(.keypoints) {
            // Both alignment types, whether or not this run uses earth alignment: an
            // earth feature file left behind is just as stale as the sky one beside it.
            var deleted = 0
            for frameIndex in keypointFrames {
                for type in [FrameViewMode.starAligned, .earthAligned] {
                    guard let kpb = config.keypointPath(frameIndex: frameIndex,
                                                        ofType: type)
                    else { continue }
                    // Both forms: a legacy .yaml left beside would be read once the .kpb is gone.
                    for path in [kpb, Config.legacyKeypointPath(forKeypointPath: kpb)] {
                        guard FileManager.default.fileExists(atPath: path) else { continue }
                        do {
                            try FileManager.default.removeItem(atPath: path)
                            deleted += 1
                        } catch {
                            // Not fatal, but it does mean this frame will reuse a stale file,
                            // so it is worth more than a debug line.
                            Log.w("could not delete stale \(path): \(error)")
                        }
                    }
                }
            }
            // The in-memory cache is keyed by that same path, so a hit there would serve
            // the file this just deleted for the rest of the process.
            await keypointCache.clear()
            Log.i("deleted \(deleted) stale keypoint file(s) and cleared the keypoint cache")
        }

        // The stages below are in dependency order, and the order matters to the
        // frame state as well as to the reading: `invalidateAlignmentIfExists` leaves a
        // frame `.unprocessed`, and the two after it then find nothing left to move.  The
        // state is put back from what is actually on disk at the end, for the frames where
        // only some of this ran.
        var touched: Set<Int> = []
        var alignmentInvalidated = 0

        if stale.contains(.alignment) {
            var invalidated = 0
            for frame in frames where outputSet.contains(frame.frameIndex) {
                if (try? await frame.invalidateAlignmentIfExists()) == true {
                    invalidated += 1
                    touched.insert(frame.frameIndex)
                }
            }
            if invalidated > 0 {
                Log.i("discarded the stored homography and the images derived from it " +
                      "for \(invalidated) frame(s); they will be re-aligned and re-rendered")
                alignmentInvalidated += invalidated
            }
        }

        if stale.contains(.horizonConsensus) {
            var deleted = 0
            for frame in frames where outputSet.contains(frame.frameIndex) {
                if HorizonConsensusStore.exists(frameIndex: frame.frameIndex, config: config) {
                    deleted += 1
                }
                // the line and its image together, and in a long-lived session the final
                // mask the old line gave the frame
                await frame.horizonProcessor.discardHorizonConsensus()
                await frame.horizonProcessor.releaseCachedFinalHorizonMask()
            }
            HorizonConsensusStore.deleteCalibration(config: config)
            Log.i("deleted \(deleted) stale horizon consensus line(s)")
        }

        // The merged images alone: the homographies they were warped by are still good
        // unless `alignment` is stale too, in which case it has taken these already.
        if stale.contains(.alignedMerge) {
            var deleted = 0
            for frame in frames where outputSet.contains(frame.frameIndex) {
                if frame.discardAlignedMerges(includingEarth: discardEarthMerge) {
                    deleted += 1
                    touched.insert(frame.frameIndex)
                }
            }
            Log.i("deleted \(deleted) stale aligned merge(s); they will be merged " +
                  "again from the stored homographies")
        }

        if stale.contains(.outliers) {
            var deleted = 0
            for frame in frames where outputSet.contains(frame.frameIndex) {
                // Detection reads a stored subtraction image before it makes one, so an old
                // one would be detected on again.  A frame can have one and no groups.
                // The aligned reference stays: no outlier setting changes what it is made of.
                for size in [ImageDisplaySize.original, .preview] {
                    try? frame.imageAccessor.deleteImage(frameIndex: frame.frameIndex,
                                                         ofType: .subtraction,
                                                         atSize: size,
                                                         keepingAlignedReference: true)
                }
                guard frame.outliersExistOnDisk(config: config) else { continue }
                do {
                    try await frame.deleteOutliers()
                    deleted += 1
                    touched.insert(frame.frameIndex)
                } catch {
                    Log.w("could not delete stale outliers for frame " +
                          "\(frame.frameIndex): \(error)")
                }
            }
            Log.i("deleted \(deleted) stale outlier group set(s)")
        }

        if stale.contains(.output) {
            var deleted = 0
            for frame in frames where outputSet.contains(frame.frameIndex) {
                guard frame.mergeOutputExistsOnDisk() else { continue }
                await frame.deleteMergeOutput()
                deleted += 1
                touched.insert(frame.frameIndex)
            }
            Log.i("deleted \(deleted) stale output image(s)")
        }

        return (touched, alignmentInvalidated)
    }

    /// Puts the state of the touched frames back from disk and posts the one
    /// "artifacts invalidated" warning for the run.
    private func finishInvalidation(
      touched: Set<Int>,
      alignmentInvalidated: Int,
      frames: [FrameAirplaneRemover],
      config: Config
    ) async {
        for frame in frames where touched.contains(frame.frameIndex) {
            await frame.resetStateFromDisk(config: config)
        }
        guard alignmentInvalidated > 0 else { return }
        // A warning rather than only a log line: a stored homography was fitted to
        // the old keypoints and `homography.db` is keyed by frame index alone, so
        // there is no version of it to keep — this is the expensive thing being
        // thrown away, and the user should hear about it.
        await StarWarnings.shared.post(StarWarning(
          kind: .artifactsInvalidated,
          severity: .warning,
          message: localized("warning.artifacts_invalidated.message", alignmentInvalidated),
          suggestion: localized("warning.artifacts_invalidated.suggestion")
        ))
    }

    /// Rebuilds, within this run's ranges, the frames an earlier partial run built under
    /// settings that differ from `current` (see `PartialBuilds`).  Does nothing when
    /// `reprocessOnSettingsChange` is off.
    private func rebuildPartialBuilds(
      current: ArtifactInputs,
      frames: [FrameAirplaneRemover],
      range: FrameGraphRange,
      framesByIndex: [Int: FrameAirplaneRemover],
      config: Config
    ) async -> (touched: Set<Int>, alignmentInvalidated: Int) {
        var touched: Set<Int> = []
        var aligned = 0
        guard config.reprocessOnSettingsChange else { return (touched, aligned) }
        let marker = PartialBuilds.load(fromTempOutputPath: config.tempOutputPath)
        for entry in marker.entries {
            let staleE = current.staleStages(comparedTo: entry.builtWith)
            let overriddenE = await framesAffectedByOverrides(current,
                                                              comparedTo: entry.builtWith,
                                                              frames: frames)
            guard !staleE.isEmpty || !overriddenE.isEmpty else { continue }
            let h = Set(range.horizon)
            let k = Set(range.keypoint)
            let o = Set(range.output)
            let eh = entry.horizon.filter { h.contains($0) }
            let ek = entry.keypoint.filter { k.contains($0) }
            let eo = entry.output.filter { o.contains($0) }
            guard !(eh.isEmpty && ek.isEmpty && eo.isEmpty) else { continue }
            let described = ArtifactStage.allCases
              .filter { staleE.contains($0) || overriddenE[$0] != nil }
              .map { $0.logDescription }
              .joined(separator: ", ")
            Log.i("\(eo.count) frame(s) built by a partial run with other settings: " +
                  "rebuilding \(described)")
            let r = await deleteArtifacts(of: staleE,
                                          discardEarthMerge: current.earthMergeIsStale(
                                            comparedTo: entry.builtWith),
                                          horizonFrames: eh,
                                          keypointFrames: ek,
                                          outputFrames: eo,
                                          frames: frames,
                                          framesByIndex: framesByIndex,
                                          config: config)
            touched.formUnion(r.touched)
            aligned += r.alignmentInvalidated
            let single = await deleteArtifacts(ofFrames: overriddenE,
                                               except: staleE,
                                               horizonFrames: eh,
                                               keypointFrames: ek,
                                               outputFrames: eo,
                                               frames: frames,
                                               framesByIndex: framesByIndex,
                                               config: config)
            touched.formUnion(single.touched)
            aligned += single.alignmentInvalidated
        }
        return (touched, aligned)
    }

    /// Record this run's settings — but only when it is going to cover the whole
    /// sequence.
    ///
    /// The record has no per-frame granularity, so writing it after a partial run would
    /// claim the new settings for frames this run never touched, and their stale
    /// artifacts would be reused forever after.  So a partial run leaves the record and
    /// instead remembers, in `PartialBuilds`, the frames it rebuilt under settings that
    /// differ from it, with the settings they were built with: a later run compares its
    /// own settings with those, so changing a setting back still rebuilds them.  A whole
    /// run writes the record, which every frame is then built under, and clears the marker.
    ///
    /// With `reprocessOnSettingsChange` off the user chose to keep mixed work: a partial
    /// run leaves the marker alone.
    private func persistArtifactInputs(
      _ inputs: ArtifactInputs,
      stored: ArtifactInputs?,
      toTempOutputPath tempOutputPath: String,
      range: FrameGraphRange,
      frames: [FrameAirplaneRemover],
      reprocessOnSettingsChange: Bool
    ) {
        guard range.output.count == frames.count else {
            Log.i("processing \(range.output.count) of \(frames.count) frames, so not " +
                  "recording these settings yet — a partial run would claim them for " +
                  "frames it never rebuilt")
            guard reprocessOnSettingsChange else { return }
            var marker = PartialBuilds.load(fromTempOutputPath: tempOutputPath)
            marker.remove(horizon: range.horizon, keypoint: range.keypoint,
                          output: range.output)
            if stored == nil || inputs.hasChanges(comparedTo: stored) {
                marker.add(builtWith: inputs, horizon: range.horizon,
                           keypoint: range.keypoint, output: range.output)
            }
            do {
                try marker.save(toTempOutputPath: tempOutputPath)
            } catch {
                Log.w("could not record frames built by a partial run: \(error)")
            }
            return
        }
        do {
            try inputs.save(toTempOutputPath: tempOutputPath)
            try PartialBuilds().save(toTempOutputPath: tempOutputPath)
        } catch {
            // Not fatal: the cost is that the next run re-detects the same change and
            // rebuilds again, which is wasteful rather than wrong.
            Log.w("could not record artifact input settings: \(error)")
        }
    }

    /// Bumped by every cancel. `build` and `enqueueHorizonRefinement` suspend before they
    /// enqueue anything, so a cancel that lands in the middle finds nothing in the queue to
    /// cancel; each compares this against the value it saw on entry before it enqueues.
    private(set) var cancelGeneration = 0
    /// Builds and refinements currently between entry and enqueue, so a cancel-and-wait can wait for them.
    var buildsInProgress = 0
    /// Those of `buildsInProgress` whose operations are already on the queue, and so no longer
    /// hold off the GPU pool trim.
    private var buildsEnqueued = 0

    /// Where the cancels have got to.  A caller with work of its own to do before it calls
    /// `build` or `enqueueHorizonRefinement` reads this first and passes it as `cancelledSince`,
    /// so that a cancel landing during that work drops the run too.
    public var cancelMark: Int { cancelGeneration }

    /// Test hook: awaited by `build` before its last pass over the frames.
    private var beforeFrameGates: (@Sendable () async -> Void)?
    func set(beforeFrameGates hook: (@Sendable () async -> Void)?) { beforeFrameGates = hook }
    /// Test hook: awaited by `build` once its operations are on the queue, before it returns.
    private var afterEnqueue: (@Sendable () async -> Void)?
    func set(afterEnqueue hook: (@Sendable () async -> Void)?) { afterEnqueue = hook }
    /// Test hook: called by the validation op of a run that aborts, after it has asked for the
    /// report and before it has finished.
    private var afterAbort: (@Sendable () -> Void)?
    func set(afterAbort hook: (@Sendable () -> Void)?) { afterAbort = hook }

    public func build(
      frames: [FrameAirplaneRemover],
      startIndex: Int = 0,
      endIndex: Int? = nil,      // will be last index of frames
      closure: @escaping ([String]) -> Void,
      errorClosure: @escaping @Sendable (String) -> Void,
      cancelledClosure: (@Sendable () -> Void)? = nil,
      cancelledSince: Int? = nil,
      resumingPause: Bool = true
    ) async {
        // A new run starts unpaused.  On entry rather than at the enqueue, so that a pause asked for
        // while the graph is still being constructed holds.  A caller that can be paused before this
        // is entered clears the pause itself and passes false.
        if resumingPause { resume() }
        let generationOnEntry = cancelledSince ?? cancelGeneration
        buildsInProgress += 1
        var enqueued = false
        defer {
            buildsInProgress -= 1
            if enqueued { buildsEnqueued -= 1 }
        }
        guard let configManager else {
            errorClosure("cannot build without config manager")
            closure(["cannot build without config manager"])
            return
        }

        // A final output folder that is the input folder would overwrite and delete the input frames.
        // Refuse before anything on disk is touched.
        let startConfig = await configManager.config()
        if startConfig.outputFolderIsInputFolder {
            let message = localized("error.output_folder_is_input", startConfig.outputSequenceDirname)
            errorClosure(message)
            closure([message])
            return
        }

        // Temp files an earlier run died in the middle of writing (see StaleTempFiles). Off the
        // cooperative pool: it walks the sequence's temp folder (recursively) and the top level of
        // its output sequence folder, never outputPath.
        let cleanupConfig = await configManager.config()
        _ = await NativeWork.run { StaleTempFiles.clean(for: cleanupConfig) }

        let errors = FrameErrorLog()

        for frame in frames { await frame.clearDetectionFailures() }

        // Before anything reads the settings: a painted static reference on disk replaces
        // detection and the merge even where no client set the flag.
        await StaticReferenceHorizon.repairFlag(in: configManager)

        let config = await configManager.config()

        // The unit each op multiplies by its memoryMultiplier. Deliberately the working
        // frame rather than the source frame: the multipliers were derived at 16-bit, and
        // the work they describe is per-pixel, so an 8-bit source must not halve them.
        let rawImageBytes = config.workingFrameBytes

        // Recalculate now that the config is final — dimensions may have been set, or
        // any of the three limiting terms changed, since update(from:) ran.
        applyKeypointLimit(from: config, context: "build")

        let hasHorizon = config.horizonDetectionEnabled
        // Skip per-frame detection and merge when the user has painted a global
        // reference horizon for a static sequence — the reference.tiff will be
        // loaded directly by each operation that needs the horizon mask.  The flag
        // covers a painting on disk too: `repairFlag` above set it.
        let hasStaticReferenceHorizon = config.hasStaticReferenceHorizon && !config.tripodHeadWasMoving
        // A static sequence without one finds its horizon once, in its single merge op, from
        // the median of frames sampled across it (`TemporalHorizonDetector`) — so it has no
        // per-frame detection and nothing to accumulate.
        let temporalStaticHorizon = hasHorizon && !hasStaticReferenceHorizon
          && !config.tripodHeadWasMoving && config.useTemporalStaticHorizon
        let processEarth = config.alignsEarth // keypoints not used when stationary

        var mergedHorizonOps: [Int: Operation] = [:]
        // The static case runs exactly one horizon merge for the whole sequence, so it
        // is held on its own rather than in the per-frame map above.
        var staticMergedHorizonOp: Operation? = nil
        var homographyOps: [Operation] = []
        var mergeOps: [Operation] = []

        // Per step, the frames in its range that need no op because the artifact is already
        // on disk.  Reported to `frameGraphViewModel` at the end so the gui can measure a
        // resumed run against the whole sequence rather than against the part of it that is
        // left — half a sequence's merges already written is half the job done, not a job
        // that has not started.
        //
        // Derived below as considered-minus-built rather than counted at each `continue`,
        // so it cannot drift away from the skips it is describing.  Only for the steps
        // whose skip means the work exists: a frame with no earth homography op was skipped
        // for having its keypoints cached, which is not the same claim.
        var alreadyDone: [OperationType: UInt] = [:]

        func recordAlreadyDone(
          _ type: OperationType,
          consideredFrames considered: [Int],
          builtOps built: Int
        ) {
            let inSequence = considered.filter { framesByIndex[$0] != nil }.count
            alreadyDone[type] = UInt(max(0, inSequence - built))
        }

        var skyKeypointOps: [Int: Operation] = [:]
        var earthKeypointOps: [Int: Operation] = [:]

        var outlierOps: [Int: OutlierOp] = [:]

        // Look up frames by their actual `frameIndex`, never by array index.
        // The caller is responsible for passing the full sequence, but if
        // anything ever passes a subset or a scrambled order this lookup
        // still does the right thing (or returns nil) instead of silently
        // pulling the wrong frame from a coincidental array slot.
        let framesByIndex: [Int: FrameAirplaneRemover] = Dictionary(
          uniqueKeysWithValues: frames.map { ($0.frameIndex, $0) }
        )

        // Each frame's neighbour structure, gathered up front: it decides both which
        // frames the alignment stages have to reach outside the requested range (see
        // FrameGraphRange) and which keypoint ops each homography op depends on, and
        // those two must agree or a homography waits on an op that was never built.
        var alignmentNeighbours: [Int: [Int]] = [:]
        var horizonMergeNeighbours: [Int: [Int]] = [:]
        for frame in frames {
            alignmentNeighbours[frame.frameIndex] = await frame.getAlignmentFrameIndices()
            // Only a moving sequence merges each frame's horizon from a named set of
            // neighbours.  A static one has a single merge op that votes over the whole
            // sequence and loads any mask it was not handed from disk, so there is
            // nothing for the horizon stage to widen to.
            if config.tripodHeadWasMoving {
                horizonMergeNeighbours[frame.frameIndex] = await frame.getHorizonMergeIndices()
            }
        }

        // Which frames each stage runs on.  Only `range.output` gets outlier and merge
        // ops — those are what write a frame's output image — while the alignment
        // stages reach past the range for the neighbours those frames align against.
        let range = FrameGraphRange(
          sequenceIndices: frames.map(\.frameIndex),
          startIndex: startIndex,
          endIndex: endIndex,
          alignmentNeighbours: alignmentNeighbours,
          horizonMergeNeighbours: horizonMergeNeighbours
        )

        guard !range.isEmpty,
              let firstOutputIndex = range.output.first,
              let lastOutputIndex = range.output.last
        else {
            // An empty sequence, a startIndex past the end of it, or an endIndex below
            // startIndex.  Reported rather than ignored, and reported through both
            // closures so a caller waiting on the completion one does not hang.
            let requested = endIndex.map { "\(startIndex) to \($0)" } ?? "\(startIndex) to end"
            let sequenceIndices = frames.map(\.frameIndex)
            let held = if let low = sequenceIndices.min(), let high = sequenceIndices.max() {
                "\(low) to \(high)"
            } else {
                "none"
            }
            let msg = "no frames to process: requested frameIndex \(requested), " +
              "sequence holds frameIndex \(held)"
            Log.e(msg)
            errorClosure(msg)
            closure([msg])
            return
        }

        // The largest frame index in the sequence, not in the range: the horizon
        // accumulator is indexed by frame index over the whole sequence, and neighbour
        // lookups clamp against the sequence, not against what we were asked to write.
        let maxFrameIndex = frames.map(\.frameIndex).max() ?? lastOutputIndex

        // The frames we will write output for, in frame-index order.
        let outputFrames = range.output.compactMap { framesByIndex[$0] }

        var allOps: [Operation] = []

        Log.i("processing frameIndex \(firstOutputIndex) to \(lastOutputIndex): " +
              "\(range.output.count) frame(s) to write, \(range.keypoint.count) to align, " +
              "\(range.horizon.count) to detect a horizon for")

        // ---- What is already on disk -----------------------------------------------
        //
        // Asked once, here, instead of being discovered by each op as it runs.  Every
        // stage below used to establish "this frame is already done" only by fully
        // reading the artifact it would have written: a 45ms YAML parse per feature set,
        // a ~120ms full-res decode plus row-by-row bounds scan per horizon mask, and the
        // same again per merged mask.  On an unchanged 1312-frame 6000×4000 sequence
        // that came to ~370s of CPU and 3.1GB of reads spent concluding there was
        // nothing to do — and it was paid *inside* the memory gate, since an op reserves
        // before it executes, so a KeypointOp held 7.2GB while parsing a file it did not
        // need.  The reservation, not the work, was setting the pace of a re-run.
        //
        // Answering the same question by `stat` costs ~6us per frame per artifact: 22ms
        // for that whole sequence.  Frames whose artifact is present get no op at all,
        // and `AsyncOperation.hasWorkToDo()` is the backstop for the ops that are built.
        //
        // Before the survey, and deliberately by deleting rather than by handing this a
        // list to ignore: a file whose settings have changed is removed, so every
        // existence check below — and every existence check in the loaders and in
        // `hasWorkToDo()`, which this cannot reach — agrees without being told.
        await invalidateStaleArtifacts(
          frames: frames,
          range: range,
          framesByIndex: framesByIndex,
          config: config
        )

        var haveHorizon:        Set<Int> = []
        var haveMergedHorizon:  Set<Int> = []
        var haveSkyKeypoints:   Set<Int> = []
        var haveEarthKeypoints: Set<Int> = []

        for frameIndex in range.horizon {
            guard let frame = framesByIndex[frameIndex] else { continue }
            if frame.horizonDetectionIsDone(config: config) { haveHorizon.insert(frameIndex) }
        }
        for frameIndex in range.keypoint {
            guard let frame = framesByIndex[frameIndex] else { continue }
            if frame.horizonMergeIsDone(config: config) {
                haveMergedHorizon.insert(frameIndex)
            }
            if frame.keypointsExistOnDisk(ofType: .starAligned, config: config) {
                haveSkyKeypoints.insert(frameIndex)
            }
            if processEarth,
               frame.keypointsExistOnDisk(ofType: .earthAligned, config: config)
            {
                haveEarthKeypoints.insert(frameIndex)
            }
        }

        // Said up front and at info level on purpose.  A re-run of an unchanged sequence
        // used to spend many minutes looking busy before it could report that there was
        // nothing to do; the survey above already knows, so it says so now.
        //
        // Appended a piece at a time: as one `+` chain this still compiles, but one more
        // piece takes it past what the Swift 6.4 type checker will solve in time, and the
        // build fails on it outright.
        var message = "already on disk: "
        message += "\(haveHorizon.count)/\(range.horizon.count) horizon masks, "
        message += "\(haveMergedHorizon.count)/\(range.keypoint.count) merged horizons, "
        message += "\(haveSkyKeypoints.count)/\(range.keypoint.count) sky keypoint sets"
        if processEarth {
            message += ", \(haveEarthKeypoints.count)/\(range.keypoint.count) earth keypoint sets"
        }
        Log.i(message)

        // Where the one static horizon merge would run, and whether it has anything to
        // do.  Resolved here because the accumulator below is only worth building if
        // that merge is going to consume it.
        //
        // Which frame anchors it does not matter: the mask is a vote over the whole
        // sequence and gets hard-linked to every frame in it.
        let staticMergeAnchor: FrameAirplaneRemover? = config.tripodHeadWasMoving
          ? nil
          : range.keypoint.first.flatMap { framesByIndex[$0] }
        let staticMergeNeeded = staticMergeAnchor
          .map { !haveMergedHorizon.contains($0.frameIndex) } ?? false

        // For static sequences without a reference horizon, create a shared accumulator
        // so that HorizonDetectionOps feed their results in as they complete, avoiding
        // a full disk reload of all masks during the later HorizonMergeOp.
        //
        // Only when that merge will actually run.  With the merged mask already on disk
        // the merge returns the file and never reads the accumulator, so registering one
        // commits every frame in the sequence to a full-res decode whose result is then
        // dropped on the floor — which was the single largest cost of a re-run.
        let horizonAccumulatorInUse = hasHorizon
          && !hasStaticReferenceHorizon
          && !config.tripodHeadWasMoving
          && !temporalStaticHorizon
          && staticMergeNeeded

        if horizonAccumulatorInUse {
            // HorizonAccumulator sizes its internal table by frameCount and
            // indexes it directly by frameIndex, so it must cover up through
            // the largest frame index in the sequence.
            let accumulator = HorizonAccumulator(frameCount: maxFrameIndex + 1)
            // Registered on exactly the frames that will run a HorizonDetectionOp, so
            // every mask this graph computes is folded in as it completes and only the
            // rest are reloaded from disk at finalize time.
            for frameIndex in range.horizon {
                if let frame = framesByIndex[frameIndex] {
                    await frame.setHorizonAccumulator(accumulator)
                }
            }
            Log.i("created HorizonAccumulator for \(range.horizon.count) frames")
        }

        // First assemble initial horizon operations,
        // with no dependencies upon any other operations.
        // Skipped when the user has painted a global reference for a static sequence.
        let horizonOps = await withTaskGroup(
          of: HorizonDetectionOp?.self
        ) { taskGroup in
            for frameIndex in range.horizon {
                guard let frame = framesByIndex[frameIndex] else { continue }
                // Mask already on disk and nothing needs it in memory.  When the
                // accumulator is in use the decode *is* the work, and doing it here in
                // parallel is the whole point of having one — so those still get an op.
                if haveHorizon.contains(frameIndex), !horizonAccumulatorInUse { continue }
                taskGroup.addTask() {
                    // 1. Horizon
                    if hasHorizon && !hasStaticReferenceHorizon && !temporalStaticHorizon {
                        let horizonOp = HorizonDetectionOp(
                          frame: frame,
                          rawImageBytes: rawImageBytes,
                          memoryMultiplier: UInt64(config.effectiveHorizonMemoryMultiplier()),
                          feedsAccumulator: horizonAccumulatorInUse
                        ) { errorString in
                            errors.append(errorString)
                            errorClosure(errorString)
                        }
                        horizonOp.queuePriority = .low
                        horizonOp.qualityOfService = .userInteractive
                        return horizonOp
                    } else {
                        return nil
                    }
                }
            }

            var ret: [Int: Operation] = [:]
            for await op in taskGroup {
                if let op { ret[op.frame.frameIndex] = op }
            }
            return ret
        }

        allOps.append(
          contentsOf: horizonOps
            .sorted { $0.key < $1.key }
            .map { $0.value }
        )
        if hasHorizon && !hasStaticReferenceHorizon && !temporalStaticHorizon {
            recordAlreadyDone(.horizon,
                              consideredFrames: range.horizon,
                              builtOps: horizonOps.count)
        }

        // next assemble merged horizons, which each depend upon an array of
        // original horizon operations from above.
        // Skipped when the user has painted a global reference for a static sequence.
        if hasHorizon && !hasStaticReferenceHorizon {
            if config.tripodHeadWasMoving {
                /*
                 Moving tripods have separate HorizonMergsOps for each frame,
                 gathering the masks of a set of neighbors.
                 */
                mergedHorizonOps = await withTaskGroup(
                  of: HorizonMergeOp.self
                ) { taskGroup in
                    // Every frame we detect keypoints for needs a merged mask to mask
                    // them with, which is wider than the frames we write output for.
                    for frameIndex in range.keypoint {
                        guard let frame = framesByIndex[frameIndex] else { continue }
                        // The merged file is this op's only durable output, so with it
                        // already there the op is a decode and a bounds scan for nothing.
                        if haveMergedHorizon.contains(frameIndex) { continue }
                        taskGroup.addTask {
                            let horizonOp = HorizonMergeOp(
                              frame: frame,
                              rawImageBytes: rawImageBytes,
                              memoryMultiplier: UInt64(config.effectiveHorizonMemoryMultiplier())
                            ) { errorString in
                                errors.append(errorString)
                                errorClosure(errorString)
                            }
                            horizonOp.queuePriority = .normal
                            horizonOp.qualityOfService = .userInteractive
                            return horizonOp
                        }
                    }

                    var ret: [Int: HorizonMergeOp] = [:]
                    for await op in taskGroup {
                        await op.addDependencies(from: horizonOps)
                        ret[op.frame.frameIndex] = op
                    }
                    return ret
                }
                allOps.append(
                  contentsOf: mergedHorizonOps
                    .sorted { $0.key < $1.key }
                    .map { $0.value }
                )
                recordAlreadyDone(.mergedHorizon,
                                  consideredFrames: range.keypoint,
                                  builtOps: mergedHorizonOps.count)
            } else {
                /*
                 for static tripod:
                 execute just one horizon merge op that
                 depends upon all other horizon operations
                 */
                // Anchored on the first frame that needs a merged mask rather than on
                // `startIndex`, which the caller need not have passed us a frame for —
                // resolved as `staticMergeAnchor` above, since whether this op is needed
                // decides whether there is an accumulator to feed it.
                //
                // `staticMergeNeeded` is false only when the anchor's merged mask is
                // already on disk, and the static path hard-links that one file to every
                // frame in the sequence — so one frame having it means they all do.
                if !staticMergeNeeded {
                    // Nothing to build.  The keypoint ops below simply get no merged
                    // horizon dependency and read the mask from disk if they need it.
                    Log.i("static merged horizon already on disk, not building a merge op")
                    // One op is the whole of this step on a static tripod, and it is done.
                    alreadyDone[.mergedHorizon] = 1
                } else if let frame = staticMergeAnchor {
                    let multiplier = temporalStaticHorizon
                      ? config.effectiveTemporalHorizonMemoryMultiplier()
                      : config.effectiveHorizonMemoryMultiplier()
                    let horizonOp = HorizonMergeOp(
                      frame: frame,
                      rawImageBytes: rawImageBytes,
                      memoryMultiplier: UInt64(multiplier)
                    ) { errorString in
                        errors.append(errorString)
                        errorClosure(errorString)
                    }
                    horizonOp.queuePriority = .normal
                    horizonOp.qualityOfService = .userInteractive
                    staticMergedHorizonOp = horizonOp
                    for op in horizonOps.values {
                        horizonOp.addDependency(op)
                    }
                    allOps.append(horizonOp)
                } else {
                    let msg = "no frame to anchor the static HorizonMergeOp on"
                    Log.e(msg)
                    errorClosure(msg)
                    closure([msg])
                    return
                }
            }
        }

        skyKeypointOps = await withTaskGroup(
          of: KeypointOp.self
        ) { taskGroup in
            // Keypoints depend upon the merged horizon mask for their index.
            // Wider than the frames we write output for: each of those aligns against
            // neighbours whose keypoints have to exist for its homography to be built
            // here, instead of being detected inline by the homography op outside the
            // KeypointLimiter's memory gate.
            for frameIndex in range.keypoint {
                guard let frame = framesByIndex[frameIndex] else { continue }
                // Feature set already on disk.  Skipping leaves it out of RAM, which
                // costs nothing: the homography stage reads a stored homography without
                // needing keypoints, and where it does need them it loads the file under
                // a gate of its own.
                if haveSkyKeypoints.contains(frameIndex) { continue }
                taskGroup.addTask {
                    // 2. Keypoints (always sky)
                    let skyKP = KeypointOp(
                      forStars: true,
                      frame: frame,
                      mode: .starAligned,
                      limiter: self.keypointLimiter,
                      rawImageBytes: rawImageBytes,
                      memoryMultiplier: UInt64(config.effectiveKeypointMemoryMultiplier(for: .sky)),
                      keypointPath: config.keypointPath(frameIndex: frameIndex,
                                                        ofType: .starAligned)
                    ) { errorString in
                        errors.append(errorString)
                        errorClosure(errorString)
                    }

                    skyKP.queuePriority = .high
                    skyKP.qualityOfService = .userInteractive
                    return skyKP
                }
            }

            var ret: [Int: KeypointOp] = [:]
            for await op in taskGroup {
                //await op.addDependencies(from: horizonOps)

                if hasHorizon {
                    if config.tripodHeadWasMoving {
                        if let horizonOp = mergedHorizonOps[op.frame.frameIndex] {
                            op.addDependency(horizonOp)
                        }
                    } else {
                        // static video, single merged horizon op
                        if let horizonOp = staticMergedHorizonOp {
                            op.addDependency(horizonOp)
                        }
                    }
                }
                
                ret[op.frame.frameIndex] = op
            }
            return ret
        }
        allOps.append(
          contentsOf: skyKeypointOps
            .sorted { $0.key < $1.key }
            .map { $0.value }
        )
        recordAlreadyDone(.starKeypoints,
                          consideredFrames: range.keypoint,
                          builtOps: skyKeypointOps.count)
            
        if hasHorizon && processEarth {
            earthKeypointOps = await withTaskGroup(
              of: KeypointOp.self
            ) { taskGroup in
                // Keypoints depend upon the merged horizon mask for their index
                for frameIndex in range.keypoint {
                    guard let frame = framesByIndex[frameIndex] else { continue }
                    if haveEarthKeypoints.contains(frameIndex) { continue }
                    taskGroup.addTask {
                        // 2b. Earth keypoints (optional)
                        let kp = KeypointOp(
                          forStars: false,
                          frame: frame,
                          mode: .earthAligned,
                          limiter: self.keypointLimiter,
                          rawImageBytes: rawImageBytes,
                          memoryMultiplier: UInt64(config.effectiveKeypointMemoryMultiplier(for: .earth)),
                          keypointPath: config.keypointPath(frameIndex: frameIndex,
                                                            ofType: .earthAligned)
                        ) { errorString in
                            errors.append(errorString)
                            errorClosure(errorString)
                        }
                        kp.queuePriority = .high
                        kp.qualityOfService = .userInteractive
                        return kp
                    }
                }
                var ret: [Int: KeypointOp] = [:]
                for await op in taskGroup {
                    if let dep = skyKeypointOps[op.frame.frameIndex] {
                        op.addDependency(dep)
                    }
                    ret[op.frame.frameIndex] = op
                }
                return ret
            }
            allOps.append(
              contentsOf: earthKeypointOps
                .sorted { $0.key < $1.key }
                .map { $0.value }
            )
            recordAlreadyDone(.earthKeypoints,
                              consideredFrames: range.keypoint,
                              builtOps: earthKeypointOps.count)
        }

        // next assemble homography operations that depend upon the keyframes from above
        // these depend upon an array of self + neighbor keypoints
        //
        // Only for the frames we write output for: a merge warps its neighbours onto
        // itself with its own homography, so a frame outside the range needs none.
        for frame in outputFrames {
            // 3. Homographies
            let skyH = HomographyOp(
              forStars: true,
              frame: frame,
              mode: .starAligned,
              rawImageBytes: rawImageBytes
            ) { errorString in
                errors.append(errorString)
                errorClosure(errorString)
            }
            skyH.queuePriority = .veryHigh
            skyH.qualityOfService = .userInteractive
            
            // Depends on this frame's sky keypoints
            if let selfKP = skyKeypointOps[frame.frameIndex] {
                skyH.addDependency(selfKP)
            }

            // Depends on neighbors' sky keypoints.  Read from the same map that decided
            // `range.keypoint`, so every neighbour named here has an op above.
            let neighbourIndices = alignmentNeighbours[frame.frameIndex] ?? []

            for neighborIndex in neighbourIndices {
                if let neighborKP = skyKeypointOps[neighborIndex] {
                    skyH.addDependency(neighborKP)
                }
            }

            allOps.append(skyH)
            homographyOps.append(skyH)

            // ---- Earth-aligned homography (optional) ----
            if hasHorizon && processEarth {
                // Built whether or not this frame has a keypoint op, exactly as the sky
                // homography above is.  A missing keypoint op means the feature file is
                // already on disk, which is a reason to skip *detection*, not a reason
                // to skip the homography that reads it — and this used to `continue` on
                // it, so a resume with cached earth keypoints built no earth homography
                // op for those frames at all.  The merge then found no homography in
                // memory and quietly warped nothing, leaving the ground exactly as it
                // was on a run that had asked for it to be aligned.
                let earthH = HomographyOp(
                  forStars: false,
                  frame: frame,
                  mode: .earthAligned,
                  rawImageBytes: rawImageBytes
                ) { errorString in
                    errors.append(errorString)
                    errorClosure(errorString)
                }
                earthH.queuePriority = .veryHigh
                earthH.qualityOfService = .userInteractive

                if let selfEarthKP = earthKeypointOps[frame.frameIndex] {
                earthH.addDependency(selfEarthKP)
                }

                for neighborIndex in neighbourIndices {
                    if let neighborKP = earthKeypointOps[neighborIndex] {
                        earthH.addDependency(neighborKP)
                    }
                }

                allOps.append(earthH)
                homographyOps.append(earthH)
            }
        }

        // Originals read into the page cache ahead of the ops (`STAR_READ_AHEAD_MB`; nil unless
        // set).  Not for a video still being extracted: its frames are not all there to read.
        let readAhead = frames.first?.imageAccessor.imageSequence.source.progress.isComplete == true
          ? OriginalReadAhead.fromEnvironment() : nil
        // the frames whose originals this run will load
        var readAheadIndices = Set(horizonOps.keys)
          .union(skyKeypointOps.keys)
          .union(earthKeypointOps.keys)

        // ---- 4. Global validation barrier ----
        // depends upon everything above it
        // knowing all computed neighbor homographies for all frames allows
        // them to be corrected where necessary.
        //
        // Given the frames we built a homography op for, and no others.  Both
        // validation paths write a corrected homography back to every frame they are
        // handed, and a frame outside the range has no computed homography to validate
        // — including it would only overwrite its stored one from a median taken
        // without it.
        // Same report as the normal completion op below, run on its own queue because
        // `queue.cancelAllOperations()` skips every op still on that one.
        let trimAfterRun = self.trimAfterRun
        let abortCompletionOp = GraphCompletionOp {
            await readAhead?.finish()
            Log.i("Frame graph aborted")
            await trimAfterRun()
            closure(errors.elements())
        }
        let abortCompletionQueue = OperationQueue()
        let afterAbort = self.afterAbort
        let validationOp = AlignmentValidationOp(
          frames: outputFrames,
          configManager: configManager,
          errorClosure: { errorString in
              errors.append(errorString)
              errorClosure(errorString)
          },
          abortClosure: { [queue, cancelledOperations] errorString in
              // Nothing downstream can run without a homography.  Cancelled ops are
              // skipped, but that includes the completion op, so report completion
              // here or whoever waits on it hangs.
              cancelledOperations.cancelAll(on: [queue])
              // The run is over, so a pause is too: a suspended queue would hold on to the
              // cancelled operations.
              queue.isSuspended = false
              errorClosure(errorString)
              errors.append(errorString)
              abortCompletionQueue.addOperation(abortCompletionOp)
              afterAbort?()
          },
          // the ground is validated in a second pass over the frames, moving sequences only
          progressPasses: config.alignsEarth ? 2 : 1
        )
        validationOp.qualityOfService = .userInteractive
        Log.d("\(homographyOps.count) homographyOps")
        homographyOps.forEach { validationOp.addDependency($0) }
        allOps.append(validationOp)

        // A moving sequence's horizons from the consensus of every frame's detection,
        // carried along the ground that validation has just settled (`HorizonConsensus`).
        // Before the outlier ops and the merges, since both composite the two aligned
        // layers across the horizon.  Built only for frames that still have that work ahead
        // of them and no line yet: a frame whose output is written has nothing left to
        // composite.
        //
        // One op per frame, and a frame's outliers and merge wait on its own op alone: no
        // frame composites with another's consensus line, so the merges start as the lines
        // come in rather than after the last of them.
        var consensusOps: [Int: HorizonConsensusOp] = [:]
        if HorizonConsensus.applies(to: config) {
            var targets: [Int] = []
            // A line an earlier run wrote without its image — any run before the view mode
            // existed — is drawn, whatever state its frame is in: drawing it costs nothing like
            // building it, and it is what the view mode shows.
            var imageTargets: [Int] = []
            for frame in outputFrames {
                if HorizonConsensusStore.exists(frameIndex: frame.frameIndex, config: config) {
                    if !frame.imageAccessor.imageExists(frameIndex: frame.frameIndex,
                                                        ofType: .consensusHorizon,
                                                        atSize: .original) {
                        imageTargets.append(frame.frameIndex)
                    }
                } else if await frame.processingState() != .complete {
                    targets.append(frame.frameIndex)
                }
            }
            let ops = HorizonConsensusOp.ops(
              frames: frames,
              targets: targets,
              imageTargets: imageTargets,
              configManager: configManager,
              rawImageBytes: rawImageBytes
            ) { errorString in
                errors.append(errorString)
                errorClosure(errorString)
            }
            recordAlreadyDone(.horizonConsensus,
                              consideredFrames: outputFrames.map(\.frameIndex),
                              builtOps: ops.count)
            if !ops.isEmpty {
                // Every detection is a vote, including those of frames no merge waits on, so
                // every op waits on all of them — through one barrier, rather than each op
                // on every horizon op.
                let inputsReady = BlockOperation {}
                inputsReady.name = "horizon consensus inputs ready"
                inputsReady.addDependency(validationOp)
                horizonOps.values.forEach { inputsReady.addDependency($0) }
                allOps.append(inputsReady)
                for op in ops {
                    op.qualityOfService = .userInteractive
                    op.addDependency(inputsReady)
                    allOps.append(op)
                    consensusOps[op.frame.frameIndex] = op
                }
                Log.i("horizon consensus will be built for \(targets.count) frame(s) and drawn " +
                      "for \(imageTargets.count) more")
            }
        }

        // how many in each direction for final outlier classification.  Clamped at 0:
        // it is a radius, and a negative one would invert the neighbour range below.
        let numOutlierNeighbors = max(0, config.numberFinalProcessingNeighborsNeeded)

        for frame in outputFrames {
            // Outlier operations for selective and auto selective
            // every frame in the range gets an op, but it may be a nop for auto only
            if await frame.usesOutliers {
                // Actual neighbour counts, not the configured ones: calculateNeighborIndices
                // clamps to the sequence bounds, so a frame near either end has fewer —
                // possibly none at all — and charging for the configured count
                // over-reserves.  Both are populated in FrameAirplaneRemover's init, so
                // they are real counts here, never a stand-in for "not known yet".
                let aligned = await frame.numberOfAlignedFrames
                let statics = await frame.getStaticNeighborFrames().count
                let outlierOp = OutlierOp(
                  frame: frame,
                  rawImageBytes: rawImageBytes,
                  memoryMultiplier: UInt64(config.effectiveOutlierMemoryMultiplier(
                                             alignedNeighbours: aligned,
                                             staticNeighbours: statics))
                ) { errorString in
                    errors.append(errorString)
                    errorClosure(errorString)
                }

                outlierOp.addDependency(validationOp)
                if let consensusOp = consensusOps[frame.frameIndex] {
                    outlierOp.addDependency(consensusOp)
                }
                allOps.append(outlierOp)
                outlierOps[frame.frameIndex] = outlierOp
            }
        }

        // 5. Merge (depends on global validation later)
        // This is the stage that writes each frame's output image, so it runs on
        // exactly the frames that were asked for and no others.
        for frame in outputFrames {

            // Output already written.  This is the test MergeOp has always made as its
            // first act; made here it also keeps the op from reserving
            // `effectiveMergeMemoryMultiplier` × the working frame in order to read one
            // enum.  The frame's own state, not a file check: `.complete` is set from
            // the final image existing at load and cleared by anything that invalidates
            // it, so it means "written and still valid" rather than merely "written".
            if await frame.processingState() == .complete { continue }

            let aligned = await frame.numberOfAlignedFrames
            let staticNeighbours = await frame.getStaticNeighborFrames()
            let statics = staticNeighbours.count
            if readAhead != nil {
                readAheadIndices.insert(frame.frameIndex)
                readAheadIndices.formUnion(alignmentNeighbours[frame.frameIndex] ?? [])
                readAheadIndices.formUnion(staticNeighbours)
            }
            let mergeOp = MergeOp(
              frame: frame,
              rawImageBytes: rawImageBytes,
              memoryMultiplier: UInt64(config.effectiveMergeMemoryMultiplier(
                                         alignedNeighbours: aligned,
                                         staticNeighbours: statics))
            ) { errorString in
                errors.append(errorString)
                errorClosure(errorString)
            }

            mergeOp.qualityOfService = .userInteractive
            mergeOp.addDependency(validationOp)
            if let consensusOp = consensusOps[frame.frameIndex] {
                mergeOp.addDependency(consensusOp)
            }


            // add outlier dependencies for neighbor frames; will be a nop
            // if this frame doesn't use outliers.  These are frame-index
            // values, not array indices — clamp against the actual largest
            // frame index in the sequence.
            //
            // A neighbour outside the requested range has no outlier op, so nothing is
            // waited on for it: the merge loads whatever an earlier run left on disk for it,
            // and otherwise sees the same absent-neighbour decision tree features that the
            // first and last frames of a full sequence already do.
            var startOutlierFrameIndex = frame.frameIndex - numOutlierNeighbors
            var endOutlierFrameIndex = frame.frameIndex + numOutlierNeighbors
            if startOutlierFrameIndex < 0 { startOutlierFrameIndex = 0 }
            if endOutlierFrameIndex > maxFrameIndex { endOutlierFrameIndex = maxFrameIndex }

            for neighborFrameIndex in startOutlierFrameIndex...endOutlierFrameIndex {
                if let outlierOp = outlierOps[neighborFrameIndex] {
                    mergeOp.addDependency(outlierOp)
                }
            }
            
            allOps.append(mergeOp)
            mergeOps.append(mergeOp)
        }

        // 6. runs after all have finished
        // Its dependencies are the merge ops, which now exist only for the requested
        // range, so a partial run reports completion when that range is written rather
        // than waiting on frames it never built an op for.
        let outputFrameCount = range.output.count
        let completionOp = GraphCompletionOp {
            await readAhead?.finish()
            Log.i("Frame graph fully finished")
            if Log.isEnabled(.info) {
                let memoryStats = await MemoryMonitor.shared.stats()
                Log.i(memoryStats)
            }
            Log.i(DecodedFrameStore.shared.statsLine(frames: outputFrameCount))
            await trimAfterRun()
            closure(errors.elements())
        }
        Log.d("\(mergeOps.count) mergeOps")
        mergeOps.forEach { completionOp.addDependency($0) }
        // Validation and the outlier ops as well, not only the merges.
        //
        // A merge op used to be built for every frame in the range, which made it an
        // unconditional descendant of both — so waiting on the merges waited on
        // everything.  Now that a frame whose output is already written gets no merge op,
        // a sequence that is entirely up to date has none at all, and completion would
        // otherwise fire while validation was still running.  Both are cheap to depend on
        // and one of them is already an ancestor of every merge, so this only ever
        // removes a way to report done early.
        completionOp.addDependency(validationOp)
        consensusOps.values.forEach { completionOp.addDependency($0) }
        outlierOps.values.forEach { completionOp.addDependency($0) }
        allOps.append(completionOp)

        // What the frame gates below are made from.  Gathered before the cancel check: each is a
        // hop into a frame actor, and nothing may suspend between that check and the enqueue.
        let source = frames.first?.imageAccessor.imageSequence.source
        var gateNeighbours = alignmentNeighbours
        if source != nil {
            await beforeFrameGates?()
            for frame in frames {
                gateNeighbours[frame.frameIndex, default: []] += await frame.getStaticNeighborFrames()
            }
        }

        // A cancel arrived while this build was still constructing its graph. There was
        // nothing queued for it to cancel, so enqueueing now would run the very work the
        // caller asked to stop.
        guard cancelGeneration == generationOnEntry else {
            Log.i("FrameGraphBuilder: build cancelled before it enqueued; dropping its \(allOps.count) operations")
            // tell the caller, so it does not wait for a completion that will never come.
            cancelledClosure?()
            return
        }

        // Ops that read a frame of a video that is still being extracted wait for it.  Nothing is added for an image sequence.
        var frameGates: [FrameAvailableOp] = []
        if let source {
            let sampled = temporalStaticHorizon
              ? TemporalHorizonDetector.sampleIndices(frameCount: source.frameCount, count: config.temporalHorizonSampleCount)
              : []
            frameGates = addFrameAvailabilityDependencies(
              to: allOps, source: source, neighbours: gateNeighbours,
              sampledFrames: sampled, sampledBy: staticMergedHorizonOp)
            // The frames the static horizon samples are spread over the whole video, so they are what a seekable one extracts
            // first: it is the one step every keypoint op waits on.
            if staticMergedHorizonOp != nil, !sampled.isEmpty {
                source.prioritize(sampled, reason: .pipelineSample)
            }
        }

        // Started before the add, so it is running (and hears every demand) when the first op
        // loads, and no completion can stop it before it starts.  Nothing suspends here.
        if let readAhead, let accessor = frames.first?.imageAccessor {
            readAhead.start(paths: readAheadIndices.sorted().compactMap {
                accessor.nameForImage(frameIndex: $0, ofType: .original, atSize: .original)
            })
        }

        // counted before the add, so no completion can find this build still holding off the trim
        enqueued = true
        buildsEnqueued += 1
        await withCheckedContinuation { continuation in
            frameAvailabilityQueue.addOperations(frameGates, waitUntilFinished: false)
            queue.addOperations(allOps, waitUntilFinished: false)
            continuation.resume()
        }
        await afterEnqueue?()

        // A frame whose output is already written and still valid gets no merge op, which
        // on a resumed run is most of them.
        recordAlreadyDone(.merge, consideredFrames: range.output, builtOps: mergeOps.count)

        // Every op this run will have now exists, so the per-type counts in
        // `frameGraphViewModel` are final and a type with none of them has nothing to do
        // rather than not having been reached yet.  Deliberately not in the two error
        // paths above: neither of them builds a graph, and both end the run.
        let alreadyDoneReport = alreadyDone
        await MainActor.run {
            frameGraphViewModel.finishedBuildingGraph(alreadyDone: alreadyDoneReport)
        }
    }
    
    /// Re-enqueue horizon refinement and merge for the given frames after a
    /// manual horizon reference edit.
    ///
    /// - `refinementFrames`: interpolated frames whose merged horizon mask must
    ///   be recomputed (each gets a `HorizonRefinementOp`).
    /// - `mergeFrames`: frames with existing output that need re-compositing
    ///   with the updated horizon (each gets a `MergeOp` depending on the
    ///   matching refinement op when one exists).
    /// - `sequenceFrames`: every frame of the sequence.  Where the horizon consensus
    ///   applies, the refined and re-merged frames' consensus lines are built again from
    ///   them, between the refinements and the merges; without them, those frames
    ///   composite with their merged masks until a full run rebuilds the lines.
    /// - `refinementCompletion`: per-frame callback fired when each refinement
    ///   op finishes — used by callers to refresh overlays.
    ///
    /// Running everything through the operation queue means refinement honors
    /// `numberOfFramesToProcessConcurrently` and the `MemoryMonitor` budget,
    /// and shows up in the operations panel rather than spawning unbounded
    /// concurrent tasks.
    ///
    /// A cancel that lands before the operations are queued drops them all: `cancelledClosure`
    /// is called instead of `completion`.  `cancelledSince` is a `cancelMark` the caller read
    /// earlier; without it, only a cancel after entry counts.
    public func enqueueHorizonRefinement(
      refinementFrames: [FrameAirplaneRemover],
      mergeFrames: [FrameAirplaneRemover],
      sequenceFrames: [FrameAirplaneRemover] = [],
      refinementCompletion: @escaping @Sendable (FrameAirplaneRemover) async -> Void = { _ in },
      errorClosure: @escaping @Sendable (String) -> Void,
      completion: @escaping @Sendable ([String]) -> Void,
      cancelledClosure: (@Sendable () -> Void)? = nil,
      cancelledSince: Int? = nil,
      resumingPause: Bool = true
    ) async {
        // A pause left over with nothing to hold does not carry into this run.  One that is holding
        // another run's operations stays: these join them.
        if resumingPause && queue.operationCount == 0 { resume() }
        let generationOnEntry = cancelledSince ?? cancelGeneration
        buildsInProgress += 1
        var enqueued = false
        defer {
            buildsInProgress -= 1
            if enqueued { buildsEnqueued -= 1 }
        }
        guard let configManager else {
            completion(["cannot enqueue horizon refinement without config manager"])
            return
        }
        let config = await configManager.config()
        // The reservation unit, not the source frame size: multipliers were derived at
        // the 16-bit working depth, so an 8-bit source must not halve them.
        let rawImageBytes = config.workingFrameBytes

        let errors = FrameErrorLog()

        var refinementOps: [Int: HorizonRefinementOp] = [:]
        for frame in refinementFrames {
            let op = HorizonRefinementOp(
              frame: frame,
              rawImageBytes: rawImageBytes,
              memoryMultiplier: UInt64(config.effectiveHorizonMemoryMultiplier()),
              errorClosure: { errorString in
                  errors.append(errorString)
                  errorClosure(errorString)
              },
              onCompletion: refinementCompletion
            )
            op.qualityOfService = .userInteractive
            refinementOps[frame.frameIndex] = op
        }

        // Each frame is an actor, and each of these is a hop into it that waits behind
        // whatever that frame is doing — which, when this is a second refinement over a
        // sequence still finishing the first, is a merge.  Asked of every frame at once
        // they overlap; asked in a loop they add up, and they add up in front of the user,
        // who is waiting for these operations to appear.
        let neighbourCounts = await withTaskGroup(
          of: (Int, aligned: Int, statics: Int).self
        ) { group in
            for frame in mergeFrames {
                group.addTask {
                    (frame.frameIndex,
                     aligned: await frame.numberOfAlignedFrames,
                     statics: await frame.getStaticNeighborFrames().count)
                }
            }
            var counts: [Int: (aligned: Int, statics: Int)] = [:]
            for await (index, aligned, statics) in group {
                counts[index] = (aligned: aligned, statics: statics)
            }
            return counts
        }

        var mergeOps: [MergeOp] = []
        for frame in mergeFrames {
            let counts = neighbourCounts[frame.frameIndex]
            let aligned = counts?.aligned ?? 0
            let statics = counts?.statics ?? 0
            let mergeOp = MergeOp(
              frame: frame,
              rawImageBytes: rawImageBytes,
              memoryMultiplier: UInt64(config.effectiveMergeMemoryMultiplier(
                                         alignedNeighbours: aligned,
                                         staticNeighbours: statics))
            ) { errorString in
                errors.append(errorString)
                errorClosure(errorString)
            }
            mergeOp.qualityOfService = .userInteractive
            if let refinementOp = refinementOps[frame.frameIndex] {
                mergeOp.addDependency(refinementOp)
            }
            mergeOps.append(mergeOp)
        }

        // The horizon consensus is anchored on the references that were just edited, so the
        // lines of every frame being refined or re-merged are built again — after the
        // refinements, whose detections vote, and before the merges that composite with them.
        var consensusOps: [Operation] = []
        if HorizonConsensus.applies(to: config), !sequenceFrames.isEmpty {
            let targets = Set(refinementFrames.map(\.frameIndex))
              .union(mergeFrames.map(\.frameIndex)).sorted()
            let ops = HorizonConsensusOp.ops(
              frames: sequenceFrames,
              targets: targets,
              configManager: configManager,
              rawImageBytes: rawImageBytes
            ) { errorString in
                errors.append(errorString)
                errorClosure(errorString)
            }
            if !ops.isEmpty {
                // the refined detections all vote, so every op waits on every refinement
                let inputsReady = BlockOperation {}
                inputsReady.name = "horizon consensus inputs ready"
                refinementOps.values.forEach { inputsReady.addDependency($0) }
                consensusOps.append(inputsReady)
                let byFrame = Dictionary(ops.map { ($0.frame.frameIndex, $0) },
                                         uniquingKeysWith: { first, _ in first })
                for op in ops {
                    op.qualityOfService = .userInteractive
                    op.addDependency(inputsReady)
                    consensusOps.append(op)
                }
                for mergeOp in mergeOps {
                    if let consensusOp = byFrame[mergeOp.frame.frameIndex] {
                        mergeOp.addDependency(consensusOp)
                    }
                }
            }
        }

        let trimAfterRun = self.trimAfterRun
        let completionOp = GraphCompletionOp {
            await trimAfterRun()
            completion(errors.elements())
        }
        refinementOps.values.forEach { completionOp.addDependency($0) }
        mergeOps.forEach { completionOp.addDependency($0) }
        consensusOps.forEach { completionOp.addDependency($0) }

        let sortedRefinements = refinementOps.values
            .sorted { $0.frame.frameIndex < $1.frame.frameIndex }
        let allOps: [Operation] = sortedRefinements + consensusOps + mergeOps + [completionOp]
        // Cancelled while this was being set up: see `build`.  Nothing suspends from here to the enqueue.
        guard cancelGeneration == generationOnEntry else {
            Log.i("FrameGraphBuilder: horizon refinement cancelled before it enqueued; dropping its \(allOps.count) operations")
            cancelledClosure?()
            return
        }
        enqueued = true
        buildsEnqueued += 1
        await withCheckedContinuation { continuation in
            queue.addOperations(allOps, waitUntilFinished: false)
            continuation.resume()
        }
    }

    // MARK: - Pause

    /// Start no more operations until `resume()`.  The ones already running finish, including
    /// those still waiting on a resource gate (memory, CPU, disk): they have started.  Only the
    /// frame queue is suspended: previews are still drawn, and a video's frames are still waited
    /// for as they are extracted.  The run's completion is an operation on the suspended queue, so
    /// a paused run is never reported as finished.
    ///
    /// Nonisolated (`OperationQueue` is thread safe) so that a caller can change this and its own
    /// record of it without suspending in between.
    public nonisolated func pause() {
        queue.isSuspended = true
        Log.i("FrameGraphBuilder: paused")
    }

    /// Carry on after `pause()`.  Nothing happens if not paused.
    public nonisolated func resume() {
        guard queue.isSuspended else { return }
        queue.isSuspended = false
        Log.i("FrameGraphBuilder: resumed")
    }

    public nonisolated var isPaused: Bool { queue.isSuspended }

    /// Cancel all queued and running operations, and clear any pause.
    ///
    /// Queued operations are skipped immediately.  Running operations finish
    /// their current async step and then mark themselves finished.  The
    /// `GraphCompletionOp` will be cancelled and its closure will not fire
    /// (a build or refinement dropped before it enqueued calls its `cancelledClosure` instead),
    /// so callers that track processing state (e.g. `isProcessingFrames`)
    /// must reset that state themselves after calling this method.
    public func cancelAllOperations() {
        cancelGeneration += 1
        OriginalReadAhead.stopAll()
        cancelledOperations.cancelAll(on: [queue, previewQueue, frameAvailabilityQueue])
        // After the cancel, so nothing starts that has not been cancelled.  A suspended queue
        // never lets go of its cancelled operations, and the next run is not paused.
        resume()
        Log.i("FrameGraphBuilder: all operations cancelled")
        trimGPUPoolsWhenIdle()
    }

    /// Cancel everything, and wait until what was already running has stopped.
    ///
    /// `cancelAllOperations` only marks: an operation already executing runs on to its
    /// next cancellation check, or to completion.  A caller about to build a *second*
    /// graph over the same frames has to wait for that — the new graph starts by deleting
    /// the artifacts a settings change invalidated, and the old graph's stragglers are
    /// still writing some of them.
    ///
    /// Polled rather than `waitUntilAllOperationsAreFinished`, which blocks its thread;
    /// this is an actor, and blocking it would stall every other call into it — including
    /// the ones the operations themselves make on their way out.
    ///
    /// The preview queue is cancelled but, by default, not waited on: it draws thumbnails, and nothing
    /// there writes an artifact the next graph would delete.  A caller about to delete the folders those
    /// previews are written into passes `includingPreviews`.
    ///
    /// Returns whether the queue actually drained.  The timeout is a backstop against a
    /// wedged operation holding the caller forever; a run started anyway is worse than
    /// waiting, but hanging is worse than both.
    @discardableResult
    public func cancelAllOperationsAndWait(
      timeout: Duration = .seconds(120),
      includingPreviews: Bool = false
    ) async -> Bool {
        cancelAllOperations()
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while queue.operationCount > 0 || buildsInProgress > 0
                || (includingPreviews && previewQueue.operationCount > 0) {
            guard ContinuousClock.now < deadline else {
                Log.w("FrameGraphBuilder: \(queue.operationCount) operation(s) still " +
                      "running \(timeout) after being cancelled; going ahead anyway")
                return false
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        Log.i("FrameGraphBuilder: the operation queue has drained")
        cancelledOperations.purge()
        trimGPUPoolsIfIdle()
        return true
    }

    public func debugPrint() {
        Log.d("========== OperationQueue ==========")
        Log.d("Name: \(queue.name ?? "nil")")
        Log.d("Max Concurrent Operation Count: \(queue.maxConcurrentOperationCount)")
        Log.d("Quality of Service: \(queue.qualityOfService)")
        Log.d("Is Suspended: \(queue.isSuspended)")
        Log.d("Operation Count: \(queue.operationCount)")
        Log.d("-------- Preview Queue -------------")
        Log.d("Name: \(previewQueue.name ?? "nil")")
        Log.d("Max Concurrent Operation Count: \(previewQueue.maxConcurrentOperationCount)")
        Log.d("Operation Count: \(previewQueue.operationCount)")
        Log.d("------------------------------------")

        let operations = queue.operations

        for (index, op) in operations.enumerated() {
            Log.d("Operation #\(index):")
            Log.d("  Name: \(op.name ?? "nil")")
            Log.d("  Class: \(type(of: op))")
            Log.d("  isReady: \(op.isReady)")
            Log.d("  isExecuting: \(op.isExecuting)")
            Log.d("  isFinished: \(op.isFinished)")
            Log.d("  isCancelled: \(op.isCancelled)")
            Log.d("  queuePriority: \(op.queuePriority)")
            Log.d("  qualityOfService: \(op.qualityOfService)")
            Log.d("  completionBlock set: \(op.completionBlock != nil)")

            if !op.dependencies.isEmpty {
                Log.d("  Dependencies:")
                for dep in op.dependencies {
                    Log.d("    - \(dep.name ?? "unnamed") [\(type(of: dep))] finished: \(dep.isFinished)")
                }
            } else {
                Log.d("  Dependencies: none")
            }

            Log.d("------------------------------------")
        }

        Log.d("====================================")
    }
}

