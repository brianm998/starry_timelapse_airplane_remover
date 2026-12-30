import Foundation
import StarCppBridge
import logging

/*
 This operation takes the full detected homography for the entire sequence,
 and then cleans it up to make sure it is not wrong anywhere.
 */
final class AlignmentValidationOp: AsyncOperation, @unchecked Sendable {
    let frames: [FrameAirplaneRemover]
    let configManager: ConfigManager
    let errorClosure: (String) -> Void
    /// Called instead of `errorClosure` when validation cannot produce a homography for
    /// any frame.  Everything downstream needs one, so the caller should end the run.
    let abortClosure: ((String) -> Void)?

    /// How many times over the frames this op reports its progress: once per pass that
    /// reads every frame's stored homography, which is where the time goes.  Static is
    /// one; a moving sequence with earth alignment validates the ground as well.
    let progressPasses: Int

    /// Counts one frame of progress into the processing rows.
    private func reportFrameDone() {
        Task { @MainActor in
            frameGraphViewModel.advanceUnits(ofType: .alignmentValidation)
        }
    }

    init(
      frames: [FrameAirplaneRemover],
      configManager: ConfigManager,
      errorClosure: @escaping (String) -> Void,
      abortClosure: ((String) -> Void)? = nil,
      progressPasses: Int = 1
    ) {
        self.progressPasses = progressPasses
        self.frames = frames
        self.configManager = configManager
        self.errorClosure = errorClosure
        self.abortClosure = abortClosure
        super.init(for: .alignmentValidation)
        self.name = "alignment validation"
        let total = frames.count * progressPasses
        Task { @MainActor in
            frameGraphViewModel.setUnits(ofType: .alignmentValidation, total: total)
        }
    }

    /// True when this op, its task, or any dependency was cancelled.  A Stop cancels the
    /// queue's operations in no particular order, so a homography op cancelled first
    /// finishes at once and can release this op to run before its own `cancel()` arrives.
    /// It then finds nothing stored, which is a consequence of the Stop and not a failure.
    private var wasCancelled: Bool {
        isCancelled || Task.isCancelled || dependencies.contains(where: \.isCancelled)
    }

    override func asyncExecute() async {
        if wasCancelled {
            Log.i("alignment validation cancelled")
            return
        }
        do {
            Log.d("start")
            await logStarFit()
            let config = await configManager.config()
            if config.tripodHeadWasMoving {
                await validateMovingStarAlignment()
                // an abort cancels this op: there is no earth alignment to validate either
                if self.isCancelled { return }
            } else {
                // tripod was stationary
                try await self.validateStaticStarAlignment()
            }
            // Only the moving case has an earth homography to validate: a stationary
            // tripod's ground needs no warp, so FrameGraphBuilder computes none — see
            // `processEarth` there.
            if config.alignsEarth {
                await validateMovingEarthAlignment()
            }
        } catch {
            let str = "error during alignment validation: \(error)"
            Log.e(str)
            errorClosure(str)
        }
        Log.d("end")
    }

    /// How well the stars fit across the frame, over every sky pair this run measured.
    /// Nothing when every homography came from disk.
    private func logStarFit() async {
        var total = StarFitGrid()
        for frame in frames {
            if let fit = await frame.getStarFit() { total += fit }
        }
        guard let summary = total.summaryLine() else { return }
        for line in total.tableLines() { Log.d(line) }
        Log.i(summary)
    }

    // runs on a static sequence after homography is known for each frame and its neighbors
    // finds the 'best' homography and applies it to all frames, to keep the video smooth.
    public func validateStaticStarAlignment() async throws {
        Log.d("doing static star alignment validation")
        var homographies: [HomographyResultsCodable] = []
        // the frame size scales how far a warp may move
        let size = await configManager.config()
        let width = size.imageWidth, height = size.imageHeight
        for frame in frames {
            if let homography = await frame.getNeighborStarHomography(),
               homography.looksAligned(imageWidth: width, imageHeight: height)
            {
                homographies.append(homography)
            }
            reportFrameDone()
        }
        Log.d("found \(homographies.count) neighbor homography groups")

        if homographies.isEmpty {
            // Nothing passed the strict test.  Aborting here strands every frame at
            // "star alignment complete" (issue #5: a cloudy 25MP sequence where every
            // frame had at least one suspect neighbor warp), so use the least doubtful
            // sets instead and say so.
            let candidates = await measuredStarHomographies()
            let fallback = leastDoubtfulHomographies(among: candidates,
                                                     imageWidth: width,
                                                     imageHeight: height)
            if !fallback.isEmpty {
                Log.w("no frame's neighbor homographies all passed the alignment checks; " +
                      "using the \(fallback.count) least doubtful of \(frames.count) instead")
                homographies = fallback
            } else if let fast = consistentFastHomographies(among: candidates,
                                                            imageWidth: width,
                                                            imageHeight: height)
            {
                // No warp is within the limit, but the sets agree on how fast the sky
                // moves, which bad fits on cloud do not.
                var message = "stars move \(String(format: "%.1f", fast.shift))px per frame, "
                message += "above the expected limit; using the \(fast.sets.count) of "
                message += "\(frames.count) neighbor homography sets that agree on it"
                Log.w(message)
                homographies = fast.sets
            }
        }

        guard let median = medianHomography(among: homographies) else {
            if wasCancelled {
                Log.i("alignment validation cancelled")
                return
            }
            Log.e("ERROR, canceling no homographies found")
            let message = "no usable star alignment was found between these frames, " +
              "so the sequence cannot be processed"
            self.cancel()
            // Cancelling this op alone is not enough: a cancelled op still finishes, which
            // releases its dependents to run with no homography stored for any frame.
            if let abortClosure {
                abortClosure(message)
            } else {
                errorClosure(message)
            }
            return
        }
        Log.d("found median homography at frameIndex \(median.frameIndex) " +
              "with \(median.total) neighbors")

        let config = await configManager.config()

        // One median per offset assumes every consecutive gap is one nominal step of
        // time.  Measure the gaps that were not — a ramped interval settling at dusk,
        // a stalled buffer — so the pairs spanning them get a warp scaled to the time
        // that actually passed instead of a full step's worth.  A long gap nothing could
        // measure gets no warp across it at all.  Empty on the sequences the assumption
        // holds for, which keeps the stamped entries bit-identical there.
        let gaps = await measureCaptureGaps(median: median, config: config)
        // a Stop skips image loads, so some gaps may be unmeasured: stamp nothing from them
        try Task.checkCancellation()

        // apply the chosen median homography to all frames
        var stamped: [Correction] = []
        for frame in frames {
            // only if this frame has the standard number of neighbor frames
            // ignore ones which have been set differently
            if !config.overriddenNeighborCount(for: frame.frameIndex) {
                // Rebuild the set around *this* frame's own neighbor list instead of
                // copying the median frame's.  Shifting every neighbor index by a
                // constant, which is what this used to do, keeps the source's count and
                // offset shape, and the source can legitimately have a truncated shape:
                // with numberAlignedNeighborFrames = 8, frame 0 of a 19 frame sequence
                // has 4 neighbors and frame 17 has 5, so a median landing on an end frame
                // handed every interior frame a 5 offset set.  The merge looks its
                // homography up by offset (ia_align_and_median_merge), so the three
                // missing offsets silently dropped three of that frame's eight sources.
                let neighborFrameIndices = await frame.getAlignmentFrameIndices()
                let warps = cadenceAwareNeighborHomography(
                  from: median,
                  toFrameIndex: frame.frameIndex,
                  targetNeighborFrameIndices: neighborFrameIndices,
                  anomalousGaps: gaps.anomalies,
                  excludedGaps: gaps.excluded
                )
                if warps.isEmpty, !neighborFrameIndices.isEmpty {
                    Log.w("static cadence check: frame \(frame.frameIndex) has no neighbour " +
                          "whose shift is known, so it is not merged with any")
                }
                stamped.append(
                  (frame, HomographyResultsCodable(for: frame.frameIndex, with: warps))
                )
            }
        }
        await store(stamped, type: .star)
        Log.d("done validating static star alignment")
    }

    private typealias Correction = (frame: FrameAirplaneRemover, results: HomographyResultsCodable)

    /// Gives each frame its corrected set and stores them all in one transaction, which is
    /// complete when this returns: later ops and a later run read the same rows.
    private func store(_ corrections: [Correction],
                       type: HomographyDatabase.HomographyType) async
    {
        guard !corrections.isEmpty else { return }
        // before the commit, so that a stop in between leaves no aligned image behind that
        // the stored rows do not describe
        for (frame, results) in corrections {
            await frame.adopt(results, type: type)
        }
        do {
            try await configManager.homographyDatabase.write(corrections.map(\.results),
                                                             type: type)
        } catch {
            Log.w("unable to persist corrected \(type.rawValue) homographies: \(error)")
        }
        if type == .earth { await earthHomographyChain.invalidate() }
        for (frame, results) in corrections {
            await frame.notifyObserver(of: results, type: type)
        }
    }

    /// Every frame's stored star homography set.
    private func measuredStarHomographies() async -> [HomographyResultsCodable] {
        var candidates: [HomographyResultsCodable] = []
        for frame in frames {
            if let homography = await frame.getNeighborStarHomography() {
                candidates.append(homography)
            }
        }
        return candidates
    }

    /// What is known about the capture gaps between consecutive frames, each keyed by
    /// its lower frame index.
    private struct CaptureGaps {
        /// Gaps measured as something other than one nominal step, with their duration
        /// in steps.  Empty in the common case, which leaves the stamping path untouched.
        var anomalies: [Int: Double] = [:]
        /// Long gaps nothing could measure: no warp across them is known.
        var excluded: Set<Int> = []
    }

