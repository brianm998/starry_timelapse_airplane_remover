import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking   // URLSession, URLRequest live here on Linux
#endif
import StarCppBridge
import Semaphore
import logging

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

// this class holds the logic for removing airplanes from a single frame

// the first pass is done upon init, finding and pruning outlier groups


public let finalMonitor = FileSystemMonitor(max: 32)

public let classificationTimingDataHolder = ClassificationTimingDataHolder()

public actor ClassificationTimingDataHolder {
    private var featureTime: TimeInterval = 0
    private var classificationTime: TimeInterval = 0
    private var outlierCount = 0
    private var frameCount = 0
    
    private var callback: ((TimeInterval,TimeInterval,Int,Int) -> Void)?
    
    public func setCallback(_ callback: (@Sendable (TimeInterval,TimeInterval,Int,Int) -> Void)?) {
        self.callback = callback
    }

    public func set(featureTime: TimeInterval,
                    classificationTime: TimeInterval,
                    outlierCount: Int)
    {
        self.featureTime += featureTime
        self.classificationTime += classificationTime
        self.outlierCount += outlierCount
        self.frameCount += 1
        callback?(featureTime, classificationTime, outlierCount, frameCount)
    }
}


final public actor FrameAirplaneRemover: Equatable, Hashable {

    fileprivate var frameSavingState: FrameSavingState = .notSaving {
        didSet {
            if let frameSavingStateChangeCallback = self.callbacks.frameSavingStateChangeCallback {
                frameSavingStateChangeCallback(self, oldValue, frameSavingState)
            }
        }
    }
    
    fileprivate var state: FrameProcessingState = .unprocessed {
        didSet {
            if let frameStateChangeCallback = self.callbacks.frameStateChangeCallback {
                frameStateChangeCallback(self, state)
            }
        }
    }

    public func getObserver() -> FrameObserver? { observer }
    
    public weak var observer: FrameObserver?

    public func set(observer: FrameObserver) {
        self.observer = observer

        Task {
            await observer.set(cleanMethod: cleanMethod)
            if let results = await alignmentProcessor.readEarthNeighborHomographyForThisFrame() {
                //Log.d("frame \(frameIndex) setting number of earth alignments \(results)")
                await observer.set(earthAlignmentResults: results)
            } else {
                //Log.d("frame \(frameIndex) NO number of earth alignments")
            }

            if let results = await alignmentProcessor.readStarNeighborHomographyForThisFrame() {
                //Log.d("frame \(frameIndex) setting number of star alignments \(results)")
                await observer.set(starAlignmentResults: results)
            } else {
                //Log.d("frame \(frameIndex) NO number of star alignments")
            }
        }
    }
    
    public func set(state: FrameProcessingState) {
        // An edit made since the running save began is not in the image that save is writing: its
        // progress, and above all its `.complete`, do not describe this frame any more.
        if hasEditsNewerThanRunningSave() {
            Log.i("frame \(frameIndex) edited during its save, staying .userModified instead of \(state)")
            self.state = .userModified
            return
        }
        Log.i("frame \(frameIndex) transitioning to state \(state)")
        self.state = state
        if state == .complete {
            handledEditCount = editCount
            Task { await self.releaseRecomputableState(alsoNudgingNeighbours: true) }
        }
    }

    /// Release the per-frame buffers that can be rebuilt on demand.
    ///
    /// These are caches, not state. `outlierImageData` is rebuilt by
    /// `OutlierGroups.outlierImageDataFunc()` from the groups the frame still holds, and
    /// `cachedFinalHorizonMask` by `loadOrCreateFinalHorizonMask()` from the mask on
    /// disk. Nothing is lost by dropping them — but at 42MP they are ~80MB and ~40MB
    /// per frame, they live as long as the frame does, and no reservation covers them:
    /// the MemoryMonitor never hears about them at all. Across a long sequence that
    /// accumulation is larger than anything the gate does account for.
    ///
    /// Neighbours read this frame's `outlierImageData` while classifying — see
    /// OutlierGroupFeature's nearbyDirectOverlapScore / boundingBoxOverlapScore /
    /// neighborLineThetaScore, which reach into the previous and next frames — so it can
    /// be re-materialised after we drop it. That is why a completing frame also nudges
    /// any already-complete neighbour: frame N+1 completing collects the buffer that
    /// N+1's own classification rebuilt on frame N. Without that, the steady state is
    /// one live buffer per frame again, which is what we are trying to avoid.
    ///
    /// Deliberately does NOT drop `skyKeyPoints` / `earthKeyPoints`: they are ~1MB
    /// against the ~120MB above, and their `didSet` reports keypoint counts to the
    /// frame observer, so clearing them would make completed frames read as having zero
    /// keypoints in the UI.
    public func releaseRecomputableState(alsoNudgingNeighbours: Bool = false) async {
        Log.d("frame \(frameIndex) releasing recomputable per-frame buffers" +
              (alsoNudgingNeighbours ? " (and nudging neighbours)" : " (nudged)"))
        await outlierProcessor.releaseOutlierImageData()
        await horizonProcessor.releaseCachedFinalHorizonMask()

        // One level only — a nudged neighbour must not nudge back.
        guard alsoNudgingNeighbours else { return }
        for neighbour in [previousFrame, nextFrame] {
            guard let neighbour else { continue }
            if await neighbour.processingState() == .complete {
                await neighbour.releaseRecomputableState()
            }
        }
    }
    
    public func set(frameSavingState: FrameSavingState) {
        Log.i("frame \(frameIndex) transitioning to saving state \(frameSavingState)")
        self.frameSavingState = frameSavingState
    }
    
    public func processingState() -> FrameProcessingState { return state }

    public func savingState() -> FrameSavingState { return frameSavingState } 
    
    nonisolated public func hash(into hasher: inout Hasher) {
        hasher.combine(frameIndex)
    }

    public func hashValue() async -> Int {
        var hasher = Hasher()
        await self.asyncHash(into: &hasher)
        return hasher.finalize()
    }
    
    public func asyncHash(into hasher: inout Hasher) async {
        self.hash(into: &hasher)

        hasher.combine(self.state)
        
        if let outlierGroups = await outlierProcessor.getOutlierGroups() {
            await outlierGroups.asyncHash(into: &hasher)
        }
    }
    
    nonisolated public let width: Int
    nonisolated public let height: Int
    nonisolated public let componentsPerPixel: Int
    nonisolated public let frameIndex: Int

    /// How far the sky-over-earth composite blends across the horizon mask's
    /// boundary instead of switching at it.  The ramp climbs from the boundary
    /// into sky that both layers are known to have clean, so its only effect is
    /// to spread a brightness mismatch between them — measured at ~5% during
    /// twilight, where a hard edge drew it as a second horizon — across enough
    /// pixels to be invisible.  Where the layers agree, blending changes nothing.
    static let horizonFeatherPixels = 24

    // MARK: - "Already on disk" predicates
    //
    // Cheap answers to "has this stage already run for this frame?", for
    // `FrameGraphBuilder` and for the `AsyncOperation.hasWorkToDo()` overrides.
    //
    // Each stage below used to answer that question only by *doing* its load: a
    // KeypointOp parsed its 1.4MB feature YAML (45ms), a HorizonDetectionOp decoded a
    // full-res mask and scanned it row by row (~120ms), and a HorizonMergeOp did the
    // same again — then threw the result away.  Measured on a 1312-frame 6000×4000
    // sequence that came to ~370s of CPU and 3.1GB of reads to establish that there
    // was nothing to do.  A stat answers the same question in ~6us.
    //
    // `nonisolated`, and reading only `nonisolated let` state, so the graph builder can
    // survey a whole sequence without an actor round-trip per frame.
    //
    // Deliberately existence, not validity.  That is exactly as strong as the check
    // these replace: `loadOrCreateOCVFeatures` and `loadOrCreateMergedHorizonMask`
    // already reuse whatever is on disk, and the only input that forces a recompute is
    // the one encoded in the filename (see `Config.keypointFilename`).  A file that
    // exists but cannot be parsed — a write interrupted by a crash, say — is handled
    // where it always was: the load returns nil and the caller recomputes.

    /// True when this frame's first-round horizon mask is already on disk.
    nonisolated public func horizonMaskExistsOnDisk() -> Bool {
        imageAccessor.imageExists(frameIndex: frameIndex,
                                  ofType: .horizon,
                                  atSize: .original)
    }

    /// True when this frame's merged horizon mask is already on disk.
    nonisolated public func mergedHorizonMaskExistsOnDisk() -> Bool {
        imageAccessor.imageExists(frameIndex: frameIndex,
                                  ofType: .mergedHorizon,
                                  atSize: .original)
    }

    /// True when the user has painted this frame's horizon: `horizonReference/` beside the
    /// merged masks, under the same file name, which is where `loadHorizonReferenceMask`
    /// looks first.
    nonisolated public func horizonReferenceExistsOnDisk() -> Bool {
        guard let mergedPath = imageAccessor.nameForImage(frameIndex: frameIndex,
                                                          ofType: .mergedHorizon,
                                                          atSize: .original)
        else { return false }
        let referenceDir = URL(fileURLWithPath: mergedPath)
          .deletingLastPathComponent()
          .deletingLastPathComponent()
          .appendingPathComponent("horizonReference")
        return imageAccessor.referenceFileNames(frameIndex: frameIndex).contains {
            FileManager.default.fileExists(atPath: referenceDir.appendingPathComponent($0).path)
        }
    }

    /// Whether this frame's first-round horizon needs nothing more done to it, for the
    /// builder's survey and the progress shown on open.
    ///
    /// A painted frame of a moving sequence counts as done without a mask on disk: its
    /// detection returns the painting and writes nothing, so asked by file alone it was
    /// never done, and every reopen of a finished sequence put one op per painted frame
    /// back on the horizon step — ten "horizons to redo" on a sequence with ten references,
    /// each of which loaded its reference and stopped.  Not on a fixed camera, where the
    /// painted reference is the whole sequence's and the masks feed the merge's vote.
    nonisolated public func horizonDetectionIsDone(config: Config) -> Bool {
        horizonMaskExistsOnDisk()
          || (config.tripodHeadWasMoving && horizonReferenceExistsOnDisk())
    }

    /// `horizonDetectionIsDone`'s counterpart for the merged mask, for the same reason:
    /// `loadOrCreateMergedHorizonMask` returns a painted frame's reference without merging
    /// or writing anything.  On a fixed camera one merge serves the whole sequence and is
    /// asked about on one frame, which a single painted frame must not answer for.
    nonisolated public func horizonMergeIsDone(config: Config) -> Bool {
        mergedHorizonMaskExistsOnDisk()
          || (config.tripodHeadWasMoving && horizonReferenceExistsOnDisk())
    }

    /// True when this frame's persisted OpenCV feature set for `type` is already on
    /// disk.  Takes the config rather than reading it, so this stays synchronous and
    /// nonisolated; the caller already has one.
    nonisolated public func keypointsExistOnDisk(ofType type: FrameViewMode,
                                                 config: Config) -> Bool
    {
        config.existingKeypointPath(frameIndex: frameIndex, ofType: type) != nil
    }

    /// True when this frame's classified outlier set is already on disk.
    ///
    /// The same file `init` looks for to decide that a frame is `.userModified` — see
    /// below — spelled from the config rather than from `outlierProcessor`, whose
    /// `outliersDirname` is `async` and would make this an actor hop per frame.
    nonisolated public func outliersExistOnDisk(config: Config) -> Bool {
        FileManager.default.fileExists(
          atPath: "\(config.outlierOutputDirname)/\(frameIndex)/\(BlobBinarySaver.outlierBinaryFilename)"
        )
    }

    /// True when this frame's finished output image is already on disk.
    ///
    /// With `outputPredatesDecisions`, the test `init` makes to start a frame off
    /// `.complete`.  Existence only, like the rest of these: a reprocess deletes the output,
    /// but a user edit leaves it until the frame is saved again, which a forced quit can
    /// prevent.
    nonisolated public func outputFileExistsOnDisk() -> Bool {
        imageAccessor.imageExists(frameIndex: frameIndex,
                                  ofType: .final,
                                  atSize: .original)
    }

    /// True when the outlier decisions stored for this frame changed after its output image
    /// was made from them.  See `OutputDecisions`.
    nonisolated public func outputPredatesDecisions(config: Config) -> Bool {
        OutputDecisions(frameIndex: frameIndex, config: config)
          .isStale(cleanMethod: config.cleanMethod(for: frameIndex))
    }

    /// Whether a render should save the decisions it is about to use: always with
    /// `writeOutlierGroupFiles`, and otherwise only over a file that is already there, so
    /// that the image and the stored decisions agree without creating one (#458).
    private func savesDecisionsOnFinish(config: Config) -> Bool {
        Self.savesDecisionsOnFinish(frameIndex: frameIndex, config: config)
    }

    /// Releasing a frame's outlier groups follows the same rule.
    static func savesDecisionsOnFinish(frameIndex: Int, config: Config) -> Bool {
        config.writeOutlierGroupFiles ||
          FileManager.default.fileExists(
            atPath: OutputDecisions(frameIndex: frameIndex, config: config).paintDataPath)
    }

    /// What a render about to use the loaded groups is made from, nil without groups.
    private func outputDecisionsEntry(selecting selection: RemovalMaskSelection,
                                      config: Config) async -> OutputDecisions.Entry?
    {
        guard let outlierGroups = await outlierProcessor.getOutlierGroups() else { return nil }
        var ids: [UInt16] = []
        for (id, group) in await outlierGroups.getMembers() {
            if let reason = await group.shouldRemove(), selection.covers(reason) {
                ids.append(id)
            }
        }
        return OutputDecisions(frameIndex: frameIndex, config: config).entry(ids: ids)
    }

    /// True when anything `deleteMergeOutput` deletes is on disk: the output image, or any
    /// of the processed images it is linked from.
    ///
    /// Not `outputFileExistsOnDisk`, which is the question for "is this frame done".  The
    /// output lives in the user's output directory and the processed images in the temp
    /// one, so deleting the output directory by hand leaves the processed images behind,
    /// and `finishAuto` links them straight back as the new output.  Asked that way, the
    /// `output` stage's invalidation passed over every frame of a sequence whose output
    /// directory was gone, and a reprocess under a new merge put the old merge back.
    nonisolated public func mergeOutputExistsOnDisk() -> Bool {
        [FrameViewMode.final, .autoProcessed, .autoSelectiveProcessed, .selectiveProcessed,
         .dirtyProcessed]
          .contains { imageAccessor.imageExists(frameIndex: frameIndex,
                                                ofType: $0,
                                                atSize: .original) }
    }

    // populated by pruning

    public func getOutlierGroups() async -> OutlierGroups? { await outlierProcessor.getOutlierGroups() }
    
    /// The merges built for this frame: see `PendingMerges`.
    nonisolated let pendingMerges = PendingMerges()

    /// What a merge needs in memory before it classifies: this frame's saved outlier groups and both
    /// neighbours', whose groups the classifier's features read.  Loads only, never calculates or
    /// classifies, so a neighbour's merge is never waited on.  Throws if this frame has none.
    func loadOutliersForMerge() async throws {
        do {
            try await loadOutliers(loadOnly: true)
            // a neighbour whose file cannot be read fails its own frame, not this one
            for neighbour in [getPreviousFrame(), getNextFrame()].compactMap({ $0 }) {
                do {
                    try await neighbour.loadOutliers(loadOnly: true)
                } catch is OutlierFileUnreadable {
                    Log.w("frame \(frameIndex) is judged without the groups of frame \(neighbour.frameIndex)")
                }
            }
            _ = try await requireOutlierGroups()
        } catch {
            set(state: .unprocessed)
            throw error
        }
    }

    /// This frame's outlier groups.  Without them nothing can be removed, so rather than let the frame
    /// be written and marked complete with its airplanes in, this throws.  Whoever runs the finish posts
    /// `frameFinishFailed` with the reason: `MergeOp`, `FrameSaveQueue` and `set(cleanMethod:)`.
    private func requireOutlierGroups() async throws -> OutlierGroups {
        if let groups = await outlierProcessor.getOutlierGroups() { return groups }
        throw "its outlier groups were not loaded, so no airplanes were removed"
    }

    /// See `FrameOutlierProcessor.releaseOutlierGroups()`.
    public func releaseOutlierGroups() async -> Bool { await outlierProcessor.releaseOutlierGroups() }

    nonisolated private let outlierGroupsHold = OutlierGroupsHold()

    /// A client says whether it holds this frame's groups (the mac gui, for the frames its window shows).
    /// `releaseOutlierGroups()` refuses while it does.
    nonisolated public func setHoldsOutlierGroups(_ held: Bool) { outlierGroupsHold.isHeld = held }
    nonisolated public var holdsOutlierGroups: Bool { outlierGroupsHold.isHeld }

    /// A run's merge of this frame is done: release whichever of this frame and its neighbours no
    /// merge still has to read, so a run's memory does not grow with every frame.
    func releaseOutlierGroupsNoLongerMerged() async {
        for frame in [previousFrame, self, nextFrame].compactMap({ $0 }) {
            _ = await frame.releaseOutlierGroups()
        }
    }

    /// The decision counts this frame had when its groups were released, nil while they are loaded or
    /// if they never were.
    public func releasedOutlierCounts() async -> OutlierCounts? { await outlierProcessor.releasedCounts }

    /// See `FrameOutlierProcessor.loadCountsFromSummary()`.
    @discardableResult
    public func loadOutlierCountsFromSummary() async -> Bool { await outlierProcessor.loadCountsFromSummary() }

    // Goes through set(state:) rather than assigning directly so the completion hook
    // that releases this frame's recomputable buffers actually fires.
    public func changesHandled() { self.set(state: .complete) }

    // bumped by every `markAsChanged()`
    private var editCount = 0
    // `editCount` when the frame was last `.complete`
    private var handledEditCount = 0
    // `editCount` when the latest save read this frame's decisions
    private var savedEditCount = 0
    // the same, only while that save is running
    private var savingEditCount: Int?

    /// True while a save is reading this frame's decisions and groups.
    func isSaving() -> Bool { savingEditCount != nil }

    private func hasEditsNewerThanRunningSave() -> Bool {
        if let savingEditCount { return savingEditCount != editCount }
        return false
    }

    /// `FrameSaveQueue` calls this just before it reads the decisions it is going to save.
    func saveWillReadEdits() {
        savingEditCount = editCount
        savedEditCount = editCount
    }

    /// The save announced by `saveWillReadEdits()` is over.  The frame is only handled if the save
    /// `succeeded` and nothing was edited since it read the decisions.
    func saveEnded(succeeded: Bool) {
        let stale = hasEditsNewerThanRunningSave()
        savingEditCount = nil
        if stale {
            self.state = .userModified
        } else if succeeded {
            changesHandled()
        }
    }

    /// True when an edit has been made that no save, running or finished, has read.
    func hasEditsSinceLastSave() -> Bool { editCount != savedEditCount }

    /// The frame's decision counts, or nil when its outlier groups are not loaded.
    public func decisionCounts() async -> (positive: Int, negative: Int, undecided: Int, trash: Int)? {
        guard let outlierGroups = await outlierProcessor.getOutlierGroups() else { return nil }
        let outliers = await outlierGroups.getMembers()
        var totalPositive: Int = 0
        var totalNegative: Int = 0
        var totalUnknown: Int = 0
        for (_, group) in outliers {
            if let shouldRemove = await group.shouldRemove() {
                if shouldRemove.willRemove {
                    totalPositive += 1
                } else {
                    totalNegative += 1
                }
            } else {
                totalUnknown += 1
            }
        }
        let trashCount = await outlierGroups.getTrash().count
        return (totalPositive, totalNegative, totalUnknown, trashCount)
    }

    public func updateCombineSubjects() async {
        if let counts = await decisionCounts() {
            // update the observer here
            await observer?.set(numberOfPositiveOutliers: counts.positive,
                                numberOfNegativeOutliers: counts.negative,
                                numberOfUndecidedOutliers: counts.undecided,
                                numberOfTrashOutliers: counts.trash)
        }
    }

    private var saveTimerTask: Task<Void,Never>?
    // identifies the latest timer, so a finishing task clears `saveTimerTask` only if it is
    // still the current one and not a newer timer that replaced it
    private var saveTimerGeneration = 0
    
    public func startSaveTimerTask(waitTime: TimeInterval = 12,
                                   closure: @Sendable @escaping () async throws -> Void)
    {
        if let saveTimerTask { saveTimerTask.cancel() }

        saveTimerGeneration += 1
        let generation = saveTimerGeneration
        saveTimerTask = Task {
          do {
            try? await Task.sleep(nanoseconds: UInt64(waitTime*1_000_000_000))
            try Task.checkCancellation()
            try await closure()
          } catch is CancellationError {
            // a later edit superseded this one
          } catch {
            Log.e("error: \(error)")
          }
          if saveTimerGeneration == generation { saveTimerTask = nil }
        }
    }
    
    // when this happens, re-calculate and send to all the combine subjects
    public func markAsChanged() async {

        // cancel the save timer,
        // whatever process modified this frame can stick it back in purgatory
        if let saveTimerTask { saveTimerTask.cancel() }
        
        //Log.d("mark as changed")
        editCount += 1
        self.state = .userModified
        callbacks.frameEditedCallback?(self)
        //Task { await self.updateCombineSubjects() }
        await self.updateCombineSubjects()
    }

    public func hasChanges() -> Bool { self.state == .userModified }

    /// Whether this frame holds an edit that is not on disk yet.  Narrower than `hasChanges()`: a frame
    /// of a reopened sequence whose image is missing or older than its decisions is `.userModified` too,
    /// but what it holds was read from disk.
    public func hasUnsavedEdits() -> Bool { hasChanges() && editCount != handledEditCount }

    /// Whether an edit is not yet in the finished image, whatever `state` says: a save that fails part way leaves
    /// the frame in the state it got to, not `.userModified`.
    func hasUnwrittenEdits() -> Bool { editCount != handledEditCount }

    public let outputFilename: String

    public let configManager: ConfigManager
    public let callbacks: Callbacks

    public let baseName: String

    // did we load our outliers from a file?

    // doubly linked list
    public weak var previousFrame: FrameAirplaneRemover?
    public weak var nextFrame: FrameAirplaneRemover?

    public func getPreviousFrame() -> FrameAirplaneRemover? { previousFrame }
    
    public func setPreviousFrame(_ frame: FrameAirplaneRemover) {
        previousFrame = frame
    }

    public func getNextFrame() -> FrameAirplaneRemover? { nextFrame }
    
    public func setNextFrame(_ frame: FrameAirplaneRemover) {
        nextFrame = frame
    }

    // if this is false, just write out outlier data
    let writeOutputFiles: Bool

    nonisolated public let imageAccessor: ImageAccessor

    private let completion: (() async -> Void)?
    

    private weak var imageSequence: ImageSequence?

    internal let alignmentProcessor: FrameAlignmentProcessor
    internal let horizonProcessor: FrameHorizonProcessor
    internal let outlierProcessor: FrameOutlierProcessor

    // Set by FrameGraphBuilder for static sequences; nil for moving sequences.

    public init(with configManager: ConfigManager,
                initialConfig: Config,
                width: Int,
                height: Int,
                componentsPerPixel: Int,
                callbacks: Callbacks,
                imageSequence: ImageSequence,
                atIndex frameIndex: Int,
                outputFilename: String,
                baseName: String,       // source filename without path
                writeOutputFiles: Bool = true,
                imageAccessor: ImageAccessor,
                completion: (@Sendable () async -> Void)? = nil) async throws
    {
        //Log.d("frame \(frameIndex) init begin")
        self.imageSequence = imageSequence
        self.imageAccessor = imageAccessor
        self.writeOutputFiles = writeOutputFiles
        self.configManager = configManager
        self.baseName = baseName
        self.callbacks = callbacks
        self.frameIndex = frameIndex // frame index in the image sequence
        self.outputFilename = outputFilename
        self.completion = completion
        self.width = width
        self.height = height

        self.componentsPerPixel = componentsPerPixel

        self.alignmentProcessor = FrameAlignmentProcessor(
            frameIndex: frameIndex,
            width: width,
            height: height,
            componentsPerPixel: componentsPerPixel,
            imageAccessor: imageAccessor,
            configManager: configManager,
            imageSequence: imageSequence
        )
        self.horizonProcessor = FrameHorizonProcessor(
            frameIndex: frameIndex,
            imageAccessor: imageAccessor,
            configManager: configManager,
            imageSequence: imageSequence
        )
        self.outlierProcessor = FrameOutlierProcessor(
            frameIndex: frameIndex,
            imageAccessor: imageAccessor,
            configManager: configManager,
            callbacks: callbacks,
            imageSequence: imageSequence,
            width: width,
            height: height,
            componentsPerPixel: componentsPerPixel
        )

        // call directly in init becuase didSet() isn't called from here :P
        await alignmentProcessor.setFrame(self)
        await horizonProcessor.setFrame(self)
        await outlierProcessor.setFrame(self)
        //Log.d("config.numberAlignedNeighborFrames \(config.numberAlignedNeighborFrames)")
        await alignmentProcessor.setNumberOfAlignedFrames(with: initialConfig)
        await alignmentProcessor.setNumberOfStaticNeighborFrames(with: initialConfig)
        await self.set(
          cleanMethod: initialConfig.cleanMethod(for: frameIndex),
          process: false,
          update: false
        )
        //Log.d("frame \(frameIndex) init mid")
        
        // Through the predicates above rather than spelled out again here, so that what a
        // frame's state says on load and what a survey of the sequence counts cannot drift
        // apart.  Also drops an actor hop per frame: `outlierProcessor.outliersDirname` is
        // `async`, and this is on the path every frame of every sequence takes.
        if outputFileExistsOnDisk() {
            self.state = outputPredatesDecisions(config: initialConfig) ? .userModified : .complete
        } else if outliersExistOnDisk(config: initialConfig) {
            // if we have outliers, mark it as userModified (classified),
            // even if some are not classified
            self.state = .userModified
        }
        //Log.d("frame \(frameIndex) init mid 2")
        
        if let frameStateChangeCallback = callbacks.frameStateChangeCallback {
            frameStateChangeCallback(self, self.state)
        }

        await self.updateCombineSubjects()
        //Log.d("frame \(frameIndex) init end")

    }

    // threshold used for throwing out bad pixels before replacing with them
    public var pixelThreshold: Double {
        get async {
            let config = await configManager.config()
            return config.pixelThreshold
        }
    }

    /// Whether this frame's aligned image of `type` can be produced: its homographies
    /// exist, so `loadOrCreate…AlignedImage` can build it. This, not the file existing, is
    /// what the GUI's aligned view modes and `HorizonRefinementOp` ask, because in the
    /// default mode the full-size aligned TIFFs are never written.
    public func canProduceAlignedImage(of type: FrameViewMode) async -> Bool {
        switch type {
        case .starAligned:
            return await alignmentProcessor.readStarNeighborHomographyForThisFrame() != nil
        case .earthAligned:
            return await alignmentProcessor.readEarthNeighborHomographyForThisFrame() != nil
        default:
            return false
        }
    }

    /// Makes sure the full-size aligned image of `type` is on disk, building and saving it
    /// (uncompressed, no fsync) if it is not. For the GUI, when the user opens an aligned
    /// view at full resolution in a run that skipped writing it.
    public func ensureFullSizeAlignedImage(of type: FrameViewMode) async throws {
        guard type.isRecomputableCache else { return }
        if imageAccessor.imageExists(frameIndex: frameIndex, ofType: type, atSize: .original) {
            return
        }
        switch type {
        case .starAligned:
            _ = try await alignmentProcessor.loadOrCreateStarAlignedImage(forceFullSizeSave: true)
        case .earthAligned:
            _ = try await alignmentProcessor.loadOrCreateEarthAlignedImage(forceFullSizeSave: true)
        default:
            break
        }
    }

          
    /// Deletes this frame's alignment products — the stored homography, the record of how
    /// many neighbours were aligned, and the images derived from them — leaving the
    /// horizon masks and the finished output alone.
    ///
    /// Split from `invalidateStarAlignmentIfExists`, which is this plus the merge output.
    /// The two were one call because a stale alignment does make the output stale, and
    /// that is still true — `ArtifactStage.alignment.andDownstream` includes `.output`.
    /// What is not true is the converse: a setting that changes only how the removed
    /// pixels are painted should redo the merge and keep the alignment, which is the
    /// expensive half.
    public func invalidateAlignmentIfExists() async throws -> Bool {
        imageAccessor.deleteImages(
          frameIndex: frameIndex,
          ofTypes: [.starAligned, .earthAligned, .subtraction],
          atSizes: [.original, .preview]
        )
        try await alignmentProcessor.removeNumberOfAlignedImagesForThisFrameFile()
        try await alignmentProcessor.removeNeighborStarHomography()
        // Clear in-memory homography caches so reprocessing recomputes them
        // rather than reusing the stale cached values.
        await alignmentProcessor.clearHomographyCache()
        self.state = .unprocessed
        return true
    }

    /// Deletes this frame's star aligned merge and the subtraction image made from it, and the
    /// earth aligned merge with `includingEarth`, keeping the homographies they were warped by,
    /// so the next merge rebuilds them from the stored alignment.  Returns whether there was anything to delete.
    ///
    /// For the `alignedMerge` stage: a setting that changes how the warped neighbours are
    /// combined, which `invalidateAlignmentIfExists` would answer by refitting every one.
    nonisolated public func discardAlignedMerges(includingEarth: Bool) -> Bool {
        var types: [FrameViewMode] = [.starAligned, .subtraction]
        if includingEarth { types.append(.earthAligned) }
        guard types.contains(where: {
            imageAccessor.imageExists(frameIndex: frameIndex, ofType: $0, atSize: .original)
        }) || AlignedReferenceStore.exists(frameIndex: frameIndex, config: imageAccessor.config)
        else { return false }
        imageAccessor.deleteImages(frameIndex: frameIndex,
                                   ofTypes: types,
                                   atSizes: [.original, .preview])
        return true
    }

    /// Deletes star-alignment-related cached images and keypoint files for this
    /// frame if they have already been computed.  Returns `true` when something
    /// was invalidated so the caller knows whether to trigger reprocessing.
    /// Only alignment files are removed; horizon masks are left intact.
    public func invalidateStarAlignmentIfExists() async throws -> Bool {
        // Output first: `deleteMergeOutput` moves a `.complete` frame back one step, and
        // the alignment call below then takes it all the way to `.unprocessed`, which is
        // where a frame with neither is.
        deleteMergeOutput()
        return try await invalidateAlignmentIfExists()
    }

    /// Put this frame's state back to what a freshly opened sequence would give it, by the
    /// same rule `init` uses.
    ///
    /// For after artifacts have been deleted underneath it.  Through the same two
    /// predicates rather than a second rule spelled out here, so that a frame's state
    /// after an invalidation and its state on the next open cannot disagree.
    public func resetStateFromDisk(config: Config) {
        if outputFileExistsOnDisk() {
            self.set(state: outputPredatesDecisions(config: config) ? .userModified : .complete)
        } else if outliersExistOnDisk(config: config) {
            self.set(state: .userModified)
        } else {
            self.set(state: .unprocessed)
        }
    }
    

    public nonisolated func process(
      startIndex: Int = 0,
      endIndex: Int? = nil,      // will be last index of frames
      progressClosure: @Sendable @escaping (SequenceProcessingState) -> Void,
      cancelledClosure: @Sendable @escaping () -> Void = {},
      cancelledSince: Int? = nil,   // a `FrameGraphBuilder.cancelMark`
      resumingPause: Bool = true
    ) async {
        Log.d("processAll")

        Task.detached(priority: .userInitiated) {
            // build with a graph of dependencies between different frames at
            // different steps of the process
            await frameGraphBuilder.build(
              frames: await self.allFrames,
              startIndex: startIndex,
              endIndex: endIndex,
              closure: { errorArray in
                if errorArray.count == 0 {
                    // success
                    progressClosure(.done) // XXX make more of these
                } else {
                    // some failures, also reported in errorClosure first
                    progressClosure(.error(String(errorArray.joined(separator: "\n"))))
                }
            }, errorClosure: { errorString in
                Log.e("handle this error: \(errorString)")
            }, cancelledClosure: {
                cancelledClosure()
            }, cancelledSince: cancelledSince, resumingPause: resumingPause)
        }
    }

    
    public var allFrames: [FrameAirplaneRemover] {
        get async {
            var nextFrame: FrameAirplaneRemover? = await self.firstFrameInSequence
            var ret: [FrameAirplaneRemover] = []
            while nextFrame != nil {
                if let frame = nextFrame {
                    ret.append(frame)
                    nextFrame = await frame.getNextFrame()
                }
            }
            return ret
        }
    }

    var firstFrameInSequence: FrameAirplaneRemover {
        get async {
            var firstFrame = self
            while await firstFrame.getPreviousFrame() != nil {
                if let prev = await firstFrame.getPreviousFrame() {
                    firstFrame = prev
                }
            }
            return firstFrame
        }
    }
    

    public func deleteAllProcessedImages() {
        for viewMode in FrameViewMode.allCases {
            if viewMode == .original { continue }

            try? imageAccessor.deleteImage(frameIndex: frameIndex,
                                           ofType: viewMode,
                                           atSize: .original)

            try? imageAccessor.deleteImage(frameIndex: frameIndex,
                                           ofType: viewMode,
                                           atSize: .preview)
            
        }
    }
    public func deleteMergeOutput() {
        imageAccessor.deleteImages(
            frameIndex: frameIndex,
            ofTypes: [.autoProcessed, .autoSelectiveProcessed, .selectiveProcessed,
                      .dirtyProcessed, .final],
            atSizes: [.original, .preview]
        )
        if state == .complete {
            state = .outlierProcessingComplete
        }
    }


    public func finish() async throws {
        switch await self.cleanMethod {
        case .automatic(let useOutliers):
            try await self.finishAuto(useOutliers: useOutliers)
        case .selective:
            try await self.finishSelective()
        case .dirty:
            try await self.finishDirty()
        }
    }

    /// The dirty clean method's image: `original − aligned reference` per channel, clipped at 0,
    /// in the original's own bit depth and channels, over the whole frame.  The reference is the
    /// one the outlier subtraction uses (`loadOrCreateAlignedReference`): the star alignment in the
    /// sky blended with the earth alignment on the ground, or the star alignment alone with horizon
    /// detection off.  So a static star or static ground goes to ~0 and only what moved is left,
    /// in the sky and on the ground alike.  This is exactly the union of the two halves the earlier
    /// dirty sky and dirty earth methods each wrote.
    ///
    /// On a moving camera, a frame whose ground neighbours cannot be tracked has the original as
    /// its earth reference, so its ground is near-black; that is the right answer for "what
    /// moved", not a defect.
    func createDirtyImage() async throws -> PixelatedImage {
        let aligned = try await loadOrCreateAlignedReference()

        guard let original = try await imageAccessor.load(frameIndex: frameIndex,
                                                          type: .original,
                                                          atSize: .original)
        else {
            throw "frame \(frameIndex) couldn't load original image for a dirty image"
        }

        // a full-frame pixel loop, off the pool like the grayscale subtraction
        let reference = aligned.reference
        return try await NativeWork.run {
            try original.subtractColor(reference, mask: nil)
        }
    }

    /// Finishes a frame under `.dirty`: writes `createDirtyImage` as the
    /// processed image and links it as the final.  No outlier or blob work, and no outlier files.
    public func finishDirty() async throws {
        let outputType = FrameViewMode.dirtyProcessed
        let outputSizes = await self.outputSizes

        if imageAccessor.imageExists(frameIndex: frameIndex, ofType: outputType, atSize: .original) {
            Log.i("frame \(frameIndex) \(outputType) already done")
            try await imageAccessor.linkFinals(frameIndex: frameIndex, as: outputType, atSizes: outputSizes)
            self.set(state: .complete)
            return
        }

        if !self.writeOutputFiles {
            Log.d("frame \(self.frameIndex) not writing output files")
            self.set(state: .complete)
            if let completion { await completion() }
            return
        }

        // the original, the reference and the result
        let estimatedBytes = MemoryMonitor.estimatedImageBytes(
            width: width,
            height: height,
            componentsPerPixel: componentsPerPixel
        ) * 3
        await MemoryMonitor.shared.waitForMemory(needed: estimatedBytes)

        self.set(state: .finishing)
        let config = await configManager.config()
        var image = try await createDirtyImage()
        if config.imageBitsPerComponent == 8 {
            // as finishSelective does: an 8-bit sequence is written back out at 8 bits
            image = image.ensure8Bits
        }

        self.set(state: .writingOutputFile)
        try await imageAccessor.save(image,
                                     frameIndex: frameIndex,
                                     as: outputType,
                                     atSizes: outputSizes,
                                     overwrite: true)
        try await imageAccessor.linkFinals(frameIndex: frameIndex,
                                           as: outputType,
                                           atSizes: outputSizes)

        self.set(state: .complete)
        await MemoryMonitor.shared.memoryFreed()
        if let completion { await completion() }
        Log.i("frame \(self.frameIndex) complete (\(outputType))")
    }
    
    // run after shouldRemove has been set for each group,
    // does the final removing and then writes out the output files
    public func finishSelective() async throws {
        Log.d("frame \(self.frameIndex) starting to finish")

        // Gate on memory before loading the original image for final output
        let estimatedBytes = MemoryMonitor.estimatedImageBytes(
            width: width,
            height: height,
            componentsPerPixel: componentsPerPixel
        )
        await MemoryMonitor.shared.waitForMemory(needed: estimatedBytes)

        mkdir(await outlierProcessor.outliersDirname)
        
        let config = await configManager.config()
        // Finishing a frame saves decisions only with writeOutlierGroupFiles on (#458);
        // edits always save (testADecisionIsSavedWithoutWriteOutlierGroupFiles). The gherkin
        // features uiFindOutliersInline, uiOutlierClickUndecided and uiOutlierInformationClick
        // open a cli-made sequence and expect '0 will keep'.
        if savesDecisionsOnFinish(config: config) {
            await outlierProcessor.writeOutliersRemoveReasons()
        }

        self.set(state: .finishing)

        
        if config.writeOutlierClassificationValues {
            // THIS MOFO IS SLOW
            self.set(state: .writingOutlierValues)

            Log.d("frame \(self.frameIndex) finish 1")
            // write out the classifier feature data for this data point
            try await outlierProcessor.writeOutlierValuesCSV()
        }

        Log.d("frame \(self.frameIndex) finish 2")
        if !self.writeOutputFiles {
            Log.d("frame \(self.frameIndex) not writing output files")
            self.set(state: .complete)
            if let completion { await completion() }
            return
        }
        
        Log.i("frame \(self.frameIndex) finishing")

        self.set(state: .waitingToLoadImages)
        let fi = self.frameIndex
        let ia = self.imageAccessor
        let image = try await finalMonitor.load() { [weak self] in
            //guard let self else { return }
            await self?.set(state: .loadingImages)
            return await (ia.loadInt(frameIndex: fi,
                                     type: .original,
                                     atSize: .original))
        }

        // a Stop, not a bad file, is why a cancelled task gets no image
        if image == nil { try Task.checkCancellation() }
        guard var image = image
        else { throw "couldn't load original file for finishing" }
        
        image = image.ensure16Bits
        
        /*
        if self.writeOutputFiles {
            self.set(state: .loadingImages1)
            try await imageAccessor.save(
              image, 
              frameIndex: frameIndex,
              as: .original,
              atSize: .preview,
              overwrite: false
            )
            try await imageAccessor.save(
              image,
              frameIndex: frameIndex,
              as: .original,
              atSize: .thumbnail,
              overwrite: false
            )
        }*/

        var horizonMask: HorizonMask? = nil
        var earthAlignedImage: PixelatedImage? = nil

        // the replacement layer itself, saved when the frame was subtracted
        let reference = try await savedOrRebuiltAlignedReference()
        
        if reference == nil, config.horizonDetectionEnabled {
            // only load these if we really need them
            var horizonMaskImage: PixelatedImage? = nil
            if config.usesEarthLayer {
                let result = try await alignmentProcessor.loadOrCreateEarthAlignedImage()
                if let mat = result.warpedFrame {
                    earthAlignedImage = mat.ensure16Bits().flatMap { PixelatedImage(mat: $0) }
                }
                if let mat = result.warpedHorizon {
                    horizonMaskImage = PixelatedImage(mat: mat)
                }
            } else {
                // the frame's own ground
                earthAlignedImage = image
                horizonMaskImage = try await horizonProcessor.loadOrCreateFinalHorizonMask()?.image
            }

            if let horizonMaskImage {
                horizonMask = HorizonMask(horizonMaskImage)
            } else {
                Log.w("frame \(frameIndex) falling back to non-merged horizon mask")
                horizonMask = try await horizonProcessor.loadOrCreateFinalHorizonMask()
            }
        }

        var skyAlignedImage: PixelatedImage? = reference
        if reference == nil {
            let alignmentResult = try await alignmentProcessor.loadOrCreateStarAlignedImage()
            if let starAlignedImage = alignmentResult.warpedFrame {
                skyAlignedImage = starAlignedImage.ensure16Bits().flatMap { PixelatedImage(mat: $0) }
            }
        }

        guard let skyAlignedImage else {
            Log.e("frame \(frameIndex) Cannot selective finish without a successful or failed star alignment image")
            throw "frame \(frameIndex) Cannot selective finish without a successful or failed star alignment image"
        }
        let format = image.imageData

        // read before the removal, so an edit made during it reads as newer than the image
        let decisions = await outputDecisionsEntry(selecting: .remove, config: config)

        switch format {
        case .thirtyTwoBit(_):
            throw "frame \(self.frameIndex) cannot load 32 bit image here now"
                
        case .eightBit(_):
            throw "frame \(self.frameIndex): 8-bit buffer not supported here"
            
        case .sixteenBit(let outputData):
            Log.d("frame \(self.frameIndex) removing airplanes")

            // copy the outputData to a new Buffer
            var newImageBuffer = ImageBuffer<UInt16>(
              pointer: outputData,
              width: image.width,
              height: image.height,
              components: image.componentsPerPixel
            )
            
            try await self.removeAirplanes(
              image: image,
              toData: &newImageBuffer,
              starAlignedImage: skyAlignedImage,
              earthAlignedImage: earthAlignedImage,
              horizonMask: horizonMask
            )

            Log.d("frame \(self.frameIndex) writing output files")
            self.set(state: .writingOutputFile)

            Log.d("frame \(self.frameIndex) updating image")
            
            if var processedImage = newImageBuffer.image {
                // write frame out as processed versions

                if config.imageBitsPerComponent == 8 {
                    Log.d("making output image 8 bits per component")
                    // make sure we save the image as 8 bits per component
                    processedImage = processedImage.ensure8Bits   
                }
                let outputSizes = await self.outputSizes
                Log.d("frame \(self.frameIndex) processed file")
                try await imageAccessor.save(
                  processedImage,
                  frameIndex: frameIndex,
                  as: .selectiveProcessed,
                  atSizes: outputSizes,
                  overwrite: true
                )

                // link to final here
                try await imageAccessor.linkFinals(
                  frameIndex: frameIndex,
                  as: .selectiveProcessed,
                  atSizes: outputSizes
                )
                if let outlierGroups = await outlierProcessor.getOutlierGroups() {
                    Log.d("frame \(self.frameIndex) getting validating image")
                    if let validationImage = await outlierGroups.validationImage() {
                        Log.d("frame \(self.frameIndex) writing validated image")
                        try await imageAccessor.save(
                          validationImage,
                          frameIndex: frameIndex,
                          as: .validation,
                          atSizes: outputSizes,
                          overwrite: false
                        )
                    } else {
                        Log.w("frame \(self.frameIndex) cannot create validation image")
                    }
                }
                Log.d("frame \(self.frameIndex) done writing output files")
            } else {
                throw "frame \(self.frameIndex): unable to make new processed image buffer"
            }
        }
        OutputDecisions(frameIndex: frameIndex, config: config)
          .record(decisions, for: .selectiveProcessed)
        self.set(state: .complete)
        await MemoryMonitor.shared.memoryFreed()
        if let completion { await completion() }

        Log.i("frame \(self.frameIndex) complete")
    }

    public var outputSizes: [ImageDisplaySize] {
        get async {
            var sizes: [ImageDisplaySize] = [.original]
            let config = await configManager.config()
            if config.writeFramePreviewFiles {
                sizes.append(.preview)
            }
            return sizes
        }
    }
    
    public static func == (lhs: FrameAirplaneRemover, rhs: FrameAirplaneRemover) -> Bool {
        return lhs.frameIndex == rhs.frameIndex
    }

    // MARK: - Horizon forwarding

    func setHorizonAccumulator(_ acc: HorizonAccumulator) async {
        await horizonProcessor.setHorizonAccumulator(acc)
    }
    public func accumulateDetectedHorizon(_ mask: HorizonMask) async {
        await horizonProcessor.accumulateDetectedHorizon(mask)
    }
    public func recomputeMergedHorizonIfExists() async throws {
        try await horizonProcessor.recomputeMergedHorizonIfExists()
    }
    public func recomputeMergedHorizon() async throws {
        try await horizonProcessor.recomputeMergedHorizon()
    }
    public func discardMergedHorizon() async {
        await horizonProcessor.discardMergedHorizon()
    }
    internal func loadOrCreateHorizonMask() async throws -> HorizonMask {
        try await horizonProcessor.loadOrCreateHorizonMask()
    }
    internal func loadOrCreateFinalHorizonMask() async throws -> HorizonMask? {
        try await horizonProcessor.loadOrCreateFinalHorizonMask()
    }
    internal func cachedFinalHorizonMaskForTesting() async -> HorizonMask? {
        await horizonProcessor.cachedFinalHorizonMaskForTesting()
    }
    public func loadOrCreateMergedHorizonMask() async throws -> HorizonMask? {
        try await horizonProcessor.loadOrCreateMergedHorizonMask()
    }
    public func createMergedHorizonMask() async throws -> HorizonMask? {
        try await horizonProcessor.createMergedHorizonMask()
    }
    public func loadTunedHorizonParameters() async -> HorizonTunedParameters {
        await horizonProcessor.loadTunedHorizonParameters()
    }
    public func saveTunedHorizonParameters(_ params: HorizonTunedParameters) async throws {
        try await horizonProcessor.saveTunedHorizonParameters(params)
    }
    public func computeCombinedHorizonInBand(
        topBoundaryY: [Int?],
        bottomBoundaryY: [Int?],
        viewWidth: Int,
        viewHeight: Int,
        knownSkyFloorY: [Int?]? = nil,
        knownGroundCeilingY: [Int?]? = nil
    ) async throws -> [Int?] {
        try await horizonProcessor.computeCombinedHorizonInBand(
            topBoundaryY: topBoundaryY,
            bottomBoundaryY: bottomBoundaryY,
            viewWidth: viewWidth,
            viewHeight: viewHeight,
            knownSkyFloorY: knownSkyFloorY,
            knownGroundCeilingY: knownGroundCeilingY
        )
    }
    public func computeRandomWalkerHorizon(
        topBoundaryY:    [Int?],
        bottomBoundaryY: [Int?],
        viewWidth:  Int,
        viewHeight: Int,
        knownSkyFloorY:      [Int?]? = nil,
        knownGroundCeilingY: [Int?]? = nil,
        beta: Double = 90.0
    ) async throws -> [Int?] {
        try await horizonProcessor.computeRandomWalkerHorizon(
            topBoundaryY: topBoundaryY,
            bottomBoundaryY: bottomBoundaryY,
            viewWidth: viewWidth,
            viewHeight: viewHeight,
            knownSkyFloorY: knownSkyFloorY,
            knownGroundCeilingY: knownGroundCeilingY,
            beta: beta
        )
    }
    public func loadExistingHorizonReferenceAsViewY(viewWidth: Int, viewHeight: Int) async throws -> [Int?]? {
        try await horizonProcessor.loadExistingHorizonReferenceAsViewY(viewWidth: viewWidth, viewHeight: viewHeight)
    }
    public func loadBestExistingHorizonAsViewY(viewWidth: Int, viewHeight: Int) async throws -> [Int?]? {
        try await horizonProcessor.loadBestExistingHorizonAsViewY(viewWidth: viewWidth, viewHeight: viewHeight)
    }
    public func loadAutomaticHorizonAsViewY(viewWidth: Int, viewHeight: Int) async -> [Int?]? {
        await horizonProcessor.loadAutomaticHorizonAsViewY(viewWidth: viewWidth, viewHeight: viewHeight)
    }
    public var hasHorizonReference: Bool {
        get async { await horizonProcessor.hasHorizonReference }
    }
    public func loadHorizonThumbnailOverlays(thumbnailWidth: Int, thumbnailHeight: Int) async -> [HorizonThumbnailOverlay] {
        await horizonProcessor.loadHorizonThumbnailOverlays(thumbnailWidth: thumbnailWidth, thumbnailHeight: thumbnailHeight)
    }
    public func saveHorizonReferenceMask(
        paintedYPerColumn: [Int?],
        viewWidth: Int,
        viewHeight: Int,
        interaction: HorizonPaintInteraction? = nil
    ) async throws {
        try await horizonProcessor.saveHorizonReferenceMask(
            paintedYPerColumn: paintedYPerColumn,
            viewWidth: viewWidth,
            viewHeight: viewHeight,
            interaction: interaction
        )
    }
    public func deleteHorizonImages() async {
        await horizonProcessor.deleteHorizonImages()
    }

    // MARK: - Outlier forwarding

    // Computed-property forwarders
    public var userSliceDirname: String { get async { await outlierProcessor.userSliceDirname } }
    public var userSliceFilename: String { get async { await outlierProcessor.userSliceFilename } }
    public var blobBinaryFilename: String { get async { await outlierProcessor.blobBinaryFilename } }
    public var trashBinaryFilename: String { get async { await outlierProcessor.trashBinaryFilename } }
    public var outliersDirname: String { get async { await outlierProcessor.outliersDirname } }

    // Outlier setup / loading / detection
    public func setupOutliers() async throws { try await outlierProcessor.setupOutliers() }
    public func getUserSlices() async -> [BoundingBox] { await outlierProcessor.getUserSlices() }
    public func loadOutliersFromFile() async throws -> OutlierGroups? { try await outlierProcessor.loadOutliersFromFile() }
    public func loadOutliersFromBinaryFile() async throws -> OutlierGroups? { try await outlierProcessor.loadOutliersFromBinaryFile() }
    public func loadOutliers(loadOnly: Bool = false) async throws { try await outlierProcessor.loadOutliers(loadOnly: loadOnly) }
    public func initializeEmptyOutlierGroups() async { await outlierProcessor.initializeEmptyOutlierGroups() }
    public func findOutliers() async throws { try await outlierProcessor.findOutliers() }
    public func findOutliers(within bounds: BoundingBox) async throws { try await outlierProcessor.findOutliers(within: bounds) }
    public func maybeApplyOutlierGroupClassifier() async throws { try await outlierProcessor.maybeApplyOutlierGroupClassifier() }
    public func applyDecisionTreeToAllOutliers(overwrite: Bool = true, keepingUserDecisions: Bool = false, minimumSize: Int? = nil) async {
        await outlierProcessor.applyDecisionTreeToAllOutliers(overwrite: overwrite, keepingUserDecisions: keepingUserDecisions, minimumSize: minimumSize)
    }
    public func applyDecisionTreeToAutoSelectedOutliers(includingTrash: Bool, overwrite: Bool = false, minimumSize: Int? = nil) async throws {
        try await outlierProcessor.applyDecisionTreeToAutoSelectedOutliers(includingTrash: includingTrash, overwrite: overwrite, minimumSize: minimumSize)
    }
    public func clearOutlierGroupValueCaches(includingTrash: Bool) async {
        await outlierProcessor.clearOutlierGroupValueCaches(includingTrash: includingTrash)
    }

    // Outlier-group queries (getOutlierGroups already declared above)
    public func outlierGroupList() async -> [OutlierGroup]? { await outlierProcessor.outlierGroupList() }
    public func outlierGroupTrashList() async -> [OutlierGroup]? { await outlierProcessor.outlierGroupTrashList() }
    public func outlierGroup(named outlierName: UInt16) async -> OutlierGroup? { await outlierProcessor.outlierGroup(named: outlierName) }
    /// See `FrameOutlierProcessor.outlierGroupLoading(named:)`.
    public func outlierGroupLoading(named outlierName: UInt16) async -> OutlierGroup? { await outlierProcessor.outlierGroupLoading(named: outlierName) }
    public func foreachOutlierGroup(includingTrash: Bool, _ closure: @Sendable (OutlierGroup, Bool) async -> Bool) async -> Bool {
        await outlierProcessor.foreachOutlierGroup(includingTrash: includingTrash, closure)
    }
    public func foreachOutlierGroupMulti(includingTrash: Bool, _ closure: @Sendable @escaping (OutlierGroup, Bool) async -> Bool) async -> Bool {
        await outlierProcessor.foreachOutlierGroupMulti(includingTrash: includingTrash, closure)
    }
    public func foreachOutlierGroupMulti(between startLocation: CGPoint, and endLocation: CGPoint, includingTrash: Bool, _ closure: @Sendable @escaping (OutlierGroup, Bool) async -> Bool) async -> Bool {
        await outlierProcessor.foreachOutlierGroupMulti(between: startLocation, and: endLocation, includingTrash: includingTrash, closure)
    }

    // User-selection methods
    public func userSelectAllOutliers(toShouldRemove shouldRemove: Bool, includingTrash: Bool) async throws -> Bool {
        try await outlierProcessor.userSelectAllOutliers(toShouldRemove: shouldRemove, includingTrash: includingTrash)
    }
    public func userSelectUndecidedOutliers(toShouldRemove shouldRemove: Bool, includingTrash: Bool) async throws -> Bool {
        try await outlierProcessor.userSelectUndecidedOutliers(toShouldRemove: shouldRemove, includingTrash: includingTrash)
    }
    public func userSelectAllOutliers(toShouldRemove shouldRemove: Bool, overlapping group: OutlierGroup) async -> Bool {
        await outlierProcessor.userSelectAllOutliers(toShouldRemove: shouldRemove, overlapping: group)
    }
    @discardableResult
    public func userSelectAllOutliers(toShouldRemove shouldRemove: Bool, between startLocation: CGPoint, and endLocation: CGPoint, includingTrash: Bool) async throws -> Bool {
        try await outlierProcessor.userSelectAllOutliers(toShouldRemove: shouldRemove, between: startLocation, and: endLocation, includingTrash: includingTrash)
    }

    // Manipulation
    public func applyRazor(in boundingBox: BoundingBox, includingTrash: Bool) async throws {
        try await outlierProcessor.applyRazor(in: boundingBox, includingTrash: includingTrash)
    }
    public func promoteDust(in boundingBox: BoundingBox) async throws -> [OutlierGroup] {
        try await outlierProcessor.promoteDust(in: boundingBox)
    }
    public func deleteOutliers() async throws { try await outlierProcessor.deleteOutliers() }
    public func deleteOutliers(in boundingBox: BoundingBox) async throws {
        try await outlierProcessor.deleteOutliers(in: boundingBox)
    }
    public func saveImages(for blobs: [Blob], as frameImageType: FrameViewMode) async throws {
        try await outlierProcessor.saveImages(for: blobs, as: frameImageType)
    }

    // File output
    public func writeOutlierValuesCSV() async throws { try await outlierProcessor.writeOutlierValuesCSV() }
    public func writeOutliersRemoveReasons() async { await outlierProcessor.writeOutliersRemoveReasons() }
    public func saveOutliersRemoveReasons() async throws { try await outlierProcessor.saveOutliersRemoveReasons() }

    // MARK: - Alignment forwarding
    // All callers use `await` (actor isolation), so adding async here is a no-op for them.

    public func skyKeyPointCount() async -> Int { await alignmentProcessor.skyKeyPointCount() }
    public func earthKeyPointCount() async -> Int { await alignmentProcessor.earthKeyPointCount() }
    public var numberOfAlignedFrames: Int {
        get async { await alignmentProcessor.numberOfAlignedFrames }
    }

    public func setNumberOfStaticNeighborFrames(with config: Config? = nil) async {
        await alignmentProcessor.setNumberOfStaticNeighborFrames(with: config)
    }
    public func setNumberOfAlignedFrames(with config: Config? = nil) async {
        await alignmentProcessor.setNumberOfAlignedFrames(with: config)
    }
    public func getHorizonMergeIndices() async -> [Int] {
        await alignmentProcessor.getHorizonMergeIndices()
    }
    public func getAlignmentFrameIndices() async -> [Int] {
        await alignmentProcessor.getAlignmentFrameIndices()
    }
    public func getStaticNeighborFrames() async -> [Int] {
        await alignmentProcessor.getStaticNeighborFrames()
    }
    public func getStaticNeighborFilenames() async -> [String] {
        await alignmentProcessor.getStaticNeighborFilenames()
    }
    public func set(neighborStarHomography: HomographyResultsCodable) async {
        await alignmentProcessor.set(neighborStarHomography: neighborStarHomography)
    }
    public func set(neighborEarthHomography: HomographyResultsCodable) async {
        await alignmentProcessor.set(neighborEarthHomography: neighborEarthHomography)
    }
    func adopt(_ results: HomographyResultsCodable,
               type: HomographyDatabase.HomographyType) async
    {
        await alignmentProcessor.adopt(results, type: type)
    }
    func notifyObserver(of results: HomographyResultsCodable,
                        type: HomographyDatabase.HomographyType) async
    {
        await alignmentProcessor.notifyObserver(of: results, type: type)
    }
    public func getNeighborStarHomography() async -> HomographyResultsCodable? {
        await alignmentProcessor.getNeighborStarHomography()
    }
    public func getNeighborEarthHomography() async -> HomographyResultsCodable? {
        await alignmentProcessor.getNeighborEarthHomography()
    }
    func getStarFit() async -> StarFitGrid? {
        await alignmentProcessor.starFit
    }

    func clearDetectionFailures() async {
        await alignmentProcessor.clearDetectionFailures()
    }

    func detectionAttempts() async -> Int {
        await alignmentProcessor.detectionAttempts
    }

    internal func loadOrCreateHomography(of type: FrameViewMode) async throws -> HomographyResultsCodable? {
        try await alignmentProcessor.loadOrCreateHomography(of: type)
    }
    func refitEarthHomography(groundFocalLength: Double) async {
        await alignmentProcessor.refitEarthHomography(groundFocalLength: groundFocalLength)
    }
    public func loadOrCreateEarthFeatures() async throws -> OCVFeatureSet? {
        try await alignmentProcessor.loadOrCreateEarthFeatures()
    }
    public func loadOrCreateStarFeatures() async throws -> OCVFeatureSet? {
        try await alignmentProcessor.loadOrCreateStarFeatures()
    }
    func loadOrCreateOCVFeatures(of type: FrameViewMode) async throws -> OCVFeatureSet? {
        try await alignmentProcessor.loadOrCreateOCVFeatures(of: type)
    }
    public func removeNeighborStarHomography() async throws {
        try await alignmentProcessor.removeNeighborStarHomography()
    }
    public func readStarNeighborHomographyForThisFrame() async -> HomographyResultsCodable? {
        await alignmentProcessor.readStarNeighborHomographyForThisFrame()
    }
    public func readEarthNeighborHomographyForThisFrame() async -> HomographyResultsCodable? {
        await alignmentProcessor.readEarthNeighborHomographyForThisFrame()
    }
    public func removeNumberOfAlignedImagesForThisFrameFile() async throws {
        try await alignmentProcessor.removeNumberOfAlignedImagesForThisFrameFile()
    }

    // Mark - Removal

    // this is the inverse of removeAirplanes, used by .automatic(true): the auto image
    // has every outlier removed already, and this puts the original pixels back over the
    // groups decided keep (meteors and the like), leaving the ones decided remove removed.
    // Restoring the remove groups instead put every airplane back.
    //
    // `image` and `data` must be the 16-bit auto image; the original may be any depth.
    internal func replaceAirplanes(
      image: PixelatedImage,
      toData data: inout ImageBuffer<UInt16>,
      originalImage: PixelatedImage
    ) async throws {

        // readPixel only reads 16-bit images; an 8-bit original (any JPEG sequence) trapped here
        let originalImage = originalImage.ensure16Bits

        let (shouldRemove, alphaLevels, alphaYAxis) = try await computeRemovalMask(selecting: .keep)

        if shouldRemove {
            self.set(state: .assemblingProcessedFrame)
            try await blend(alphaLevels, rows: alphaYAxis, toData: data,
                            image: image, with: originalImage)
        } else {
            Log.i("frame \(frameIndex) NOT removing bad pixels")
        }
    }
    
    /*
     Logic about removing undesired elements from the image.

     Removing is done with data from a neighboring, aligned frame.

     Pixels to be removed come from validated outlier groups,
     that logic is elsewhere.
     */

    // actually remove outlier groups that have been selected as airplane tracks
    internal func removeAirplanes(
      image: PixelatedImage,
      toData data: inout ImageBuffer<UInt16>,
      starAlignedImage: PixelatedImage,
      earthAlignedImage: PixelatedImage?,
      horizonMask: HorizonMask?
    ) async throws {
        Log.i("frame \(frameIndex) removing airplane outlier groups")

        if let earthAlignedImage,
           let horizonMask
        {
            guard(starAlignedImage.width == earthAlignedImage.width && 
                  horizonMask.image.width == earthAlignedImage.width &&
                  starAlignedImage.height == earthAlignedImage.height &&
                  horizonMask.image.height == earthAlignedImage.height)
            else {
                await StarWarnings.shared.post(
                  .frameFinishFailed(frameIndex: frameIndex,
                                     reason: "the aligned images and horizon mask differ in size, so no airplanes were removed"))
                Log.e("cannot remove airplanes with starAlignedImage.width \(starAlignedImage.width) earthAlignedImage.width \(earthAlignedImage.width) horizonMask.image.width \(horizonMask.image.width) starAlignedImage.height \(starAlignedImage.height) earthAlignedImage.height \(earthAlignedImage.height) horizonMask.image.height \(horizonMask.image.height)")
                return
            }
        }

        // remove every outlier in the list with pixels from the adjecent frames
        let outlierGroups = try await requireOutlierGroups()

        guard await outlierGroups.getMembers().count > 0 else {
            Log.v("no outliers, not removing")
            return
        }


        let (shouldRemove, alphaLevels, alphaYAxis) = try await computeRemovalMask()

        if shouldRemove {
            Log.i("frame \(frameIndex) removing bad pixels")
            self.set(state: .assemblingProcessedFrame)

            // One replacement layer for the whole frame: the same feathered,
            // star-aligned sky/ground split the composite and the detection
            // reference use.  Built only now, so a frame with nothing to remove pays nothing.
            let replacement: PixelatedImage
            if let earthAlignedImage, let horizonMask {
                replacement = try await removalReplacementLayer(
                  starAligned: starAlignedImage,
                  earthAligned: earthAlignedImage,
                  horizon: horizonMask.image)
            } else {
                replacement = starAlignedImage
            }
            
            // then actually remove each non zero alpha pixel,
            // replacing it with one calculated from other frames
            try await blend(alphaLevels, rows: alphaYAxis, toData: data,
                            image: image, with: replacement)
        } else {
            Log.i("frame \(frameIndex) NOT removing bad pixels")
        }
    }

    /// Which decided outlier groups `computeRemovalMask` covers.  Undecided groups are in neither.
    internal enum RemovalMaskSelection {
        case remove   // groups decided remove: painted over with neighbour pixels (selective)
        case keep     // groups decided keep: restored from the original (.automatic(true))

        func covers(_ reason: RemoveReason) -> Bool {
            switch self {
            case .remove: reason.willRemove
            case .keep: !reason.willRemove
            }
        }
    }

    internal func computeRemovalMask(
      selecting selection: RemovalMaskSelection = .remove
    ) async throws -> (Bool, RemovalAlphaLevels, [UInt8]) {
        self.set(state: .creatingRemovalMask)

        // remove every outlier in the list with pixels from the adjecent frames
        guard let outlierGroups = await outlierProcessor.getOutlierGroups() else {
            // released since the caller looked: an image made without them is not the one asked for
            throw "frame \(frameIndex) cannot remove pixels without outlier groups"
        }
        
        // first go through the outlier groups and determine what alpha
        // level to apply to each pixel in this frame.
        // alpha zero means no removing, keep original pixel
        // alpha one means overwrite original pixel entierly with data from other frame

        let config = await configManager.config()

        // the alpha mask that we will convolve across all removable pixels
        let border = config.appliedPaintBorder(width: self.width, height: self.height)
        let removeMask = RemoveMask(innerWallSize: border.innerWall, radius: border.radius)
        
        // only remove when we have found at least one positive outlier group.  The actor only
        // snapshots which pixels those are; the mask is laid over them in `NativeWork`.
        var selected: [Set<SortablePixel>] = []
        for (_, group) in await outlierGroups.getMembers() {
            if let reason = await group.shouldRemove(),
               selection.covers(reason)
            {
                //Log.d("frame \(frameIndex) removing over group \(group) for reason \(reason)")
                selected.append(group.pixelSet)
            }
        }
        let shouldRemove = !selected.isEmpty

        let pixelSets = selected
        let width = self.width
        let height = self.height
        let (alphaLevels, alphaYAxis) = try await NativeWork.runUnlessCancelled {
            RemovalKernel.buildMask(pixelSets: pixelSets, mask: removeMask,
                                    width: width, height: height)
        }

        if config.writeOutlierGroupFiles { // XXX this config value is very much overloaded
            var removeMaskImageData = ImageBuffer<UInt8>(width: width, height: height)

            for y in 0 ..< height {
                if alphaYAxis[y] == 0 { continue }
                for x in 0 ..< width {
                    let index = y*width+x
                    let alpha = alphaLevels[index]
                    if alpha > 0 {
                        var value = Int(alpha*Double(0xFF))
                        if value > 0xFF { value = 0xFF }
                        removeMaskImageData[index] = UInt8(value)
                    }
                }
            }

            if let removeMaskImage = removeMaskImageData.image {
                try await imageAccessor.save(
                  removeMaskImage,
                  frameIndex: frameIndex,
                  as: .removeMask,
                  atSizes: await self.outputSizes,
                  overwrite: true
                )
            } else {
                Log.w("unable to create remove mask image from data")
            }
        }

        if shouldRemove {
            return (shouldRemove, alphaLevels, alphaYAxis)
        } else {
            return (shouldRemove, RemovalAlphaLevels(), [])
        }
    }
    
    /// The layer removed pixels are painted from: star-aligned sky, earth-aligned
    /// ground, blended across `horizonFeatherPixels` on the star-aligned horizon mask.
    internal func removalReplacementLayer(
      starAligned: PixelatedImage,
      earthAligned: PixelatedImage,
      horizon: PixelatedImage
    ) async throws -> PixelatedImage {
        let skyMask = await alignmentProcessor.starAlignedHorizonMask(from: horizon)
        let feathered = try await NativeWork.runUnlessCancelled {
            skyMask.raiseMaskBy(Self.horizonFeatherPixels)
        }
        if let feathered,
           let blended = try await NativeWork.runUnlessCancelled({
               try? starAligned.blend(mask: feathered, with: earthAligned)
           })
        {
            return blended
        }
        Log.w("frame \(frameIndex) could not feather the removal horizon, " +
              "falling back to the hard mask edge")
        return try starAligned.apply(mask: skyMask, with: earthAligned)
    }

    /// `RemovalKernel.blend` off the actor.  `data` shares its storage with the caller's buffer.
    private func blend(_ levels: RemovalAlphaLevels,
                       rows: [UInt8],
                       toData data: ImageBuffer<UInt16>,
                       image: PixelatedImage,
                       with source: PixelatedImage) async throws
    {
        let width = self.width
        let height = self.height
        let components = self.componentsPerPixel
        try await NativeWork.run {
            try RemovalKernel.blend(levels: levels, rows: rows, width: width, height: height,
                                    image: image, source: source, components: components,
                                    data: data)
        }
    }


    // Mark - Auto Mode Logic

    /*
     here 'auto processed' means no user interaction at all,
     and no outlier detection, and no subtraction image.
     
     the output image will be a combination of the star and earth aligned
     images, masked with the horizon mask.

     If the sky contains little to no clouds, this approach can work, and gets
     rid of even the small distant satellites that move slowly through the sky.
     */
    func createAutoProcessedImage() async throws -> PixelatedImage? {
        Log.i("frame \(frameIndex) creating auto processed image")

        // Gate on memory — this method loads star-aligned (and possibly earth-aligned)
        // plus the original image, so estimate ~2 full images worth
        let estimatedBytes = MemoryMonitor.estimatedImageBytes(
            width: width,
            height: height,
            componentsPerPixel: componentsPerPixel
        ) * 2
        await MemoryMonitor.shared.waitForMemory(needed: estimatedBytes)

        // The star and earth builds below merge the same neighbours; decode each once.
        let decodePin = await alignmentProcessor.pinNeighborDecodes()
        defer { decodePin.release() }

        let result = try await alignmentProcessor.loadOrCreateStarAlignedImage()
        let starAlignedImage = result.warpedFrame

        Log.i("frame \(frameIndex) got result \(result) for star aligned image")

        let config = await configManager.config()
        
        var skyImage: PixelatedImage? = nil
        if let starAlignedImage {
            skyImage = PixelatedImage(mat: starAlignedImage)
        }
        if skyImage == nil {
            // if we don't have a successful sky alignment image,
            // the original looks best for auto processed,
            // load that here
            skyImage = try await imageAccessor.load(
              frameIndex: frameIndex,
              type: .original,
              atSize: .original)
        }

        guard let skyImage else {
            let msg = "frame \(frameIndex) cannot create auto processed image without a star aligned image or an original image"
            Log.e(msg)
            throw msg
        }
        
        if config.horizonDetectionEnabled {
            // with horizon detection, we need to mask the star and earth images

            var earthImage: PixelatedImage? = nil
            var horizonMask: PixelatedImage? = nil
            // The star aligned mask and its feathered form, made ahead of the earth merge when
            // that is told which rows to merge; the blend below reuses them when its mask is the
            // same final horizon mask they were made from.
            var precomputedMasks: (starAligned: PixelatedImage, feathered: PixelatedImage?)? = nil
            // whether they were made from the merged horizon mask, which the static camera's earth
            // merge hands back as its own (and the moving camera's does not)
            var precomputedFromMergedMask = false

            if config.usesEarthLayer {
                // The blend below takes the earth only where the feathered mask is below 255 — at
                // 255 the earth pixel is multiplied by zero and the sky one is copied whole — so
                // the earth merge is wanted from the first row that holds such a value to the
                // bottom, and no higher.  Both masks need only the horizons and the homographies,
                // not the earth merge, so they are made first.  Config.bandLimitedEarthMerge.
                //
                // The mask the composite blends with is the final horizon mask for the moving
                // camera's earth merge, which hands none back, and the merged horizon mask for the
                // static camera's, which hands that back as its own; both exist before the merge.
                var earthRows: Range<Int>? = nil
                let bandFromMergedMask = !config.tripodHeadWasMoving
                let bandMask: PixelatedImage?
                if config.bandLimitedEarthMerge {
                    bandMask = bandFromMergedMask
                      ? try await self.loadOrCreateMergedHorizonMask()?.image
                      : try await horizonProcessor.loadOrCreateFinalHorizonMask()?.image
                } else {
                    bandMask = nil
                }
                if let finalMask = bandMask {
                    let starAlignedMask =
                      await alignmentProcessor.starAlignedHorizonMask(from: finalMask)
                    let featherInput = starAlignedMask
                    let feathered = try await NativeWork.runUnlessCancelled {
                        featherInput.raiseMaskBy(Self.horizonFeatherPixels)
                    }
                    precomputedMasks = (starAlignedMask, feathered)
                    precomputedFromMergedMask = bandFromMergedMask
                    if let feathered {
                        let firstRow = try await NativeWork.runUnlessCancelled {
                            ImageAligner.firstRow(of: feathered.mat, below: 255)
                        }
                        if firstRow > 0 {
                            // a mask with no row below 255 needs no earth at all; one row keeps
                            // the merge's range non-empty
                            earthRows = min(firstRow, height - 1)..<height
                            Log.d("frame \(frameIndex) merges earth rows \(earthRows!) of \(height)")
                        }
                    }
                }
                let alignmentResult = try await alignmentProcessor.loadOrCreateEarthAlignedImage(rows: earthRows)

                // XXX add check to see if the alignment was good, and if so, save it
                // if not, return early
                
                // XXX validate this alignment result, it might be erroneous
                // if it's bad, use the original frame and horizon mask instead

                let earthAlignedImage = alignmentResult.warpedFrame
                // The masks made ahead belong to the mask the rows were chosen for: the merged one if
                // the merge hands a horizon back (the static camera's), the final one if it does not.
                // Any other pairing — the static merge failing and the original frame standing in,
                // say — and the blend makes its own.
                if (alignmentResult.warpedHorizon != nil) != precomputedFromMergedMask {
                    precomputedMasks = nil
                }
                if let mat = alignmentResult.warpedHorizon {
                    horizonMask = PixelatedImage(mat: mat)
                } else {
                    horizonMask = try await horizonProcessor.loadOrCreateFinalHorizonMask()?.image
                }
                
                if let earthAlignedImage {
                    earthImage = PixelatedImage(mat: earthAlignedImage)
                }
            } else {
                // a moving camera without earth alignment

                // use original image for the earth
                earthImage = try await imageAccessor.load(
                  frameIndex: frameIndex,
                  type: .original,
                  atSize: .original)

                horizonMask = try await horizonProcessor.loadOrCreateFinalHorizonMask()?.image
            }
            
            if let earthImage {
                if horizonMask == nil {
                    // fallback to the non-merged one, which is better than nothing
                    Log.w("frame \(frameIndex) falling back to non-merged horizon mask")
                    horizonMask = try await horizonProcessor.loadOrCreateFinalHorizonMask()?.image
                }
                if let horizonMask {
                    // The star-aligned image's sky is smaller than the mask says:
                    // wherever the merge's warps could land neighbour ground above
                    // this frame's horizon, these pixels have to come from the earth
                    // image instead.  Computed from the same homographies the merge
                    // used — see StarAlignedHorizonMask.
                    let starAlignedMask: PixelatedImage
                    if let precomputedMasks {
                        starAlignedMask = precomputedMasks.starAligned
                    } else {
                        starAlignedMask =
                          await alignmentProcessor.starAlignedHorizonMask(from: horizonMask)
                    }
                    // Feathered rather than switched: the two layers are medians
                    // over different time windows, and at twilight that is a
                    // measured ~5% brightness step which a hard boundary draws as
                    // a second horizon.  The ramp climbs into sky both layers
                    // agree is clean, so blending there can introduce nothing.
                    let featheredMask: PixelatedImage?
                    if let precomputedMasks {
                        featheredMask = precomputedMasks.feathered
                    } else {
                        let featherMask = starAlignedMask
                        featheredMask = try await NativeWork.runUnlessCancelled {
                            featherMask.raiseMaskBy(Self.horizonFeatherPixels)
                        }
                    }
                    // The blend is a full-frame pixel loop: native thread, CPU gate.
                    let blendBase = skyImage
                    if let feathered = featheredMask,
                       let blended = try await NativeWork.runUnlessCancelled({
                           try? blendBase.blend(mask: feathered, with: earthImage)
                       })
                    {
                        return blended
                    }
                    Log.w("frame \(frameIndex) could not feather the horizon " +
                          "composite, falling back to the hard mask edge")
                    return try skyImage.apply(
                      mask: starAlignedMask,
                      with: earthImage
                    )
                } else {
                    Log.w("frame \(frameIndex) cannot load or create final horizon mask")
                    return skyImage
                }
            } else {
                // no earth aligned image, fall back to sky

                // XXX check here to see if there was a horizon mask,
                // and if so, apply it with the original image for earth
                
                return skyImage
            }
        } else {
            // without horizon detection, just return the star aligned image
            return skyImage
        }
    }

    public var usesOutliers: Bool {
        get async {
            await self.cleanMethod.usesOutliers
        }
    }

    public var cleanMethod: CleanMethod {
        get async {
            let config = await configManager.config()
            if let override = config.pixelReplacementOverrides[self.frameIndex] {
                return override
            } else {
                return config.cleanMethod
            }
        }
    }

    /// A user's change of this frame's clean method alone, the rule of both clients: a frame at rest has the image of the new method
    /// made its final at once; one a run is working on, or has not reached, only records the override and is left to the run, which
    /// reads it when it gets there.  Returns what `set(cleanMethod:process:update:)` does.  A caller that releases outlier groups holds
    /// off while this runs, since a render may need them.
    @discardableResult
    public func changeCleanMethod(to cleanMethod: CleanMethod) async -> Bool {
        let atRest = [.complete, .userModified, .outlierProcessingComplete].contains(processingState())
        return await set(cleanMethod: cleanMethod, process: atRest)
    }

    /// Returns true when the frame's final image is now the one `cleanMethod` makes, so the caller
    /// has a new final to announce.  False with `process: false`, or when it failed (which warns).
    @discardableResult
    public func set(
      cleanMethod: CleanMethod,
      process: Bool = true,
      update: Bool = true
    ) async -> Bool {

        if update {
            let frameIndex = self.frameIndex
            await MainActor.run {
                configManager.setPixelReplacementOverride(cleanMethod, forFrame: frameIndex)
            }
        }
        await observer?.set(cleanMethod: cleanMethod)

        // This used to stop here unless `observer?.cleanMethod == cleanMethod`.  The gui sets its
        // observer's method before calling, so that was always true for it, and a frame with no
        // observer (every frame the daemon holds) never got its new final linked.  Neither the
        // config nor the observer can say what the method was before this call (the gui writes
        // the override first), so asking again costs one hard link and is the same for both.
        if !process { return false }

        // after setting the clean mode on a frame, we need to
        // 1. check to see if there is a processed type for this method, made from the current decisions
        // 2. create one if not
        // 3. link to the final image

        let outputSizes = await self.outputSizes

        do {
            switch cleanMethod {
            case .automatic(let usesOutliers):
                let type: FrameViewMode = usesOutliers ? .autoSelectiveProcessed : .autoProcessed
                guard let filename = imageAccessor.nameForImage(frameIndex: frameIndex,
                                                                ofType: type,
                                                                atSize: .original)
                else { throw "frame \(frameIndex) has no filename for \(type)" }

                let exists = FileManager.default.fileExists(atPath: filename)
                let outdated = exists ? await processedImageIsOutdated(for: cleanMethod) : false
                if exists, !outdated {
                    try await imageAccessor.linkFinals(frameIndex: frameIndex,
                                                       as: type,
                                                       atSizes: outputSizes)
                } else {
                    // no file exists, or it was made from other decisions
                    try await renderAutoWithReservation(preserving: usesOutliers,
                                                        refreshing: outdated)
                }
            case .dirty:
                // finishDirty links the cached processed image when it is on disk, and makes it
                // when it is not
                try await self.finishDirty()
            case .selective:
                guard let filename = imageAccessor.nameForImage(
                        frameIndex: frameIndex,
                        ofType: .selectiveProcessed,
                        atSize: .original
                      )
                else { throw "frame \(frameIndex) has no filename for selectiveProcessed" }

                let exists = FileManager.default.fileExists(atPath: filename)
                let outdated = exists ? await processedImageIsOutdated(for: cleanMethod) : false
                if exists, !outdated {
                    try await imageAccessor.linkFinals(
                      frameIndex: frameIndex,
                      as: .selectiveProcessed,
                      atSizes: outputSizes
                    )
                } else {
                    // no file exists, or it was made from other decisions

                    try await self.loadOutliers()

                    self.set(state: .secondClassification)

                    // 3. classify outliers.  A refresh of an outdated image only fills in the
                    // groups that have no decision yet.
                    await self.applyDecisionTreeToAllOutliers(overwrite: !outdated,
                                                              keepingUserDecisions: true)

                    try await self.finishSelective()

                    await self.updateCombineSubjects()
                }
            }
            return true
        } catch {
            Log.e("error frame \(frameIndex): \(error)")
            // Not complete, so a run processes it again, and at rest, so switching again does too.
            self.set(state: .outlierProcessingComplete)
            if !(error is CancellationError) {
                await StarWarnings.shared.post(
                  .frameFinishFailed(frameIndex: frameIndex, reason: "\(error)"))
            }
            return false
        }
    }

    /// Whether the processed image `cleanMethod` left on disk no longer matches this frame's
    /// decisions.  An edit not saved yet is not on disk to compare with, so it counts as a change.
    private func processedImageIsOutdated(for cleanMethod: CleanMethod) async -> Bool {
        guard cleanMethod.usesOutliers else { return false }
        if hasUnsavedEdits() { return true }
        let config = await configManager.config()
        return OutputDecisions(frameIndex: frameIndex, config: config)
          .isStale(cleanMethod: cleanMethod)
    }

    /// An automatic-with-preservation render of a frame that may have no groups in memory: without
    /// them there is nothing to put back.  Keeps the user's own Keep/Remove, as the merge does.
    /// `refreshing` an outdated image also keeps the classifier's earlier decisions.
    private func finishAutoPreserving(refreshing: Bool) async throws {
        try await loadOutliers()
        // the classifier's features also read the neighbours' groups
        try await loadOutliersForMerge()
        set(state: .secondClassification)
        await applyDecisionTreeToAllOutliers(overwrite: !refreshing, keepingUserDecisions: true)
        try await finishAuto(useOutliers: true)
        await updateCombineSubjects()
    }

    /// Where `set(cleanMethod:)` books its renders.  Tests use a private monitor.
    private var memoryMonitor: MemoryMonitor = .shared

    func setMemoryMonitor(_ monitor: MemoryMonitor) { memoryMonitor = monitor }

    /// A render outside the frame graph, charged to the memory gate as `FrameSaveQueue.saveNow`
    /// charges its own.
    private func renderAutoWithReservation(preserving: Bool, refreshing: Bool) async throws {
        await setNumberOfAlignedFrames()
        let config = await configManager.config()
        let monitor = memoryMonitor
        let reservation = config.workingFrameBytes *
          UInt64(config.effectiveMergeMemoryMultiplier(
                   alignedNeighbours: await numberOfAlignedFrames,
                   staticNeighbours: await getStaticNeighborFrames().count))
        try await monitor.reserveOrCancel(bytes: reservation)
        do {
            if preserving {
                try await finishAutoPreserving(refreshing: refreshing)
            } else {
                try await finishAuto(useOutliers: false)
            }
        } catch {
            await monitor.release(bytes: reservation)
            throw error
        }
        await monitor.release(bytes: reservation)
    }
    
    // used by PixelReplacementMode.automatic
    public func finishAuto(
      useOutliers: Bool
    ) async throws {

        // nothing to restore from: fail before anything is written
        if useOutliers,
           await outlierProcessor.getOutlierGroups() == nil
        {
            throw "frame \(frameIndex) cannot preserve anything without outlier groups"
        }

        var autoProcessedImage: PixelatedImage? = nil

        let autoAlreadyDone = imageAccessor.imageExists(
          frameIndex: frameIndex,
          ofType: .autoProcessed,
          atSize: .original
        )
        
        if !useOutliers,
           autoAlreadyDone
        {
            Log.i("frame \(frameIndex) auto already done")
            try await imageAccessor.linkFinals(
              frameIndex: frameIndex,
              as: .autoProcessed,
              atSizes: outputSizes
            )
            // The frame is as finished as the branch below leaves it.  Without this it
            // stayed where `MergeOp` found it, so the gui never counted it complete: Render
            // Video stayed disabled and every Process Frames linked it again.
            self.set(state: .complete)
            return
        }

        if useOutliers,
           autoAlreadyDone
        {
            autoProcessedImage = try await imageAccessor.load(
              frameIndex: frameIndex,
              type: .autoProcessed,
              atSize: .original
            )
        }

        // the automatic image of an outlier method is the reference the frame was subtracted against
        if autoProcessedImage == nil, useOutliers {
            autoProcessedImage = try await savedOrRebuiltAlignedReference()
        }

        if autoProcessedImage == nil {
            autoProcessedImage = try await createAutoProcessedImage()
        }
        
        guard let autoProcessedImage
        else {
            Log.e("frame \(frameIndex) unable to load or create auto processed image")
            throw "frame \(frameIndex) unable to load or create auto processed image"
        }

        if useOutliers {
            // if using outliers, 
            let originalImage =
              try await imageAccessor.load(
                frameIndex: frameIndex,
                type: .original,
                atSize: .original
              )
            guard let originalImage else {
                Log.e("cannot finish without original image")
                throw "cannot finish without original image"
            }

            mkdir(await outlierProcessor.outliersDirname)
            
            let config = await configManager.config()
            if savesDecisionsOnFinish(config: config) {
                await outlierProcessor.writeOutliersRemoveReasons()
            }

            self.set(state: .finishing)

            
            if config.writeOutlierClassificationValues {
                // THIS MOFO IS SLOW
                self.set(state: .writingOutlierValues)

                Log.d("frame \(self.frameIndex) finish 1")
                // write out the classifier feature data for this data point
                try await outlierProcessor.writeOutlierValuesCSV()
            }

            Log.d("frame \(self.frameIndex) finish 2")
            if !self.writeOutputFiles {
                Log.d("frame \(self.frameIndex) not writing output files")
                self.set(state: .complete)
                if let completion { await completion() }
                return
            }
            
            Log.i("frame \(self.frameIndex) finishing")

            // held in a local so the converted image (and the buffer `outputData` points into)
            // outlives the copy below; the auto image of an 8-bit sequence is itself 8-bit
            let autoImage16 = autoProcessedImage.ensure16Bits
            let format = autoImage16.imageData

            // read before the replacement, as finishSelective does
            let decisions = await outputDecisionsEntry(selecting: .keep, config: config)

            switch format {
            case .thirtyTwoBit(_):
                throw "frame \(self.frameIndex) cannot load 32 bit image here now"

            case .eightBit(_):
                throw "frame \(self.frameIndex): 8-bit buffer not supported here"
            case .sixteenBit(let outputData):
                Log.d("frame \(self.frameIndex) replacing airplanes")

                // copy the outputData to a new Buffer
                var newImageBuffer = ImageBuffer<UInt16>(
                  pointer: outputData,
                  width: autoImage16.width,
                  height: autoImage16.height,
                  components: autoImage16.componentsPerPixel
                )

                try await self.replaceAirplanes(
                  image: autoImage16,
                  toData: &newImageBuffer,
                  originalImage: originalImage
                )

                if var processedImage = newImageBuffer.image {
                    if config.imageBitsPerComponent == 8 {
                        // as finishSelective does: an 8-bit sequence is written back out at 8 bits
                        processedImage = processedImage.ensure8Bits
                    }
                    // write frame out as processed versions
                    Log.d("frame \(self.frameIndex) processed file")
                    try await imageAccessor.save(
                      processedImage,
                      frameIndex: frameIndex,
                      as: .autoSelectiveProcessed,
                      atSizes: outputSizes,
                      overwrite: true
                    )

                    // link to final here
                    try await imageAccessor.linkFinals(
                      frameIndex: frameIndex,
                      as: .autoSelectiveProcessed,
                      atSizes: outputSizes
                    )
                    if let outlierGroups = await outlierProcessor.getOutlierGroups() {
                        Log.d("frame \(self.frameIndex) getting validating image")
                        if let validationImage = await outlierGroups.validationImage() {
                            Log.d("frame \(self.frameIndex) writing validated image")
                            try await imageAccessor.save(
                              validationImage,
                              frameIndex: frameIndex,
                              as: .validation,
                              atSizes: outputSizes,
                              overwrite: false
                            )
                        } else {
                            Log.w("frame \(self.frameIndex) cannot create validation image")
                        }
                    }
                    Log.d("frame \(self.frameIndex) done writing output files")
                } else {
                    throw "frame \(self.frameIndex): unable to make new processed image buffer"
                }
            }
            OutputDecisions(frameIndex: frameIndex, config: config)
              .record(decisions, for: .autoSelectiveProcessed)

            // As finishSelective ends: the frame is finished.  This branch used to stop at the last state it had set
            // (.creatingRemovalMask) with the final image written, so an auto selective run left every frame short of
            // .complete: the desktop read 0/N complete and the gui's progress line never read N/N (L5), while a
            // frame reopened from disk, whose state comes from its final image existing, was complete.
            self.set(state: .complete)
            await MemoryMonitor.shared.memoryFreed()
            if let completion { await completion() }
        } else if !autoAlreadyDone {
            // The same gate the useOutliers branch above applies, and the reason it is
            // repeated rather than hoisted to the top of the method: writing the outlier
            // data is what --skip-output-files keeps, so the check has to sit after those
            // writes, and they only happen under useOutliers.  Without it here, a clean
            // method of .automatic(false) — star's default — wrote its output image
            // anyway and the flag silently did nothing.
            if !self.writeOutputFiles {
                Log.d("frame \(self.frameIndex) not writing output files")
                self.set(state: .complete)
                if let completion { await completion() }
                return
            }

            // if not using outliers, then save the auto processed image as
            // complete
            self.set(state: .loadingImages1)
            try await imageAccessor.save(
              autoProcessedImage, 
              frameIndex: frameIndex,
              as: .autoProcessed,
              atSizes: outputSizes,
              overwrite: false
            )

            // link to final here
            try await imageAccessor.linkFinals(
              frameIndex: frameIndex,
              as: .autoProcessed,
              atSizes: outputSizes
            )
            
            /*
            try await imageAccessor.save(
              autoProcessedImage,
              frameIndex: frameIndex,
              as: .final,
              atSize: .thumbnail,
              overwrite: false
            )*/
            self.set(state: .complete)
            await MemoryMonitor.shared.memoryFreed()
        }
    }


    // Mark - Subtraction

    /*

     Image subtraction logic
     
     */

    // returns a grayscale image pixel value array from subtracting the aligned frames
    // from the frame being processed.
    internal func loadOrCreateSubtractionImage() async throws -> PixelatedImage {
        // first try to load the subtracted image directly from file

        let accessor = imageAccessor
        
        if let image = try await imageAccessor.load(
             frameIndex: frameIndex,
             type: .subtraction,
             atSize: .original)
        {
            return image
        }

        // if we don't have the subtracted image on file yet, make it
        Log.d("frame \(frameIndex) loadOrCreateSubtractionImage")

        let config = await configManager.config()

        var subtractionImage: PixelatedImage! = nil

        // subtract the aligned frame
        // result is image - alignedFrame
        // any pixel which is bright in image but not bright in alignedFrames
        // will be bright in the subtractionImage
        //Log.d("frame \(frameIndex) OG image \(image.description)")

        let imageToSubtract: PixelatedImage? = try await loadOrCreateAlignedReference().reference

        if let imageToSubtract {

            // load the original
            guard let image = try await accessor.load(
                    frameIndex: frameIndex,
                    type: .original,
                    atSize: .original)
            else {
                Log.e("frame \(frameIndex) couldn't load original image")
                // XXX these should really throw an error, and that really should
                // be handled properly at a higher level, but right now, thrown errors
                // from here end up in the bitbucket :(  Need to figure out why
                throw "frame \(frameIndex) couldn't original image"
            }
            Log.d("frame \(frameIndex) got orig image \(image.description)")


            // ~214ms at 42MP; off the pool for the same reason.
            let subtractBase = image
            let subtractFrom = imageToSubtract
            subtractionImage = try await NativeWork.run {
                try subtractBase.subtract(subtractFrom)
            }

            if config.writeOutlierGroupFiles {
                // write out image of outlier amounts
                do {
                    try await accessor.save(subtractionImage,
                                            frameIndex: frameIndex,
                                            as: .subtraction,
                                            atSize: .original,
                                            overwrite: true)
                    try await accessor.save(subtractionImage,
                                            frameIndex: frameIndex,
                                            as: .subtraction,
                                            atSize: .preview,
                                            overwrite: true)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    Log.e("frame \(frameIndex) can't write subtraction image: \(error)")
                }
            }

            return subtractionImage
        } else {
            throw "unable to create image to subtract"
        }
    }


    /// The aligned reference a frame is subtracted against, and the horizon split it was made with.
    ///
    /// `reference` is the star-aligned image in the sky; with horizon detection on and an earth
    /// image to use, it is blended with the earth-aligned image below the horizon, the blend
    /// feathered by `horizonFeatherPixels`.  `skyMask` is the un-feathered star-aligned horizon
    /// mask that split was made from (white = sky, black = ground), nil when there was no split.
    ///
    /// Shared by the grayscale subtraction outlier detection reads and the dirty clean methods'
    /// colour one, so both subtract the same thing.
    internal func loadOrCreateAlignedReference() async throws -> (reference: PixelatedImage, skyMask: PixelatedImage?) {
        // load or create the aligned frame

        // Star and earth builds below merge the same neighbours; decode each once.
        let decodePin = await alignmentProcessor.pinNeighborDecodes()
        defer { decodePin.release() }

        Log.d("frame \(frameIndex) loadOrCreateStarAlignedImage")
        let result = try await alignmentProcessor.loadOrCreateStarAlignedImage()
        let starAlignedImage = result.warpedFrame
          
        Log.d("frame \(frameIndex) loadedOrCreatedStarAlignedImage")

        var skyImage: PixelatedImage? = nil

        if let starAlignedImage {
            skyImage = PixelatedImage(mat: starAlignedImage)
        }
        guard let skyImage else {
            let msg = "frame \(frameIndex) cannot create subtraction image without either a successful or failed alignment image"
            Log.e(msg)
            throw msg
        }
        
        let config = await configManager.config()

        var imageToSubtract: PixelatedImage? = nil
        var skyMask: PixelatedImage? = nil
        
        if config.horizonDetectionEnabled {
            Log.d("doing horizon enabled subtraction image")
            // we care about the horizon, so make a composite
            // of the earth and star aligned images, and subtract
            // that from the image instead of just the star aligned image

            var earthImage: PixelatedImage? = nil
            var horizon: PixelatedImage? = nil
            if config.usesEarthLayer {
                let alignmentResult = try await alignmentProcessor.loadOrCreateEarthAlignedImage()
                earthImage = alignmentResult.warpedFrame.flatMap { PixelatedImage(mat: $0) }
                horizon = alignmentResult.warpedHorizon.flatMap { PixelatedImage(mat: $0) }
            } else {
                // the frame's own ground
                earthImage = try await imageAccessor.load(
                  frameIndex: frameIndex,
                  type: .original,
                  atSize: .original)
            }

            if let earth = earthImage {
                if horizon == nil {
                    // fall back to non merged horizon mask if we have to
                    horizon = try await horizonProcessor.loadOrCreateFinalHorizonMask()?.image
                }
                if let horizon {
                    // Same adjustment the final composite makes: the star-aligned
                    // image's smeared ground can reach above this mask's horizon, and
                    // subtracting sky-smear from the original's sharp ridge painted a
                    // bright false band there for the outlier pass to chase.  Take
                    // those pixels from the earth image on both sides of the
                    // subtraction instead — see StarAlignedHorizonMask — feathered
                    // for the same reason the composite is: a hard switch between
                    // layers whose brightness differs subtracts as a false edge.
                    let starAlignedMask =
                      await alignmentProcessor.starAlignedHorizonMask(from: horizon)
                    skyMask = starAlignedMask
                    let featherMask = starAlignedMask
                    let featheredMask = try await NativeWork.runUnlessCancelled {
                        featherMask.raiseMaskBy(FrameAirplaneRemover.horizonFeatherPixels)
                    }
                    // The blend is a full-frame pixel loop: native thread, CPU gate.
                    let blendBase = skyImage
                    if let feathered = featheredMask,
                       let blended = try await NativeWork.runUnlessCancelled({
                           try? blendBase.blend(mask: feathered, with: earth)
                       })
                    {
                        imageToSubtract = blended
                    } else {
                        imageToSubtract = try skyImage.apply(
                          mask: starAlignedMask,
                          with: earth
                        )
                    }
                }
            } else {
                // with no earth image to use, fall back to the sky
                imageToSubtract = skyImage
            }
            
        } else {
            // with no horizon to worry about, just subtract the star aligned image
            
            imageToSubtract = skyImage
        }

        guard let imageToSubtract else { throw "unable to create image to subtract" }
        try await saveAlignedReference(imageToSubtract, config: config)
        return (imageToSubtract, skyMask)
    }

    // MARK: - The saved aligned reference

    /// Where this frame's saved reference goes: nil when its clean method or the settings do
    /// without one (`Config.keepsAlignedReference`), or there is no horizon mask to blend across.
    private func alignedReferencePath(config: Config) async throws -> String? {
        guard config.keepsAlignedReference, await cleanMethod.usesOutliers else { return nil }
        var horizonMask: HorizonMask? = nil
        if config.horizonDetectionEnabled {
            horizonMask = try await horizonProcessor.loadOrCreateFinalHorizonMask()
            if horizonMask == nil { return nil }
        }
        return AlignedReferenceStore.path(frameIndex: frameIndex, horizonMask: horizonMask,
                                          config: config)
    }

    /// Keeps a just built reference for the finish. A failure is not the frame's: the finish
    /// builds it again.
    private func saveAlignedReference(_ reference: PixelatedImage, config: Config) async throws {
        guard writeOutputFiles, reference.bitsPerComponent == 16,
              let path = try await alignedReferencePath(config: config)
        else { return }
        do {
            try await AlignedReferenceStore.save(reference, to: path)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            Log.w("frame \(frameIndex) could not save its aligned reference: \(error)")
        }
    }

    /// The reference as the finish of an outlier method reads it: the saved one, or built (and
    /// saved) again when it is not there. Nil where no reference is kept, and the finish works
    /// from the aligned images.
    private func savedOrRebuiltAlignedReference() async throws -> PixelatedImage? {
        let config = await configManager.config()
        guard let path = try await alignedReferencePath(config: config) else { return nil }
        if let saved = try await AlignedReferenceStore.load(from: path),
           saved.bitsPerComponent == 16, saved.width == width, saved.height == height
        {
            return saved
        }
        let rebuilt = try await loadOrCreateAlignedReference().reference
        return rebuilt.ensure16Bits
    }

}