    /// Keypoint-position matching decides most gaps for free; the ones it cannot —
    /// twilight frames where the strongest keypoints sit on clouds and fixed-pattern
    /// sensor content, and any gap genuinely shorter than a third of a step — are
    /// measured from the original images by phase correlation.  What neither can
    /// measure is checked against the frames' capture times.
    private func measureCaptureGaps(
      median: HomographyResultsCodable,
      config: Config
    ) async -> CaptureGaps {
        let sorted = frames.sorted { $0.frameIndex < $1.frameIndex }
        guard sorted.count >= 2 else { return CaptureGaps() }
        // the lower frame of every pair of consecutive frames
        let gaps = zip(sorted, sorted.dropFirst()).compactMap { frame, next in
            next.frameIndex == frame.frameIndex + 1 ? frame.frameIndex : nil
        }

        // the model of one nominal step: the median's +1 entry, or the inverse of
        // its -1 entry when the median frame had no later neighbour
        var oneStep: [Double]? = nil
        for entry in median.neighborHomography {
            guard let h = entry.homography else { continue }
            let offset = entry.frameIndex - median.frameIndex
            if offset == 1 { oneStep = h; break }
            if offset == -1, oneStep == nil { oneStep = CaptureCadence.invert3x3(h) }
        }

        var spans: [Int: Double] = [:]
        if let oneStep {
            spans = await measuredSpans(sorted: sorted, config: config, oneStep: oneStep)
        } else {
            Log.w("static cadence check: the median homography set has no one-step entry " +
                  "to model a nominal gap with, so no gap can be measured from the sky")
        }

        var result = CaptureGaps()
        result.anomalies = spans.filter {
            abs($0.value - 1.0) > CaptureCadence.anomalyTolerance
        }
        for (gap, span) in result.anomalies.sorted(by: { $0.key < $1.key }) {
            Log.i("""
                  static cadence check: the capture gap between frames \
                  \(gap) and \(gap + 1) measures \(String(format: "%.2f", span)) \
                  of the nominal interval — pairs spanning it get a warp \
                  scaled to match
                  """)
        }

        let unmeasured = gaps.filter { spans[$0] == nil }
        var timesTrusted = false
        if !unmeasured.isEmpty {
            let times = await captureTimes(of: sorted)
            (result.excluded, timesTrusted) =
              CaptureCadence.longUnmeasuredGaps(times: times, unmeasured: unmeasured)
        }
        for gap in result.excluded.sorted() {
            Log.w("static cadence check: the capture gap between frames \(gap) and " +
                  "\(gap + 1) is long and could not be measured, so frames are not " +
                  "merged with neighbours across it")
        }
        Log.i(staticCadenceSummary(gapCount: gaps.count,
                                   anomalousCount: result.anomalies.count,
                                   unmeasured: unmeasured,
                                   excludedCount: result.excluded.count,
                                   timesTrusted: timesTrusted))
        return result
    }

    /// The capture time of each frame's original, read only when a gap needs it.
    private func captureTimes(of sorted: [FrameAirplaneRemover]) async -> [Int: TimeInterval] {
        var paths: [Int: String] = [:]
        for frame in sorted {
            paths[frame.frameIndex] = frame.imageAccessor.nameForImage(
              frameIndex: frame.frameIndex, ofType: .original, atSize: .original)
        }
        let files = paths
        // header reads are blocking native work: not for a cooperative-pool thread
        return await NativeWork.run { CaptureTimes.read(files) }
    }

    /// The duration in nominal steps of every gap the sky could measure.
    private func measuredSpans(
      sorted: [FrameAirplaneRemover],
      config: Config,
      oneStep: [Double]
    ) async -> [Int: Double] {
        // Tier 1: keypoint positions, loaded concurrently.  Deliberately not through
        // keypointCache, which pins entries for the run — the positions are a few
        // hundred KB where the cached feature sets are megabytes of descriptors.
        let loadStart = Date()
        var positions: [Int: [(x: Double, y: Double)]] = [:]
        await withTaskGroup(of: (Int, [(x: Double, y: Double)])?.self) { taskGroup in
            var inFlight = 0
            for frame in sorted {
                let frameIndex = frame.frameIndex
                guard let path = config.existingKeypointPath(frameIndex: frameIndex,
                                                             ofType: .starAligned)
                else { continue }
                if inFlight >= 8, let result = await taskGroup.next() {
                    if let (index, points) = result { positions[index] = points }
                    inFlight -= 1
                }
                taskGroup.addTask {
                    // A YAML parse is blocking native work: not for a cooperative-pool thread.
                    await NativeWork.run {
                        guard let features = OCVFeatureSet.load(fromFilename: path)
                        else { return nil }
                        return (frameIndex, features.keypointPositions())
                    }
                }
                inFlight += 1
            }
            for await result in taskGroup {
                if let (index, points) = result { positions[index] = points }
            }
        }

        Log.i("static cadence check: loaded keypoint positions for " +
              "\(positions.count) frames in " +
              "\(String(format: "%.1f", -loadStart.timeIntervalSinceNow))s")

        var spans: [Int: Double] = [:]
        var undecided: [Int] = []
        for (frame, next) in zip(sorted, sorted.dropFirst()) {
            guard next.frameIndex == frame.frameIndex + 1 else { continue }
            let gap = frame.frameIndex
            if let earlier = positions[gap],
               let later = positions[gap + 1],
               let span = CaptureCadence.measuredStarSpan(from: earlier,
                                                          to: later,
                                                          oneStep: oneStep)
            {
                spans[gap] = span
            } else {
                undecided.append(gap)
            }
        }

        // Tier 2: the images themselves, for the gaps keypoints could not decide.
        // Bounded: a sequence with no usable stars anywhere would otherwise decode
        // every frame twice here for answers it cannot give.
        let tier2Limit = 64
        if undecided.count > tier2Limit {
            Log.w("static cadence check: \(undecided.count) gaps have no keypoint " +
                  "answer, measuring the first \(tier2Limit) from the images and " +
                  "leaving the rest unmeasured")
        }
        if !undecided.isEmpty {
            let framesByIndex = Dictionary(uniqueKeysWithValues:
                                             sorted.map { ($0.frameIndex, $0) })
            let crops = await skyCrops(for: sorted[0])

            // originals seen by this pass, kept only as long as a nearby gap can
            // still want them
            var images: [Int: PixelatedImage] = [:]
            func image(_ index: Int) async -> PixelatedImage? {
                if let held = images[index] { return held }
                guard let frame = framesByIndex[index] else { return nil }
                guard let loaded = try? await frame.imageAccessor.load(
                        frameIndex: index, type: .original, atSize: .original)
                else { return nil }
                images[index] = loaded
                return loaded
            }

            let toMeasure = undecided.sorted().prefix(tier2Limit)
            for gap in toMeasure {
                for held in images.keys where held < gap - 2 {
                    images.removeValue(forKey: held)
                }
                guard let earlier = await image(gap),
                      let later = await image(gap + 1)
                else { continue }
                if let span = CaptureCadence.consensusSpan(
                     from: earlier, to: later, oneStep: oneStep, crops: crops)
                {
                    spans[gap] = span
                }
            }

            // Tier 2b: the leftovers, measured over a longer baseline.  Clouds
            // deform and decorrelate over a few frames while the stars stay
            // identical, so a pair a few steps apart is more star-dominated than
            // the gap's own pair — the gap's duration is the baseline's measured
            // span minus its other, already-decided gaps.  Two baselines have to
            // agree before the answer is believed.
            let leftover = toMeasure.filter { spans[$0] == nil }
            for gap in leftover {
                for held in images.keys where held < gap - 2 {
                    images.removeValue(forKey: held)
                }
                var estimates: [Double] = []
                for (a, b) in [(gap - 1, gap + 1), (gap, gap + 2),
                               (gap - 2, gap + 1), (gap, gap + 3)] {
                    guard framesByIndex[a] != nil, framesByIndex[b] != nil
                    else { continue }
                    var known = 0.0
                    var allDecided = true
                    for other in a..<b where other != gap {
                        if let span = spans[other] {
                            known += span
                        } else {
                            allDecided = false
                            break
                        }
                    }
                    guard allDecided,
                          let earlier = await image(a),
                          let later = await image(b),
                          let total = CaptureCadence.consensusSpan(
                            from: earlier, to: later, oneStep: oneStep, crops: crops)
                    else { continue }
                    let estimate = total - known
                    guard estimate > -0.05 else { continue }
                    estimates.append(max(0.0, estimate))
                    if estimates.count >= 2 { break }
                }
                if estimates.count >= 2, abs(estimates[0] - estimates[1]) <= 0.25 {
                    spans[gap] = (estimates[0] + estimates[1]) / 2
                }
            }
        }

        return spans
    }

    /// Squares of sky to phase-correlate, spread across the frame's width and kept
    /// in the *upper* sky.  Up there twilight leaves the stars alone; the band just
    /// above the horizon is where the dusk glow and the clouds live, and a crop
    /// placed there is what let fixed-pattern content win the correlation.  Several
    /// crops rather than one because `CaptureCadence.consensusSpan` only believes
    /// answers that agree across them.
    private func skyCrops(for frame: FrameAirplaneRemover) async -> [(x: Int, y: Int, size: Int)] {
        let width = frame.width
        let height = frame.height
        var skyBottom = Int(Double(height) * 0.45)
        // Not without horizon detection: asking for the mask makes one, and a static sequence's is made from every frame of the
        // sequence, so a run stopped by --last-frame would wait for video frames it never needs.
        if await configManager.config().horizonDetectionEnabled,
           let mask = try? await frame.loadOrCreateFinalHorizonMask() {
            // the smaller of the two bounds is the highest ground anywhere
            let top = min(mask.horizonTopY, mask.horizonBottomY)
            if top > height / 4 { skyBottom = top - 200 }
        }
        let y = max(0, (skyBottom * 3) / 20)
        var size = 1600
        size = min(size, (skyBottom * 9) / 20, width / 3 - 8)
        size = max(size, 64)
        return [width / 6, width / 2, (5 * width) / 6].map { centerX in
            (x: max(0, min(centerX - size / 2, width - size - 1)),
             y: min(y, height - size - 1),
             size: size)
        }
    }


    func validateMovingStarAlignment() async {
        Log.d("validateMovingStarAlignment (gap-fill approach) \(frames.count) frames")

        // Build entries that stay parallel to `frames`.  Frames whose
        // homography is missing are kept (homography == nil) and treated as
        // bad — squashing them out would mis-align array indices with the
        // frames array and we would write each fixed homography to the wrong
        // FrameAirplaneRemover.  Each entry carries its own frame so we never
        // need to look up `frames[idx]` from a homography-array index.
        var entries: [GapFillEntry] = []
        // the sets the frames hold now, which an earlier pass may have substituted
        var current: [HomographyResultsCodable?] = []
        for frame in frames {
            // also remember each frame's neighbor structure up front, since
            // for nil-homography entries we still need it when retargeting
            // a good homography onto this frame.
            let homography = await frame.getNeighborStarHomography()
            let neighborFrameIndices = await frame.getAlignmentFrameIndices()
            entries.append(
              GapFillEntry(
                frame: frame,
                // never a substitute: every pass judges what the aligner measured
                homography: homography?.measured,
                neighborFrameIndices: neighborFrameIndices
              )
            )
            current.append(homography)
            reportFrameDone()
        }

        let nonNilCount = entries.lazy.filter { $0.homography != nil }.count
        guard nonNilCount > 0 else {
            if wasCancelled {
                Log.i("alignment validation cancelled")
                return
            }
            Log.e("No homography results found")
            let message = "no usable star alignment was found between these frames, " +
              "so the sequence cannot be processed"
            self.cancel()
            // see validateStaticStarAlignment: cancelling this op alone releases its dependents
            if let abortClosure {
                abortClosure(message)
            } else {
                errorClosure(message)
            }
            return
        }
        Log.d("validateMovingStarAlignment (gap-fill approach) \(nonNilCount) homographies of \(entries.count) frames")

        let config = await configManager.config()

        // The measured sets, captured before this pass rewrites anything, so that every
        // consistency judgement below is made against what the aligner actually said
        // rather than against a substitute an earlier iteration installed.
        var indexByFrameIndex: [Int: Int] = [:]
        for (index, entry) in entries.enumerated() {
            indexByFrameIndex[entry.frame.frameIndex] = index
        }
        let measured: [HomographyResultsCodable?] = entries.map(\.homography)
        func measuredSet(_ frameIndex: Int) -> HomographyResultsCodable? {
            guard let index = indexByFrameIndex[frameIndex] else { return nil }
            return measured[index]
        }

        // Cross-frame consistency, when the frame size is known well enough to measure
        // it.  Judged against every measured partner: the score is a median over a
        // frame's neighbors, so a bad partner or two cannot condemn a good frame, and
        // there are no classifications yet to restrict it to.
        let probes = HomographyReciprocity.probePoints(width: config.imageWidth,
                                                       height: config.imageHeight)
        if probes == nil {
            Log.w("skipping the star homography reciprocity check: frame size is " +
                  "\(config.imageWidth)x\(config.imageHeight)")
        }

        let frameScale = HomographyResultsCodable.frameScale(imageWidth: config.imageWidth,
                                                             imageHeight: config.imageHeight)

        // Classify frames — nil homography is automatically bad.  A frame that keeps its
        // measured set may still have had doubtful neighbors pruned out of it.
        var goodFlags = [Bool](repeating: false, count: entries.count)
        var distrusted = 0, distrustedFrames = 0, reciprocityRejections = 0, corroborated = 0

        // Indexed rather than `enumerated()`, because the pruning branch writes back into
        // `entries` and every decision has to be made from the `measured` snapshot.
        for index in entries.indices {
            let frame = entries[index].frame
            switch classifyStarHomography(measured[index],
                                          imageWidth: config.imageWidth,
                                          imageHeight: config.imageHeight,
                                          probes: probes,
                                          partnerSet: measuredSet)
            {
            case .keepAsMeasured(let corroboratedWarps, let distrustedWarps):
                corroborated += corroboratedWarps
                if distrustedWarps > 0 {
                    distrusted += distrustedWarps
                    distrustedFrames += 1
                    Log.d("frame \(frame.frameIndex) keeping its whole measured set, " +
                          "\(distrustedWarps) of whose warps the internal heuristics " +
                          "distrust and no partner vouched for")
                }
                goodFlags[index] = true

            case .needsRepair(let reciprocityScore):
                if let reciprocityScore {
                    // Appended a piece at a time: as one `+` chain this still compiles, but
                    // one more piece takes it past what the Swift 6.4 type checker will solve
                    // in time, and the build fails on it outright.
                    var message = "frame \(frame.frameIndex) star homography rejected by "
                    message += "the reciprocity check: it disagrees with its neighbours' own "
                    message += "fits of the same pairs by "
                    message += "\(String(format: "%.2f", reciprocityScore))px, above "
                    message += String(format: "%.2fpx",
                                      ReciprocityLimits.frameRejection * frameScale)
                    Log.i(message)
                    reciprocityRejections += 1
                }
            }
        }

        // Appended a piece at a time: as one `+` chain this is more than the Swift 6.4 type
        // checker will solve in time, and the build fails on it outright.
        var message = "moving star alignment: \(goodFlags.filter { $0 }.count) of "
        message += "\(entries.count) frames keep their measured homography whole "
        message += "(\(corroborated) warps kept because a partner frame vouched for them, "
        message += "and \(distrusted) across \(distrustedFrames) frames kept despite "
        message += "nothing vouching for them); "
        message += "\(reciprocityRejections) rejected by the reciprocity check"
        Log.i(message)

        // Only frames that kept their own measured homography vouch for anything: a
        // frame still awaiting repair has nothing to say about its neighbours, and one
        // already repaired would let a substitute corroborate the next substitute.
        func goodPartnerSet(_ frameIndex: Int) -> HomographyResultsCodable? {
            guard let index = indexByFrameIndex[frameIndex], goodFlags[index] else {
                return nil
            }
            return measured[index]
        }

        // Donors come only from good-flagged frames, and classification never touches
        // those again, so one snapshot taken here stays correct for the whole repair.
        let donorSets: [HomographyResultsCodable?] = entries.map(\.homography)

        // Find contiguous bad segments
        var gateKeeps = 0, repaired = 0
        var substitutes: [Int: [AlignmentWarpInfoCodable]] = [:]
        var i = 0
        while i < entries.count {

            // Skip good frames
            if goodFlags[i] {
                i += 1
                continue
            }

            let start = i
            while i < entries.count && !goodFlags[i] {
                i += 1
            }
            let end = i - 1   // inclusive

            // The nearest good frame on each side, not the median-deviation one among
            // the next 20.
            //
            // Picking by median deviation put the donor in the *middle* of its 20 frame
            // window, so on a moving sequence it was typically ~10 frames away, and a
            // homography 10 frames away describes a different motion whenever the pan
            // rate is not constant.  Measured on frames 481/482 of the 2103 frame
            // a9-1-aurora sequence, whose pan was accelerating through a transient
            // excursion: the median pick chose frames 471 and 492, both outside the
            // excursion, and blending them gave tx slopes of -1.79 and -1.91 px/frame
            // where the truth was -2.68 and -2.84 — wrong by up to 4.7px at offset +-4,
            // enough that the merge's outlier trimming discarded the faint stars and the
            // two frames rendered as brightest-stars-only.  Frames 480 and 483, the
            // adjacent ones, were available and good the whole time; using them recovers
            // the merge's star energy from 0.48 to 0.75 of the original, against 0.80 to
            // 0.82 for a healthy frame.
            let leftGood  = nearestGoodHomography(
              before: start,
              in: donorSets,
              goodFlags: goodFlags,
              checking: 20
            )
            let rightGood = nearestGoodHomography(
              after:  i-1,
              in: donorSets,
              goodFlags: goodFlags,
              checking: 20
            )

            Log.d("Bad segment \(start)...\(end), leftGood=\(leftGood != nil), rightGood=\(rightGood != nil)")

            // Apply correction strategy
            for idx in start...end {
                let badEntry = entries[idx]
                let badFrame = badEntry.frame
                let neighborFrameIndices = badEntry.neighborFrameIndices

                Log.d("rebuild @ idx \(idx) frame \(badFrame.frameIndex)")

                let newHomography: [AlignmentWarpInfoCodable]?

                switch (leftGood, rightGood) {

                    // 4a️ Only left side good → flat copy
                case (let lg?, nil):
                    newHomography = retargetNeighborHomography(
                      from: lg,
                      toFrameIndex: badFrame.frameIndex,
                      targetNeighborFrameIndices: neighborFrameIndices
                    )

                    // 4b️ Only right side good → flat copy
                case (nil, let rg?):
                    newHomography = retargetNeighborHomography(
                      from: rg,
                      toFrameIndex: badFrame.frameIndex,
                      targetNeighborFrameIndices: neighborFrameIndices
                    )

                    // 4c️ Both sides good → interpolate
                case (let lg?, let rg?):
                    // Weighted by where this frame actually sits between the two donors,
                    // not by its position in the bad segment.  Those agree only when the
                    // donors are equidistant from the segment's ends; when one side's
                    // nearest good frame is further away than the other's — which is the
                    // normal case at a sequence end or beside a run of failures — the
                    // positional alpha pulls the result towards the further donor.
                    let leftFrameIndex = lg.frameIndex
                    let rightFrameIndex = rg.frameIndex
                    let span = Double(rightFrameIndex - leftFrameIndex)
                    // Clamped because the segment walk indexes `entries` positionally and
                    // therefore already assumes frame index rises with array index; if
                    // that ever stops holding, a donor on the wrong side must not
                    // extrapolate past either of them.
                    let alpha = span > 0
                      ? min(max(Double(badFrame.frameIndex - leftFrameIndex) / span, 0), 1)
                      : Double(idx - start + 1) / Double(end - start + 2)

                    newHomography = interpolateHomography(
                      lg, rg,
                      toFrameIndex: badFrame.frameIndex,
                      targetNeighborFrameIndices: neighborFrameIndices,
                      alpha: alpha
                    )

                default:
                    newHomography = nil
                }
                if let newHomography {
                    let results = HomographyResultsCodable(
                        for: badFrame.frameIndex,
                        with: newHomography
                    )

                    // The reciprocity gate.  A substitute is other frames' motion
                    // stamped onto this one; a measured set is this frame's own, and the
                    // heuristics that condemned it are all internal to it and can be
                    // wrong about a real measurement.  So a measured set that the
                    // cross-frame check independently vouches for is not given up unless
                    // the substitute is demonstrably more consistent than it.
                    //
                    // Partners are restricted to frames classified good here, so a bad
                    // segment's members do not vouch for each other.
                    if let existing = measuredSet(badFrame.frameIndex), let probes {
                        let existingScore = HomographyReciprocity.score(
                          of: existing, partnerSet: goodPartnerSet, at: probes)
                        let substituteScore = HomographyReciprocity.score(
                          of: results, partnerSet: goodPartnerSet, at: probes)
                        if !substituteDisplacesMeasured(measuredScore: existingScore,
                                                        substituteScore: substituteScore,
                                                        frameScale: frameScale)
                        {
                            func px(_ v: Double?) -> String {
                                v.map { String(format: "%.2fpx", $0) } ?? "unmeasurable"
                            }
                            Log.i("""
                                  frame \(badFrame.frameIndex) keeping its measured star \
                                  homography: it agrees with its neighbours' own fits \
                                  to \(px(existingScore)), where the substitute would \
                                  be \(px(substituteScore))
                                  """)
                            gateKeeps += 1
                            continue
                        }
                    }

                    substitutes[idx] = results.neighborHomography
                    repaired += 1
                    Log.d("frame \(badFrame.frameIndex) is getting newHomography \(newHomography)")
                }
            }
        }

        Log.i("moving star alignment: repaired \(repaired) frames from their nearest " +
              "good neighbours; the reciprocity gate kept \(gateKeeps) measured sets " +
              "that the internal heuristics had condemned")

        if wasCancelled {
            Log.i("alignment validation cancelled")
            return
        }
        await store(corrections(of: entries, current: current, substitutes: substitutes),
                    type: .star)

        Log.d("validateMovingStarAlignment done")
    }