/// Removes *only* the files in the specified directory URL (non‐recursive)
/// whose filenames end with the given suffix. Subdirectories (and their
/// contents) are left untouched.
/// - Parameters:
///   - suffix: the filename suffix to match (e.g. ".txt" or "log").
///   - directoryURL: the URL of an existing directory
/// - Throws: any FileManager errors encountered during listing or removal
func removeFiles(withSuffix suffix: String, in directoryPath: String) throws {
    let fm = FileManager.default

    let directoryURL = URL(fileURLWithPath: directoryPath, isDirectory: true)

    // Ensure the URL actually points to a directory
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: directoryURL.path, isDirectory: &isDir),
          isDir.boolValue
    else {
        throw NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileNoSuchFileError,
            userInfo: [NSLocalizedDescriptionKey: "Directory not found at \(directoryURL.path)"]
        )
    }

    // List only the top‐level contents of the directory
    let contents = try fm.contentsOfDirectory(
        at: directoryURL,
        includingPropertiesForKeys: [.isDirectoryKey],
        options: [.skipsHiddenFiles]
    )

    for fileURL in contents {
        // Skip subdirectories
        let resourceVals = try fileURL.resourceValues(forKeys: [.isDirectoryKey])
        if resourceVals.isDirectory == true { continue }

        // Only remove files whose name ends with the given suffix
        let fileName = fileURL.lastPathComponent
        guard fileName.hasSuffix(suffix) else { continue }

        // Remove the file
        try fm.removeItem(at: fileURL)
    }
}


// OCVFeatureSet is already @unchecked Sendable in StarCppBridge

public func doublyLink(frames: [FrameAirplaneRemover]) async {
    // doubly link frames here so that the decision tree can have acess to other frames
    for (i, frame) in frames.enumerated() {
        if await frames[i].getPreviousFrame() == nil,
           i > 0
        {
            await frame.setPreviousFrame(frames[i-1])
        }
        if await frames[i].getNextFrame() == nil,
           i < frames.count - 1
        {
            await frame.setNextFrame(frames[i+1])
        }
    }
}