    /// What a moving pass has to store.  A substituted frame keeps its measured set beside
    /// the substitute; a frame an earlier pass substituted and this one did not gets its
    /// measured set back.
    private func corrections(
      of entries: [GapFillEntry],
      current: [HomographyResultsCodable?],
      substitutes: [Int: [AlignmentWarpInfoCodable]]
    ) -> [Correction] {
        entries.indices.compactMap { index in
            let entry = entries[index]
            if let substitute = substitutes[index] {
                return (entry.frame,
                        HomographyResultsCodable(
                          for: entry.frame.frameIndex,
                          with: substitute,
                          measured: entry.homography?.neighborHomography ?? [],
                          groundFocal: entry.homography?.groundFocal))
            }
            guard current[index]?.measuredNeighborHomography != nil,
                  let measured = entry.homography
            else { return nil }
            return (entry.frame, measured)
        }
    }

    // MARK: - Earth

    /// How many frames are refitted at once: each one matches its keypoints again.
    private static let groundRefitWidth = 4

    /// Refit the frames whose ground could not show the lens's focal length with the one the
    /// rest of the sequence measured (see `GroundFocalConsensus`).
    private func refitGroundFocalFallbacks(_ entries: inout [GapFillEntry],
                                           current: inout [HomographyResultsCodable?]) async
    {
        let measurements = entries.compactMap { entry -> GroundFocalConsensus.Frame? in
            guard let focal = entry.homography?.groundFocal else { return nil }
            return GroundFocalConsensus.Frame(frameIndex: entry.frame.frameIndex,
                                              calibrated: focal.calibrated,
                                              refit: focal.refit)
        }
        let calibrated = measurements.filter { $0.calibrated != nil }.count
        let fallbacks = measurements.count - calibrated
        guard fallbacks > 0 else { return }
        guard let focalLength = GroundFocalConsensus.focalLength(of: measurements) else {
            Log.i("ground focal length: \(calibrated) frames calibrated, \(fallbacks) could not; " +
                  "too few of them agree to speak for the sequence, so those keep their own fits")
            return
        }
        let refits = GroundFocalConsensus.refits(for: measurements)
        Log.i("ground focal length: \(calibrated) frames calibrated, \(fallbacks) could not; " +
              "refitting \(refits.count) of them at the median \(Int(focalLength.rounded()))px")

        let pending = entries.indices.filter { refits[entries[$0].frame.frameIndex] != nil }
        await withTaskGroup(of: Void.self) { group in
            var running = 0
            for index in pending {
                if wasCancelled { break }
                if running >= Self.groundRefitWidth {
                    await group.next()
                    running -= 1
                }
                let frame = entries[index].frame
                group.addTask { await frame.refitEarthHomography(groundFocalLength: focalLength) }
                running += 1
            }
        }
        for index in pending {
            let homography = await entries[index].frame.getNeighborEarthHomography()
            current[index] = homography
            entries[index].homography = homography?.measured
        }
    }

    /// Replace the ground homographies that jumped.
    ///
    /// A moving tripod's ground warp drifts; it does not jump.  There is no
    /// sequence-wide model for it the way there is for a static tripod's sky — where
    /// the head goes next is up to whoever is turning it — but the head's motion
    /// changes slowly compared with the frame interval, so for a fixed neighbour offset
    /// `d` the warp between a frame and its neighbour traces a smooth curve as the
    /// sequence advances.  A frame that leaves that curve has an estimation failure,
    /// not a real move.
    ///
    /// Those failures are common on the ground and rare in the sky, and for a reason
    /// that is not going to go away: a dark foreground offers far fewer and far weaker
    /// features than a sky full of stars, and they sit in a thin band across the bottom
    /// of the frame, which is a poorly conditioned set of points to fit eight degrees
    /// of freedom to.  Measured on 31 frames of a 33MP aurora sequence at 8 neighbours
    /// each: the frame-to-frame change in where the ground warp lands a point had a
    /// median of 1.4 to 4.3px near the frame centre but 7 to 62px at the left and right
    /// edges of the ground, and individual entries were wrong by as much as 62px —
    /// including one whose sign was inverted.  Every one of those is a source in the
    /// ground median merge, so each bad entry smears the ground it was meant to clean.
    ///
    /// So each entry is compared against a robust local model of the same offset in
    /// nearby frames and replaced when it disagrees.  Per offset, not per frame: the
    /// warp to the neighbour 4 frames back is a different quantity from the warp to the
    /// one 1 frame forward, and only entries measuring the same thing belong in the
    /// same median.
    func validateMovingEarthAlignment() async {
        var entries: [GapFillEntry] = []
        var current: [HomographyResultsCodable?] = []
        for frame in frames {
            let homography = await frame.getNeighborEarthHomography()
            current.append(homography)
            entries.append(
              GapFillEntry(
                frame: frame,
                // as for the sky: the model is built from, and applied to, measurements only
                homography: homography?.measured,
                neighborFrameIndices: await frame.getAlignmentFrameIndices()
              )
            )
            reportFrameDone()
        }
        guard let firstFrame = frames.first else { return }

        // Before coverage and the continuity filter, which should both see the better fits.
        await refitGroundFocalFallbacks(&entries, current: &current)
        if wasCancelled {
            Log.i("alignment validation cancelled")
            return
        }

        let coverage = GroundTrackingCoverage(frames: entries.map {
            GroundTrackingCoverage.Frame(neighborFrameIndices: $0.neighborFrameIndices,
                                         homography: $0.homography)
        })
        Log.i("validateMovingEarthAlignment: \(coverage.solvedPairs) of " +
              "\(coverage.expectedPairs) neighbour pairs have a measured ground " +
              "homography (\(String(format: "%.1f", coverage.solvedFraction * 100))%)")

        // A ground that cannot be tracked is not an error — the merge falls back to
        // each frame's own pixels, which is what earth alignment off does — but it is
        // not what was asked for either, and the output looks like nothing happened.
        // Say so once, with the reason: this is what a foreground with no detail in it
        // produces, and the usual cause is source frames whose shadows were clipped to
        // black before star saw them.
        //
        // A `StarWarning` rather than the `Log.w` this used to be, because the log it
        // was written to is ~/Library/Logs/star and nobody reads it — least of all the
        // user whose finished ground still has whatever crossed it in.  `StarWarnings`
        // logs at the same level on its way past, so nothing is lost by going through
        // it, and the gui banner and the desktop client's notification are gained.
        //
        // `.warning`, not `.critical`: the run finishes and everything above the
        // horizon is exactly as good as it would have been.
        if coverage.groundWasNotTracked {
            await StarWarnings.shared.post(StarWarning(
              kind: .groundAlignmentFailed,
              severity: .warning,
              message: localized("warning.ground_alignment_failed.message",
                                 coverage.failedPairs, coverage.expectedPairs),
              suggestion: localized("warning.ground_alignment_failed.suggestion")
            ))
        }

        if coverage.solvedPairs == 0 {
            // Not fatal the way it is for the sky.  With no ground homography at all
            // every frame falls back to its own unwarped pixels, which is what the
            // pipeline does with earth alignment off — a worse result than was asked
            // for, not a broken one.
            Log.w("validateMovingEarthAlignment: no ground homographies to validate")
        }

        // frameIndex -> offset -> matrix, for the offsets that were actually solved,
        // and frameIndex -> the offsets that frame is supposed to have.  Near the ends
        // of a sequence a frame legitimately has fewer neighbours, and filling in one
        // it never had would hand the merge a source that does not exist.
        var measuredByFrame: [Int: [Int: [Double]]] = [:]
        var expectedOffsets: [Int: [Int]] = [:]
        for entry in entries {
            let frameIndex = entry.frame.frameIndex
            expectedOffsets[frameIndex] = entry.neighborFrameIndices.map { $0 - frameIndex }
            guard let results = entry.homography else { continue }
            var byOffset: [Int: [Double]] = [:]
            for warp in results.neighborHomography {
                guard let h = warp.homography, h.count == 9 else { continue }
                byOffset[warp.frameIndex - results.frameIndex] = h
            }
            measuredByFrame[frameIndex] = byOffset
        }

        let result = EarthHomographyContinuityFilter.corrections(
          measured: measuredByFrame,
          expectedOffsets: expectedOffsets,
          probes: EarthHomographyContinuityFilter.groundProbePoints(
            width: firstFrame.width, height: firstFrame.height
          )
        )

        for report in result.perOffset {
            // Appended a piece at a time: as one `+` chain this is more than the Swift 6.4
            // type checker will solve in time, and the build fails on it outright.
            var message = "validateMovingEarthAlignment offset \(report.offset): "
            message += "\(report.comparableFrames) comparable frames, median disagreement "
            message += "\(String(format: "%.2f", report.medianDisagreement))px, worst "
            message += "\(String(format: "%.2f", report.worstDisagreement))px, cutoff "
            message += "\(String(format: "%.2f", report.cutoff))px, "
            message += "\(report.replaced) replaced, \(report.filled) filled"
            Log.i(message)
        }

        var substitutes: [Int: [AlignmentWarpInfoCodable]] = [:]
        for (index, entry) in entries.enumerated() {
            let frameIndex = entry.frame.frameIndex
            guard let corrections = result.corrected[frameIndex],
                  !corrections.isEmpty
            else { continue }
            var byOffset: [Int: AlignmentWarpInfoCodable] = [:]
            for warp in entry.homography?.neighborHomography ?? [] {
                byOffset[warp.frameIndex - frameIndex] = warp
            }
            for (offset, newHomography) in corrections {
                byOffset[offset] = AlignmentWarpInfoCodable(
                  homography: newHomography,
                  deviation: homographyDeviation(newHomography),
                  // Not what this frame measured: taken from the frames around it
                  // because what it measured did not agree with them.  The same state
                  // the static path uses when it fills an offset from a model.
                  alignmentState: .usedExistingHomography,
                  frameIndex: frameIndex + offset
                )
            }
            substitutes[index] = byOffset.values.sorted { $0.frameIndex < $1.frameIndex }
        }

        if wasCancelled {
            Log.i("alignment validation cancelled")
            return
        }
        // Only the frames that changed, now or in an earlier pass.
        await store(corrections(of: entries, current: current, substitutes: substitutes),
                    type: .earth)

        if substitutes.isEmpty {
            Log.i("validateMovingEarthAlignment: every ground homography agrees with " +
                  "its neighbours, nothing to correct")
        } else {
            Log.i("validateMovingEarthAlignment: replaced \(result.replaced) ground " +
                  "homographies that disagreed with their neighbours and filled " +
                  "\(result.filled) that were missing")
        }
    }
}


/// How much of a moving sequence's ground actually got measured, and whether that is
/// little enough to be worth telling the user about.
///
/// Counted per neighbour pair, not per frame.  A frame has a results container as soon as
/// its homography op ran, whether or not any of the warps inside it were solved, so
/// counting containers reports a fully-measured sequence for one where every single pair
/// was rejected — which is precisely the case worth noticing.
///
/// Split out of `validateMovingEarthAlignment` so the threshold can be exercised without
/// standing up a sequence of real frames: `GapFillEntry` carries a whole
/// `FrameAirplaneRemover`, and none of that is involved in the count.
struct GroundTrackingCoverage {

    /// One frame's contribution — the two fields of `GapFillEntry` the count reads.
    struct Frame {
        /// The neighbours this frame is supposed to have.  Frames near the ends of a
        /// sequence legitimately have fewer, so the expected total is not frame count
        /// times neighbour count.
        let neighborFrameIndices: [Int]

        /// What its homography op produced, if it ran at all.
        let homography: HomographyResultsCodable?

        init(neighborFrameIndices: [Int], homography: HomographyResultsCodable?) {
            self.neighborFrameIndices = neighborFrameIndices
            self.homography = homography
        }
    }

    /// The share of pairs that has to have solved before the ground counts as tracked.
    ///
    /// Ground estimation failing on individual pairs is ordinary — a dark foreground is a
    /// poorly conditioned thing to fit eight degrees of freedom to, which is the whole
    /// reason `EarthHomographyContinuityFilter` exists — and a handful of fills changes
    /// nothing anyone would see.  Below half there is no longer a solid enough local
    /// model left for that filter to fill the gaps from, and the frames it cannot fill
    /// merge their ground unwarped.
    static let minimumSolvedFraction: Double = 0.5

    /// Every neighbour pair the sequence is supposed to have, summed over its frames.
    let expectedPairs: Int

    /// The subset of those that produced a matrix the frame can actually use.
    let solvedPairs: Int

    init(frames: [Frame]) {
        var solved = 0
        var expected = 0
        for frame in frames {
            expected += frame.neighborFrameIndices.count

            // Only the warps that landed on a neighbour this frame still has.  A stored
            // container outlives the setting that shaped it: re-run a sequence with a
            // smaller `numberAlignedNeighborFrames` and the entries from the wider run
            // are still on disk, at neighbour indices this frame no longer has.  The
            // merge looks its homography up by offset and never asks for those, so
            // counting them measures coverage the run cannot spend — and it inflates the
            // count in the one direction that matters, suppressing the warning on a
            // sequence whose usable pairs are actually below the threshold.
            //
            // As sets, so the count cannot exceed the frame's own neighbour count no
            // matter what a container holds, and `solvedFraction` therefore cannot come
            // out above 1.
            let wanted = Set(frame.neighborFrameIndices)
            let solvedNeighbours = Set(
              (frame.homography?.neighborHomography ?? [])
                .lazy.filter { $0.homography != nil }.map(\.frameIndex)
            )
            solved += solvedNeighbours.intersection(wanted).count
        }
        self.expectedPairs = expected
        self.solvedPairs = solved
    }

    var failedPairs: Int { expectedPairs - solvedPairs }

    /// Zero rather than a division by zero on a sequence with no neighbours at all.
    var solvedFraction: Double {
        expectedPairs > 0 ? Double(solvedPairs) / Double(expectedPairs) : 0
    }

    /// Strictly below the threshold, so a sequence that solved exactly half of its pairs
    /// is left alone — half is still enough for the continuity filter to fill from.
    ///
    /// The `expectedPairs > 0` guard is what stops a sequence with nothing to measure
    /// reporting a fully untracked ground: `solvedFraction` is 0 there for want of a
    /// denominator, not because anything failed.
    var groundWasNotTracked: Bool {
        solvedFraction < Self.minimumSolvedFraction && expectedPairs > 0
    }
}


/// Finds the ground homographies that jumped, and what to put in their place.
///
/// Pure: it sees frame indices and 3x3 matrices, nothing else, so the rule it applies
/// can be exercised directly.  `AlignmentValidationOp.validateMovingEarthAlignment`
/// gathers the input from the frames and writes the answer back.
public enum EarthHomographyContinuityFilter {

    /// How many frames either side of a frame make up the local model of one offset.
    /// Wide enough that a single bad frame cannot dominate the median, narrow enough
    /// that the model still tracks a head that is speeding up or slowing down.
    public static let windowRadius = 4

    /// Below this many samples in the window there is nothing to compare against, and
    /// a frame is left exactly as measured rather than judged on two neighbours.
    public static let minWindowSamples = 3

    /// How far, in pixels, a frame's ground warp may land a point from where the local
    /// model puts it before it is treated as an estimation failure.
    ///
    /// The cutoff is a multiple of the offset's own median disagreement, held between
    /// these two: scaling with the sequence keeps a well-tracked ground on a tight
    /// cutoff and stops a barely-trackable one having most of its frames declared bad,
    /// but neither end of that can be allowed to run away.
    ///
    /// Tuned against phase correlation, which measures how far a piece of ground
    /// actually moved without using any of the keypoint machinery, so it can say
    /// whether a replacement was an improvement.  Over 126 frame pairs of a 33MP
    /// aurora sequence, scoring the error at the centre of each third of the ground
    /// band: leaving everything alone gave worst-case errors of 39.5px (left third),
    /// 11.1px (centre) and 15.4px (right); this policy gives 6.3, 7.6 and 4.8, and
    /// nudges the medians down as well.  A looser 4x/8/20 gave 7.4, 7.6 and 7.5 —
    /// still most of the gain, so the exact numbers are not a knife edge.
    public static let minCutoff: Double = 4
    public static let maxCutoff: Double = 12

    /// Multiple of the median disagreement at which an entry is called an outlier.
    public static let deviationMultiple: Double = 3

    /// What one neighbour offset looked like across the sequence.  Logged, so a run
    /// that corrected a lot says why.
    public struct OffsetReport: Sendable {
        public let offset: Int
        public let comparableFrames: Int
        public let medianDisagreement: Double
        public let worstDisagreement: Double
        public let cutoff: Double
        public let replaced: Int
        public let filled: Int
    }

    public struct Result: Sendable {
        /// frameIndex -> offset -> the matrix to use instead.  Only the entries that
        /// changed; a frame with nothing to correct is absent.
        public let corrected: [Int: [Int: [Double]]]
        /// measured, but too far from its neighbours to believe
        public let replaced: Int
        /// never measured, and filled in from the neighbours
        public let filled: Int
        public let perOffset: [OffsetReport]
    }

    /// - Parameters:
    ///   - measured: frameIndex -> offset -> row-major 3x3, for the offsets that were
    ///     solved.  An offset that failed is simply absent.
    ///   - expectedOffsets: frameIndex -> the offsets that frame is supposed to have.
    ///     Frames near the ends of a sequence legitimately have fewer neighbours, and
    ///     filling in one a frame never had would hand the merge a source that does
    ///     not exist.
    ///   - probes: image points at which two homographies are compared.
    public static func corrections(
      measured: [Int: [Int: [Double]]],
      expectedOffsets: [Int: [Int]],
      probes: [(x: Double, y: Double)]
    ) -> Result {
        var corrected: [Int: [Int: [Double]]] = [:]
        var reports: [OffsetReport] = []
        var replacedTotal = 0
        var filledTotal = 0

        let offsets = Set(measured.values.flatMap { $0.keys }).sorted()

        for offset in offsets {
            // The local model for each frame, and how far that frame's own entry is
            // from it.  Both are computed for every frame before anything is replaced,
            // because the cutoff comes from the spread of those distances and every
            // judgement has to be made against what was measured.
            var localModel: [Int: [Double]] = [:]
            var distance: [Int: Double] = [:]

            for (frameIndex, expected) in expectedOffsets {
                guard expected.contains(offset) else { continue }

                var window: [[Double]] = []
                for other in (frameIndex - windowRadius)...(frameIndex + windowRadius) {
                    guard other != frameIndex,
                          let h = measured[other]?[offset]
                    else { continue }
                    window.append(h)
                }
                guard window.count >= minWindowSamples else { continue }

                let model = medoidHomography(of: window, at: probes)
                localModel[frameIndex] = model
                if let own = measured[frameIndex]?[offset] {
                    distance[frameIndex] = maxProbeDistance(between: own,
                                                            and: model,
                                                            at: probes)
                }
            }

            let sortedDistances = distance.values.sorted()
            let typical = sortedDistances.isEmpty
              ? 0
              : sortedDistances[sortedDistances.count/2]
            let cutoff = min(maxCutoff, max(minCutoff, typical * deviationMultiple))

            var replaced = 0
            var filled = 0
            for (frameIndex, model) in localModel {
                if let d = distance[frameIndex] {
                    guard d > cutoff else { continue }
                    replaced += 1
                } else {
                    // measured for its neighbours but not for this frame
                    filled += 1
                }
                corrected[frameIndex, default: [:]][offset] = model
            }
            replacedTotal += replaced
            filledTotal += filled

            if !sortedDistances.isEmpty {
                reports.append(
                  OffsetReport(offset: offset,
                               comparableFrames: sortedDistances.count,
                               medianDisagreement: typical,
                               worstDisagreement: sortedDistances[sortedDistances.count - 1],
                               cutoff: cutoff,
                               replaced: replaced,
                               filled: filled)
                )
            }
        }

        return Result(corrected: corrected,
                      replaced: replacedTotal,
                      filled: filledTotal,
                      perOffset: reports)
    }

    /// Where two ground warps are compared: the centre of each third of the frame's
    /// width, at two heights near the bottom.
    ///
    /// The ground is by definition below the horizon, so the bottom of the frame is the
    /// part of it every sequence has.  Height matters more than it looks: probing the
    /// bottom quarter reaches above the horizon on a typical landscape frame, and up
    /// there the two warps are both extrapolating into sky neither was fitted to.
    /// Measured on the same 33MP sequence, the median disagreement between a frame's
    /// warp and its neighbours' reads 20.5px probed over the bottom quarter's corners
    /// and 2.7px probed here — the difference is almost entirely sky, and the loose
    /// reading pushed the adaptive cutoff to its ceiling and had a third of the
    /// sequence declared bad.
    ///
    /// Thirds rather than the frame's corners for the same reason in the other axis: at
    /// x = 0 and x = width - 1 there is often no ground content to have constrained the
    /// fit, so the two warps disagree there without either being wrong about anything
    /// the merge will read.
    public static func groundProbePoints(
      width: Int, height: Int
    ) -> [(x: Double, y: Double)] {
        let upper = Double(height) * 0.95
        let lower = Double(height - 1)
        let w = Double(width)
        return [w/6, w/2, 5*w/6]
          .flatMap { x in [(x: x, y: upper), (x: x, y: lower)] }
    }
}


/// The largest distance, over `probes`, between where two homographies send the same
/// point.  This is what a difference between two ground warps costs the merge, and it
/// is not what `deviation` measures: `norm(H - I)` is dominated by the matrix's
/// translation column, which is where the warp sends the image *origin* — thousands of
/// pixels above the ground on a landscape frame, so a rotation too small to matter down
/// at the horizon shows up there as a huge number.
func maxProbeDistance(
  between a: [Double],
  and b: [Double],
  at probes: [(x: Double, y: Double)]
) -> Double {
    guard a.count == 9, b.count == 9 else { return .infinity }
    var worst: Double = 0
    for probe in probes {
        guard let pa = project(a, probe), let pb = project(b, probe) else { return .infinity }
        worst = max(worst, ((pa.x - pb.x)*(pa.x - pb.x) + (pa.y - pb.y)*(pa.y - pb.y)).squareRoot())
    }
    return worst
}

private func project(
  _ h: [Double],
  _ p: (x: Double, y: Double)
) -> (x: Double, y: Double)? {
    let w = h[6]*p.x + h[7]*p.y + h[8]
    guard abs(w) > 1e-12 else { return nil }
    return ((h[0]*p.x + h[1]*p.y + h[2]) / w,
            (h[3]*p.x + h[4]*p.y + h[5]) / w)
}

/// The member of `homographies` that agrees best with the rest of them.
///
/// A medoid rather than any kind of average, and that is the whole point: the answer is
/// one of the measured warps, so it is guaranteed to be a self-consistent homography
/// that some frame actually observed.
///
/// The obvious alternative, an element-wise median of the nine matrix entries, was
/// built first and measured against this — it is materially worse, and for a reason
/// worth writing down.  A homography's effect is a ratio: the projective row (h6, h7)
/// divides the translation column (h2, h5), and on a ground fit those two are strongly
/// correlated because the points are all in a band at the bottom of the frame.  Taking
/// each entry's median independently pairs one frame's projective row with another
/// frame's translation, breaking that correlation and producing a matrix no frame ever
/// measured, whose behaviour away from the fixed point can be far off both.  Scored
/// against phase correlation over 126 frame pairs, the element-wise median left the
/// worst-case ground error at 12.7 / 14.8 / 26.4px across the three thirds and made
/// three of the five entries it replaced *worse* than they had been (one going from
/// 0.5px to 26.4px); the medoid gives 6.3 / 7.6 / 4.8px and improved every entry it
/// touched.
///
/// The cost is the sum of the closest half of each candidate's distances rather than
/// all of them, so a window holding two or three wild members still elects a good one.
func medoidHomography(
  of homographies: [[Double]],
  at probes: [(x: Double, y: Double)]
) -> [Double] {
    guard homographies.count > 1 else {
        return homographies.first ?? [1,0,0, 0,1,0, 0,0,1]
    }
    var best = homographies[0]
    var bestCost = Double.infinity
    // By index, not by value: two members of a window can legitimately hold the same
    // matrix — one of them may already have been replaced by the other — and `!=` on
    // the arrays would then drop both from the comparison.
    for (candidateIndex, candidate) in homographies.enumerated() {
        var distances: [Double] = []
        for (otherIndex, other) in homographies.enumerated()
          where otherIndex != candidateIndex
        {
            distances.append(maxProbeDistance(between: candidate, and: other, at: probes))
        }
        guard !distances.isEmpty else { continue }
        distances.sort()
        let counted = min(distances.count, distances.count/2 + 1)
        let cost = distances.prefix(counted).reduce(0, +)
        if cost < bestCost { bestCost = cost; best = candidate }
    }
    return best
}

/// One slot of the gap-fill table: a frame, the homography we currently have
/// for it (may be nil if alignment failed), and that frame's known neighbor
/// frame indices.  Entries are kept parallel to the validator's `frames`
/// array, so an array index here always lines up with the same array index
/// in `frames` — but never with a frame index.
struct GapFillEntry {
    let frame: FrameAirplaneRemover
    var homography: HomographyResultsCodable?
    let neighborFrameIndices: [Int]
}

/// Thresholds for the cross-frame consistency work in `validateMovingStarAlignment`.
///
/// Measured on the 2103 frame `11_30_2024-a9-1-aurora-topaz` sequence (moving, with an
/// accelerating pan).  See `HomographyReciprocity` for what the score is.  The pixel values
/// are for frames of 24 MP and smaller; larger ones multiply them by
/// `HomographyResultsCodable.frameScale`.
enum ReciprocityLimits {
    /// A frame whose median disagreement with its partners exceeds this is treated as
    /// bad however good it looks to `alignmentLooksOk`.
    ///
    /// The per-frame score ran p99.9 = 1.066px across that sequence, and the two frames
    /// that actually rendered as brightest-stars-only sat at 2.17 and 2.14px, so
    /// anything from about 1.2 to 2.1 separates them cleanly.  1.5 takes the middle of
    /// that gap.
    static let frameRejection: Double = 1.5

    /// A warp `alignmentLooksOk` distrusts is kept anyway when the partner frame's own
    /// fit of the same pair agrees within this.
    ///
    /// Per-warp disagreement over that sequence ran p50 0.146px, p90 0.667, p99 1.680.
    /// The correct-but-flagged warps on frames 481/482 measured 0.04 to 0.89px, so 1.0
    /// keeps all of them while staying under p99.
    static let warpCorroboration: Double = 1.0

    /// How much better a substitute has to score before it displaces a measured set that
    /// the reciprocity check vouches for.  A margin rather than a bare comparison, so
    /// that noise between two near-equal scores does not decide it.
    static let substituteImprovement: Double = 0.9

    /// Below this many warps standing up to scrutiny, a frame is repaired rather than
    /// kept.  Four is where `alignmentLooksOk`'s own translation regression stops being
    /// over-fit, and the fewest points a homography can be fitted from at all.
    ///
    /// This is a measure of how much of a frame's set can be believed, not a list of
    /// entries to write: a frame that clears it keeps its measured set whole.  Dropping
    /// the warps that did not stand up was tried and measured, and it is a slightly bad
    /// trade — see `StarHomographyVerdict.keepAsMeasured`.
    static let minimumTrustedWarps = 4
}

/// What `classifyStarHomography` decided about one frame's measured homography set.
enum StarHomographyVerdict {
    /// Usable, and used whole — including any warps that did not individually stand up.
    ///
    /// Dropping those was the obvious next step and it is measurably the wrong one.  A
    /// misaligned source is what the merge kernel's outlier trimming already exists to
    /// absorb, so removing one buys no sharpness that removing a *correct* source would
    /// not also buy, and it costs a sample everywhere.  Measured on four frames whose
    /// worst warp disagreed with its partner by 1.1 to 10.3px: dropping it gained 1.0 to
    /// 1.3% star sharpness in the merge and cost 3 to 5% background noise.  The control
    /// settles it — dropping a warp that every measure agrees is *good*, from a healthy
    /// frame, gives the same 0.5-1.0% sharper and 2.4-3.9% noisier.  The gain is
    /// "one fewer source", nothing to do with alignment, and the noise it buys goes
    /// straight into the reference the outlier detector subtracts.
    ///
    /// `corroborated` and `distrusted` are for reporting only.
    case keepAsMeasured(corroborated: Int, distrusted: Int)
    /// Not usable.  Carries the reciprocity score when that is what condemned it, and nil
    /// when the internal heuristics or a missing set did.
    case needsRepair(reciprocityScore: Double?)
}

/// Decide whether one frame can keep the homography set the aligner measured for it.
///
/// Three things happen here, in order, and the order matters:
///
/// 1. `partitionWarps` says which of this frame's neighbor homographies its own internal
///    heuristics distrust.  This used to be collapsed to one Bool, and one distrusted warp
///    of eight discarded the whole set — frame 482 of the a9-1-aurora sequence lost eight
///    correct homographies because a single one of them missed the slope band by 0.35%.
/// 2. A distrusted warp that the partner frame's own independent fit of the same pair
///    agrees with is kept anyway.  The two fits share no keypoints, no RANSAC draw and no
///    base frame, so agreement to within a pixel is not something they arrive at by
///    accident.  This is what holds a correct set together while the pan rate is changing,
///    which is exactly when `deviation/frameDistance` stops being uniform and the slope
///    band starts flagging real measurements.
/// 3. The cross-frame check then gets the last word on whatever survived — including on
///    sets the heuristics were perfectly happy with, which is the case they structurally
///    cannot see: internally smooth, collectively at the wrong rate.
///
/// `probes` nil disables everything cross-frame, leaving the original behaviour of
/// trusting `partitionWarps` alone.
func classifyStarHomography(
  _ homography: HomographyResultsCodable?,
  imageWidth: Int = 0,
  imageHeight: Int = 0,
  probes: [(x: Double, y: Double)]?,
  partnerSet: (Int) -> HomographyResultsCodable?
) -> StarHomographyVerdict {
    guard let homography,
          homography.neighborHomography.contains(where: {
              $0.alignmentState == .homographySuccess
          })
    else { return .needsRepair(reciprocityScore: nil) }

    let partition = homography.partitionWarps(imageWidth: imageWidth, imageHeight: imageHeight)
    let scale = HomographyResultsCodable.frameScale(imageWidth: imageWidth,
                                                    imageHeight: imageHeight)
    guard !partition.good.isEmpty else { return .needsRepair(reciprocityScore: nil) }

    // computed once, and used for both the corroboration decision and the frame's score
    let perNeighbor = probes.map {
        HomographyReciprocity.perNeighborDisagreement(
          of: homography, partnerSet: partnerSet, at: $0)
    } ?? [:]

    var trusted = partition.good.count
    var corroborated = 0
    for suspect in partition.suspect {
        if let d = perNeighbor[suspect.frameIndex],
           d <= ReciprocityLimits.warpCorroboration * scale
        {
            trusted += 1
            corroborated += 1
        }
    }

    // Too little of the set stands up to believe any of it.  This is also the only gate
    // left where reciprocity cannot speak — at a sequence end, or where the partners
    // themselves failed to align, `perNeighbor` is too sparse for a median.
    guard trusted >= ReciprocityLimits.minimumTrustedWarps else {
        return .needsRepair(reciprocityScore: nil)
    }

    // Judged over the whole set, because the whole set is what gets written.
    if let score = HomographyReciprocity.median(of: perNeighbor),
       score > ReciprocityLimits.frameRejection * scale
    {
        return .needsRepair(reciprocityScore: score)
    }

    return .keepAsMeasured(corroborated: corroborated,
                           distrusted: partition.suspect.count - corroborated)
}

/// Whether a gap-fill substitute should displace the frame's own measured homography,
/// given each one's reciprocity score (lower is more consistent, nil is unmeasurable).
///
/// The asymmetry is deliberate.  A substitute is some other frame's motion stamped onto
/// this one, and every heuristic that condemned the measured set is internal to that set
/// and can be wrong about a real measurement — that is how frames 481/482 of the
/// a9-1-aurora sequence lost correct homographies to a blend of two frames ten away.  So
/// a measured set the cross-frame check independently vouches for is only given up to a
/// substitute that is demonstrably more consistent, and never to one that cannot be
/// scored at all.
func substituteDisplacesMeasured(
  measuredScore: Double?,
  substituteScore: Double?,
  frameScale: Double = 1
) -> Bool {
    // Nothing vouches for the measured set, so the substitute is the better bet.
    guard let measuredScore,
          measuredScore <= ReciprocityLimits.frameRejection * frameScale
    else { return true }
    guard let substituteScore else { return false }
    return substituteScore < measuredScore * ReciprocityLimits.substituteImprovement
}

/// The nearest frame before `index` that kept its own measured homography.
///
/// Nearest, not best: on a moving sequence a homography's usefulness as a stand-in falls
/// off with distance, because it describes the motion at the time it was measured.  The
/// previous version of this ranked up to `checkCount` candidates by composite deviation
/// and took the median, which by construction lands about `checkCount/2` frames away —
/// see the comment at the call site for what that cost on frames 481/482.
///
/// `goodFlags` is what restricts this to measured sets: a frame still awaiting repair, or
/// one already repaired, is not a donor, so substitutes never propagate down a sequence.
func nearestGoodHomography(
  before index: Int,
  in homographies: [HomographyResultsCodable?],
  goodFlags: [Bool],
  checking checkCount: Int = 20
) -> HomographyResultsCodable? {
    guard index > 0 else { return nil }
    let startIndex = index > checkCount ? index - checkCount : 0
    for i in stride(from: min(index, homographies.count) - 1, through: startIndex, by: -1) {
        if goodFlags[i], let h = homographies[i] { return h }
    }
    return nil
}

/// The nearest frame after `index` that kept its own measured homography.
func nearestGoodHomography(
  after index: Int,
  in homographies: [HomographyResultsCodable?],
  goodFlags: [Bool],
  checking checkCount: Int = 20
) -> HomographyResultsCodable? {
    guard index < homographies.count - 1 else { return nil }
    let endIndex = min(index + checkCount, homographies.count - 1)
    for i in (max(index, -1) + 1)...endIndex {
        if goodFlags[i], let h = homographies[i] { return h }
    }
    return nil
}

/// Copy `src`'s homography values onto a new neighbor list for the target
/// frame, pairing entries by **offset** (`neighbor.frameIndex −
/// selfFrameIndex`).  An entry from `src` at offset −2 becomes an entry on
/// the target at offset −2 (i.e. target's neighbor at `targetFrameIndex −
/// 2`), and so on.  Pairing by offset means asymmetric neighbor lists (e.g.
/// edge frames with fewer neighbors, or alignments where some neighbors
/// failed) can't drift into each other's slots — which would produce a
/// uniform-translation artifact in the rendered output.  Offsets present
/// on the source but missing from the target's expected neighbor list are
/// dropped.
///
/// A copied warp is `.usedExistingHomography`: the target did not measure it.  An entry
/// with no matrix keeps its failure state.
func retargetNeighborHomography(
    from src: HomographyResultsCodable,
    toFrameIndex targetFrameIndex: Int,
    targetNeighborFrameIndices: [Int]
) -> [AlignmentWarpInfoCodable] {
    let validTargets = Set(targetNeighborFrameIndices)
    var ret: [AlignmentWarpInfoCodable] = []
    for entry in src.neighborHomography {
        let offset = entry.frameIndex - src.frameIndex
        let targetNeighbor = targetFrameIndex + offset
        guard validTargets.contains(targetNeighbor) else { continue }
        ret.append(
          AlignmentWarpInfoCodable(
            homography: entry.homography,
            deviation: entry.deviation,
            alignmentState: entry.homography == nil ? entry.alignmentState
                                                    : .usedExistingHomography,
            frameIndex: targetNeighbor
          )
        )
    }
    return ret.sorted { $0.frameIndex < $1.frameIndex }
}

/// Pick the median-composite-deviation set to use as the model for a static sequence,
/// considering only the candidates that measured the most neighbors.
///
/// `FrameAlignmentProcessor.calculateNeighborIndices` legitimately gives frames near
/// the ends of the sequence fewer neighbors than interior ones — with the default
/// `numberAlignedNeighborFrames` of 8, frame 0 of a 19 frame sequence gets 4 and frame
/// 17 gets 5 — so candidate sets differ in count.  The winner becomes the model for the
/// whole sequence, and offsets it never measured can only be filled by extrapolation,
/// so a truncated winner would degrade every interior frame.  Restricting to the widest
/// shape costs almost nothing when interior frames are present (11 of the 19 qualify in
/// the example above) and still returns the widest available shape on sequences too
/// short for any frame to have a full set.
///
/// Ties on count are broken exactly as before: sort by composite deviation and take the
/// middle element.
/// The sets in `candidates` with the fewest suspect warps, ignoring any that has an
/// unsolved neighbor or no warp the checks trust.  Empty when none qualifies.
func leastDoubtfulHomographies(
  among candidates: [HomographyResultsCodable],
  imageWidth: Int = 0,
  imageHeight: Int = 0
) -> [HomographyResultsCodable] {
    let scored: [(set: HomographyResultsCodable, suspect: Int)] = candidates.compactMap { set in
        guard !set.neighborHomography.isEmpty,
              set.neighborHomography.allSatisfy({ $0.homography != nil })
        else { return nil }
        let partition = set.partitionWarps(imageWidth: imageWidth, imageHeight: imageHeight)
        guard !partition.good.isEmpty else { return nil }
        return (set, partition.suspect.count)
    }
    guard let fewest = scored.map(\.suspect).min() else { return [] }
    return scored.filter { $0.suspect == fewest }.map(\.set)
}

/// The last resort for a static sequence whose stars move further between frames than
/// `partitionWarps` expects: the sets whose warps all failed on magnitude alone and that
/// agree with one another.
///
/// Each set's shift is the median of its warps' translation per frame of distance, as a
/// vector, so that sets moving equally fast in different directions do not agree.  A set
/// agrees when it lies within the slope band (8%) of the median shift.  Nil unless more
/// than half of the eligible sets, and at least two, agree: one set, or a scatter of bad
/// fits on cloud, proves nothing.  `shift` is the length of the median shift in pixels.
func consistentFastHomographies(
  among candidates: [HomographyResultsCodable],
  imageWidth: Int = 0,
  imageHeight: Int = 0
) -> (sets: [HomographyResultsCodable], shift: Double)? {
    func middle(_ values: [Double]) -> Double { values.sorted()[values.count/2] }

    let eligible: [(set: HomographyResultsCodable, x: Double, y: Double)] =
      candidates.compactMap { set in
          guard set.neighborHomography.allSatisfy({ ($0.homography?.count ?? 0) >= 6 })
          else { return nil }
          let partition = set.partitionWarps(imageWidth: imageWidth, imageHeight: imageHeight)
          guard partition.good.isEmpty,
                !partition.oversized.isEmpty,
                partition.oversized.count == partition.suspect.count
          else { return nil }
          let shifts = partition.oversized.compactMap { warp -> (x: Double, y: Double)? in
              guard let m = warp.homography else { return nil }
              let d = Double(warp.frameIndex - set.frameIndex)
              return (x: m[2]/d, y: m[5]/d)
          }
          return (set, middle(shifts.map(\.x)), middle(shifts.map(\.y)))
      }
    guard !eligible.isEmpty else { return nil }

    let x = middle(eligible.map(\.x))
    let y = middle(eligible.map(\.y))
    let shift = hypot(x, y)
    let agreeing = eligible.filter { hypot($0.x - x, $0.y - y) <= shift * 0.08 }
    guard agreeing.count >= 2, agreeing.count * 2 > eligible.count else { return nil }
    return (agreeing.map(\.set), shift)
}

func medianHomography(
  among homographies: [HomographyResultsCodable]
) -> HomographyResultsCodable? {
    // Count the offsets that can actually be reused, not the entries: an entry with no
    // matrix is no wider a shape than a missing one.  `alignmentLooksOk` has already
    // rejected any set holding one, so in practice this equals `total`.
    func usableOffsets(_ results: HomographyResultsCodable) -> Int {
        results.neighborHomography.lazy.filter { $0.homography != nil }.count
    }
    guard let widest = homographies.map(usableOffsets).max() else { return nil }
    let fullShape = homographies.filter { usableOffsets($0) == widest }
    let sorted = fullShape.sorted { $0.compositeDeviation < $1.compositeDeviation }
    return sorted[sorted.count/2]
}

/// Copy `src`'s homography onto `targetFrameIndex`, pairing entries by **offset**
/// (`neighbor.frameIndex − selfFrameIndex`) against the offsets the target frame
/// actually has.  Offsets present on `src` but not on the target are dropped, and
/// offsets the target has but `src` lacks are filled from a linear model of `src`
/// (see `HomographyOffsetModel`).
///
/// This is what keeps the target frame's neighbor count independent of `src`'s.  Shifting
/// every neighbor index by a constant, which is how this used to be done, preserves the
/// source's count and offset shape instead, and that silently truncated every frame in
/// the sequence whenever the chosen source was an end frame.
///
/// Unlike `retargetNeighborHomography`, which only drops, this fills — appropriate on a
/// static tripod, where the warp to a neighbor `d` frames away is a function of `d`
/// alone.
func extrapolateNeighborHomography(
    from src: HomographyResultsCodable,
    toFrameIndex targetFrameIndex: Int,
    targetNeighborFrameIndices: [Int]
) -> [AlignmentWarpInfoCodable] {
    var srcByOffset: [Int: AlignmentWarpInfoCodable] = [:]
    for entry in src.neighborHomography {
        srcByOffset[entry.frameIndex - src.frameIndex] = entry
    }
    let model = HomographyOffsetModel(from: src)

    var ret: [AlignmentWarpInfoCodable] = []
    for targetNeighborFrameIndex in targetNeighborFrameIndices.sorted() {
        let offset = targetNeighborFrameIndex - targetFrameIndex
        if offset == 0 { continue }     // a frame is never its own neighbor
        // An entry the source has but could not solve counts as unmeasured: copying its
        // failure onto this frame would state something about this frame's alignment
        // that was never tested, and the model can cover the offset instead.  Candidates
        // reaching here have passed alignmentLooksOk, which already rejects a set with
        // any unsolved neighbor, so this is a guard rather than a common path.
        if let entry = srcByOffset[offset],
           entry.homography != nil
        {
            ret.append(
              AlignmentWarpInfoCodable(
                homography: entry.homography,
                deviation: entry.deviation,
                alignmentState: entry.alignmentState,
                frameIndex: targetNeighborFrameIndex
              )
            )
        } else if let model {
            ret.append(
              AlignmentWarpInfoCodable(
                homography: model.homography(atOffset: offset),
                // not measured for any frame at this distance, derived from the ones
                // that were — flagged so the gui and the horizon tuner can tell
                alignmentState: .usedExistingHomography,
                frameIndex: targetNeighborFrameIndex
              )
            )
        }
    }
    return ret
}

/// The cadence check's closing log line.  "All nominal" is said only when every gap
/// was measured and none differs from the nominal step.
func staticCadenceSummary(
  gapCount: Int,
  anomalousCount: Int,
  unmeasured: [Int],
  excludedCount: Int,
  timesTrusted: Bool
) -> String {
    let prefix = "static cadence check: \(gapCount - unmeasured.count) of \(gapCount) gaps measured"
    if unmeasured.isEmpty {
        return anomalousCount == 0
          ? "\(prefix), all nominal"
          : "\(prefix), \(anomalousCount) not nominal"
    }
    let shown = 10
    var names = unmeasured.sorted().prefix(shown).map { "\($0)-\($0 + 1)" }.joined(separator: ", ")
    if unmeasured.count > shown { names += " and \(unmeasured.count - shown) more" }
    let outcome = timesTrusted
      ? "\(excludedCount) of the unmeasured are long by their capture times and left out, " +
        "the rest are taken as nominal"
      : "their capture times are too irregular or missing to check, so they are taken as nominal"
    return "\(prefix), \(anomalousCount) not nominal; not measured between frames \(names): \(outcome)"
}

/// `extrapolateNeighborHomography`, made aware of capture gaps that are not one
/// nominal step long.
///
/// A neighbor pair whose span contains no anomalous gap gets exactly what
/// `extrapolateNeighborHomography` gives it — the median's own entry, bit for bit —
/// so sequences with a steady cadence are untouched.  A pair spanning an anomalous
/// gap gets the median warp for the *time* the span actually covers: the sum of its
/// gaps' durations in nominal steps, turned into a matrix by interpolating between
/// the median's own integer-offset entries (`CaptureCadence.fractionalHomography`).
/// Those entries carry `.usedExistingHomography`, the same "derived, not measured"
/// state the extrapolation path uses for offsets it fills from the model.
///
/// A neighbor is left out, so the merge does without it, when its pair spans a gap in
/// `excludedGaps` (long and unmeasured), or an anomaly that takes the pair's span past
/// three times the largest offset the median set measured: the warp would be a linear
/// guess far outside what was measured.
public func cadenceAwareNeighborHomography(
    from src: HomographyResultsCodable,
    toFrameIndex targetFrameIndex: Int,
    targetNeighborFrameIndices: [Int],
    anomalousGaps: [Int: Double],
    excludedGaps: Set<Int> = []
) -> [AlignmentWarpInfoCodable] {
    let nominal = extrapolateNeighborHomography(
      from: src,
      toFrameIndex: targetFrameIndex,
      targetNeighborFrameIndices: targetNeighborFrameIndices
    )
    guard !anomalousGaps.isEmpty || !excludedGaps.isEmpty else { return nominal }

    var anchors: [Int: [Double]] = [:]
    for entry in src.neighborHomography {
        guard let h = entry.homography else { continue }
        anchors[entry.frameIndex - src.frameIndex] = h
    }

    let spanLimit = 3.0 * Double(anchors.keys.map(abs).max() ?? 0)

    return nominal.compactMap { entry -> AlignmentWarpInfoCodable? in
        let neighborIndex = entry.frameIndex
        let low = min(targetFrameIndex, neighborIndex)
        let high = max(targetFrameIndex, neighborIndex)
        // the gaps this pair spans, keyed by their lower frame
        var span = 0.0
        var crossesAnomaly = false
        for gap in low..<high {
            if excludedGaps.contains(gap) { return nil }
            if let measured = anomalousGaps[gap] {
                span += measured
                crossesAnomaly = true
            } else {
                span += 1.0
            }
        }
        guard crossesAnomaly else { return entry }
        if span > spanLimit { return nil }
        let signedSpan = neighborIndex > targetFrameIndex ? span : -span
        guard let synthesized = CaptureCadence.fractionalHomography(
                atSpan: signedSpan,
                anchors: anchors
              )
        else { return entry }
        return AlignmentWarpInfoCodable(
          homography: synthesized,
          // derived from the median and the measured gap, not measured for this
          // pair itself — the same state the offset model's fills carry
          alignmentState: .usedExistingHomography,
          frameIndex: neighborIndex
        )
    }
}

/// A linear model of how a static sequence's neighbor homography varies with frame
/// offset, used to fill an offset the source set never measured.
///
/// On a static tripod the sky rotates at a constant rate, so the warp between a frame
/// and its neighbor `d` frames away is a function of `d` alone, and is exactly identity
/// at `d == 0`.  Each of the 9 matrix elements is fit as `h(d) = I + slope·d` by least
/// squares through that origin over whatever offsets the source did measure.  For a
/// rotation of angle θ·d the translation and off-diagonal terms are linear in `d` and
/// the diagonal stays ≈1, so this is first-order accurate at the small per-frame angles
/// of a timelapse.
///
/// Only reached on sequences too short for any frame to have a full neighbor set, since
/// `medianHomography(among:)` otherwise picks a source whose shape already covers every
/// interior frame's offsets.
struct HomographyOffsetModel {
    private static let identity: [Double] = [
      1, 0, 0,
      0, 1, 0,
      0, 0, 1
    ]

    /// per-element rate of change with respect to frame offset
    private let slope: [Double]

    /// nil when `results` holds no usable homography to fit
    init?(from results: HomographyResultsCodable) {
        var weightedSum = [Double](repeating: 0, count: 9)
        var offsetSquares: Double = 0
        for entry in results.neighborHomography {
            guard let h = entry.homography,
                  h.count == Self.identity.count
            else { continue }
            let offset = Double(entry.frameIndex - results.frameIndex)
            if offset == 0 { continue }
            for i in 0..<h.count {
                weightedSum[i] += offset * (h[i] - Self.identity[i])
            }
            offsetSquares += offset * offset
        }
        guard offsetSquares > 0 else { return nil }
        self.slope = weightedSum.map { $0 / offsetSquares }
    }

    func homography(atOffset offset: Int) -> [Double] {
        let distance = Double(offset)
        return zip(Self.identity, slope).map { $0 + $1 * distance }
    }
}

// `bestMedianHomography` and `isGood` lived here.  The moving path was their only
// caller: it classified frames with `isGood` and then, for each bad segment, ranked up
// to 20 candidates on each side by `compositeDeviation` and took the median.  Both are
// gone — the classification now reports which *warps* are doubtful rather than
// condemning the frame for one of them (`partitionWarps`), and the donor is the nearest
// good frame rather than the median-ranked one (`nearestGoodHomography`), because the
// median pick systematically lands about ten frames away and ten frames is a different
// motion whenever the pan rate is not constant.

/// Interpolate two homography sets onto a third (target) frame, pairing
/// entries by **offset** (`neighbor.frameIndex − selfFrameIndex`).  For each
/// expected neighbor of the target frame we look up the same offset in
/// `w0` and `w1`; if both have an entry, we interpolate the homography
/// matrices and stamp the result on the target's neighbor frame index.  An
/// offset missing from either side is dropped — better to omit a neighbor
/// than to mis-pair it and emit a homography for the wrong relative
/// distance.
func interpolateHomography(
  _ w0: HomographyResultsCodable,
  _ w1: HomographyResultsCodable,
  toFrameIndex targetFrameIndex: Int,
  targetNeighborFrameIndices: [Int],
  alpha: Double
) -> [AlignmentWarpInfoCodable] {
    var w0ByOffset: [Int: AlignmentWarpInfoCodable] = [:]
    for entry in w0.neighborHomography {
        w0ByOffset[entry.frameIndex - w0.frameIndex] = entry
    }
    var w1ByOffset: [Int: AlignmentWarpInfoCodable] = [:]
    for entry in w1.neighborHomography {
        w1ByOffset[entry.frameIndex - w1.frameIndex] = entry
    }

    var ret: [AlignmentWarpInfoCodable] = []
    for targetNeighborFrameIndex in targetNeighborFrameIndices.sorted() {
        let offset = targetNeighborFrameIndex - targetFrameIndex
        guard let w0Entry = w0ByOffset[offset],
              let w1Entry = w1ByOffset[offset],
              let w0H = w0Entry.homography,
              let w1H = w1Entry.homography
        else { continue }
        ret.append(
          AlignmentWarpInfoCodable(
            homography: interpolateHomography(w0H, w1H, alpha: alpha),
            alignmentState: .usedExistingHomography,
            frameIndex: targetNeighborFrameIndex
          )
        )
    }
    return ret
}

// interpolate linearly between two homographies with given alpha 
func interpolateHomography(
  _ h0: [Double],
  _ h1: [Double],
  alpha: Double
) -> [Double] {
      zip(h0,h1).map { (1.0 - alpha) * $0 + alpha * $1 }
}
