import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking   // URLSession, URLRequest live here on Linux
#endif
import StarCppBridge
import logging

// FrameOutlierProcessor owns all outlier-related state and logic for one frame.
// It back-references its parent FrameAirplaneRemover via a weak `frame` var.

final public actor FrameOutlierProcessor {

    nonisolated public let frameIndex: Int
    nonisolated public let imageAccessor: ImageAccessor
    nonisolated public let width: Int
    nonisolated public let height: Int
    nonisolated public let componentsPerPixel: Int
    let configManager: ConfigManager
    let callbacks: Callbacks
    private weak var imageSequence: ImageSequence?
    weak var frame: FrameAirplaneRemover?

    // Outlier state (moved from FrameAirplaneRemover)
    public var outlierGroups: OutlierGroups? {
        didSet { if outlierGroups != nil { releasedCounts = nil } }
    }
    internal var outliersLoadedFromFile = false
    /// Whether the decision tree has run over groups loaded from disk, whose decisions may then not be stored.
    private var classifiedSinceLoad = false
    /// The counts of the groups last released, until there are groups again.
    private(set) var releasedCounts: OutlierCounts?
    /// The decisions of released groups that may not be saved (see `releaseOutlierGroups()`), by group
    /// id, held until the groups are loaded again. Nil when what is on disk says everything.
    private var unsavedDecisions: [UInt16: RemoveReason]?
    /// Bulk decisions under way, and how many were ever started: `releaseOutlierGroups()` refuses while
    /// one runs, or when one ran while it waited, so a frame loaded for a decision keeps its groups.
    private var editsInFlight = 0
    private var editsStarted = 0
    /// The load in progress, if any. A second `loadOutliers` awaits it instead of returning empty-handed.
    internal var inFlightLoad: Task<Void, Error>?
    /// Whether `inFlightLoad` was started `loadOnly` (so it may have found nothing on disk).
    internal var inFlightLoadIsLoadOnly = false
    internal var isLoadingOutliers: Bool { inFlightLoad != nil }

    init(
        frameIndex: Int,
        imageAccessor: ImageAccessor,
        configManager: ConfigManager,
        callbacks: Callbacks,
        imageSequence: ImageSequence?,
        width: Int,
        height: Int,
        componentsPerPixel: Int
    ) {
        self.frameIndex = frameIndex
        self.imageAccessor = imageAccessor
        self.configManager = configManager
        self.callbacks = callbacks
        self.imageSequence = imageSequence
        self.width = width
        self.height = height
        self.componentsPerPixel = componentsPerPixel
    }

    func setFrame(_ frame: FrameAirplaneRemover) {
        self.frame = frame
    }

    /// Convenience accessor so external callers can read outlierGroups via await.
    public func getOutlierGroups() -> OutlierGroups? { outlierGroups }

    /// Drop the cached outlier-id image, which rebuilds on demand. See
    /// `OutlierGroups.releaseOutlierImageData()`.
    public func releaseOutlierImageData() async {
        await outlierGroups?.releaseOutlierImageData()
    }

    // Private duplicate of FAR's outputSizes — avoids a cross-actor hop.
    private var outputSizes: [ImageDisplaySize] {
        get async {
            var sizes: [ImageDisplaySize] = [.original]
            let config = await configManager.config()
            if config.writeFramePreviewFiles {
                sizes.append(.preview)
            }
            return sizes
        }
    }

    internal var userSlices: [BoundingBox]? = nil

    /// Lets a test hand a processor its groups (an actor's stored property cannot be set from outside).
    internal func setUserSlices(_ slices: [BoundingBox]?) { userSlices = slices }
    internal func setOutlierGroups(_ groups: OutlierGroups?) { outlierGroups = groups }

    public func getUserSlices() async -> [BoundingBox] {
        if let userSlices { return userSlices }

        await loadUserSlices()

        if let userSlices { return userSlices }

        return []               // doh!
        
    }

    public var userSliceDirname: String {
        get async {
            let config = await configManager.config()
            return "\(config.tempOutputPath)/\(config.imageSequenceDirname)-star-user-slices"
        }
    }

    public var userSliceFilename: String {
        get async {
            let dirname = await userSliceDirname
            return "\(dirname)/slices_\(frameIndex).json"
        }
    }

    // called from the CLI only, not the GUI
    public func setupOutliers() async throws {
        // this takes a long time, and the gui does it later
        try await loadOutliers()
    }
    // Mark - Outliers
    

    // The frame's saved outlier groups: nil when there is no outlier file, a throw when there is one that
    // cannot be read, so that it is never taken for "none found yet" and detected over.
    public func loadOutliersFromFile() async throws -> OutlierGroups? {
        try await outliersFileSystemMonitor.load() {
            let path = await blobBinaryFilename
            guard FileManager.default.fileExists(atPath: path) else {
                Log.d("frame \(frameIndex) has no outliers at \(path)")
                return nil
            }
            do {
                return try await loadOutliersFromBinaryFile()
            } catch let error as CancellationError {
                throw error
            } catch {
                Log.i("frame \(frameIndex) failed to load outliers from \(path) (file exists): \(error)")
                // the error names the file that failed: the trash and the decisions are read with it
                throw error as? OutlierFileUnreadable ?? OutlierFileUnreadable(path: path)
            }
        }
    }

    public var blobBinaryFilename: String { 
        get async {
            let config = await configManager.config()
            return "\(config.outlierOutputDirname)/\(frameIndex)/\(BlobBinarySaver.outlierBinaryFilename)"
        }
    }
    
    public var trashBinaryFilename: String { 
        get async {
            let config = await configManager.config()
            return "\(config.outlierOutputDirname)/\(frameIndex)/\(BlobBinarySaver.trashBinaryFilename)"
        }
    }
    
    public func loadOutliersFromBinaryFile() async throws -> OutlierGroups? {
        let config = await configManager.config()
        let dirname = "\(config.outlierOutputDirname)/\(frameIndex)"

        return try await OutlierGroups(
          at: frameIndex,
          fromOutlierDir: dirname,
          config: config
        )
    }
    
    // re-runs outlier detection within bounds with current settings
    public func findOutliers(within bounds: BoundingBox) async throws {
        Log.d("shovel frame \(frameIndex) finding outliers within bounds \(bounds)")

        // the saved groups first: the write below would otherwise replace them with these alone
        try await loadOrCreateOutlierGroups()
        
        guard let outlierGroups else {
            Log.e("cannot find outliers without outlier groups")
            return
        }
        
        mkdir(await outliersDirname)

        let blobProcessor = await constants.getDetectionType().blobProcessor

        let currentMaxID = await outlierGroups.maxID

        Log.i("frame \(frameIndex) found currentMaxID \(currentMaxID)")
        
        guard let frame else { return }
        let newBlobMap = try await blobProcessor.process(
          frame: frame,
          within: bounds,
          startingBlobID: currentMaxID < UInt16.max ? currentMaxID + 1 : currentMaxID
        )

        // add new blobs to outlier groups, fore-going any classification for now
        await outlierGroups.add(blobs: newBlobMap, within: bounds)

        try await outlierGroups.writeOutliersBinary(to: await outliersDirname)
        Log.d("shovel frame \(frameIndex) done finding outliers within bounds \(bounds)")
    }
    
    public func findOutliers() async throws {
        
        unsavedDecisions = nil // these are new groups
        mkdir(await outliersDirname)

        let blobProcessor = await constants.getDetectionType().blobProcessor
        
        guard let frame else { return }
        let uncappedBlobMap = try await blobProcessor.process(frame: frame)

        // A stopped run cancels the op that is in here, but cancelling only marks it. Without
        // these checks the frame carries on to classification and writes its outliers (and
        // moves to readyForInterFrameProcessing) after the stop, which is what a superseding
        // start sees as frames the stopped run "finished".
        try Task.checkCancellation()

        // outlier group ids are UInt16: keep the largest blobs that fit
        let (blobMap, droppedBlobs) = await BlobIdLimit.cap(uncappedBlobMap)
        if droppedBlobs > 0 {
            let found = blobMap.count + droppedBlobs
            Log.w("frame \(frameIndex) had \(found) blobs, keeping the largest \(BlobIdLimit.maxGroups)")
            await StarWarnings.shared.post(.tooManyBlobs(frameIndex: frameIndex,
                                                        found: found,
                                                        kept: BlobIdLimit.maxGroups))
        }

        // blobs to promote to outlier groups
        let blobs = Array(blobMap.values)

        Log.i("frame \(frameIndex) has \(blobs.count) blobs")
        await frame.set(state: .firstClassification)

        let classifier = OutlierClassifier(frame: frame)

        let trashLevel = await constants.getTrashLevel()

        // this changes based upon Y value
        let smallTrashMax = await constants.getSmallTrashMax()
        
        let (good, bad, featureTime, classificationTime, outlierCount) =
          await classifier.promoteAndClassify(blobs,
                                              trashLevel: trashLevel,
                                              smallTrashMax: smallTrashMax)
        Task {
            await classificationTimingDataHolder.set(featureTime: featureTime,
                                                     classificationTime: classificationTime,
                                                     outlierCount: outlierCount)
        }
        
        // XXX promote featureTime and classificationTime to the gui

        try Task.checkCancellation()

        await outlierGroups?.add(good)
        await outlierGroups?.dumpInTrash(bad)
        
        // here we write the outlier binaries through the outlierGroups
        try await outlierGroups?.writeOutliersBinary(to: await outliersDirname)

        // XXX update UI

        await frame.set(state: .readyForInterFrameProcessing)
    }

    public func loadOutliers(loadOnly: Bool = false) async throws {
        // A load already running serves this call too: wait for it.
        while let running = inFlightLoad {
            let runningWasLoadOnly = inFlightLoadIsLoadOnly
            let runningFailed: Bool
            do {
                try await running.value
                runningFailed = false
            } catch {
                runningFailed = true
            }
            try Task.checkCancellation()
            // A cancelled load left nothing behind: start fresh. A load-only load that found
            // nothing on disk is not enough for a caller that must calculate.
            if !runningFailed && (loadOnly || !runningWasLoadOnly || outlierGroups != nil) {
                return
            }
        }

        let task = Task<Void, Error> {
            defer { self.inFlightLoad = nil }
            try await self.performLoad(loadOnly: loadOnly)
        }
        inFlightLoad = task
        inFlightLoadIsLoadOnly = loadOnly
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func performLoad(loadOnly: Bool) async throws {
        if outlierGroups == nil {
            // nil outlier groups means that we haven't tried to get outliers for this frame yet
            Log.d("frame \(frameIndex) loading outliers")
            if let outlierGroups = try await loadOutliersFromFile() {
                callbacks.frameOutliersLoadedCallback?(frameIndex, .loading)
                Log.d("frame \(frameIndex) loading outliers from file")
                // bound once: `frame` is weak and the sequence can close during these awaits
                if let frame {
                    for outlier in await outlierGroups.getMembers().values {
                        await outlier.set(frame: frame)
                    }
                }

                let restored = await restoreUnsavedDecisions(to: outlierGroups)

                self.outlierGroups = outlierGroups
                // while these have already decided outlier groups,
                // we still need to inter frame process them so that
                // frames are linked with their neighbors and outlier
                // groups can use these links for decision tree values
                outliersLoadedFromFile = true
                // restored decisions are not on disk, should saving them become allowed
                classifiedSinceLoad = restored
                if Log.isEnabled(.info) {
                    let groupCount = await outlierGroups.getMembers().count
                    Log.i("loaded \(groupCount) outlier groups for frame \(frameIndex)")
                }
                await frame?.updateCombineSubjects()
                
                callbacks.frameOutliersLoadedCallback?(frameIndex, .loaded)
            } else if !loadOnly {
                callbacks.frameOutliersLoadedCallback?(frameIndex, .loading)
                Log.d("frame \(frameIndex) calculating outliers")
                await initializeEmptyOutlierGroups()

                Log.i("calculating outlier groups for frame \(frameIndex)")
                // find outlying bright pixels between frames,
                // and group neighboring outlying pixels into groups
                // this can take a long time
                do {
                    try await findOutliers()
                } catch {
                    // Stopped or failed part way: leave the frame as if outliers had never been
                    // tried, so a later run finds them again instead of taking the empty groups
                    // for a finished result.
                    outlierGroups = nil
                    // findOutliers may already have moved the frame on to a classification
                    // stage it never finished; a frame that did not complete is unprocessed.
                    await frame?.set(state: .unprocessed)
                    throw error
                }

                await frame?.updateCombineSubjects()
                
                // perhaps apply validation image to outliers here if possible
                callbacks.frameOutliersLoadedCallback?(frameIndex, .loaded)
            }
        }
    }

    /// Give groups just read from disk the decisions held since they were released. Paint data
    /// written since then wins over them. True if any were restored.
    private func restoreUnsavedDecisions(to groups: OutlierGroups) async -> Bool {
        guard let held = unsavedDecisions else { return false }
        unsavedDecisions = nil
        let config = await configManager.config()
        let paintData = OutputDecisions(frameIndex: frameIndex, config: config).paintDataPath
        guard !held.isEmpty, !FileManager.default.fileExists(atPath: paintData) else { return false }
        for (id, group) in await groups.getMembers() {
            if let reason = held[id] { _ = await group.shouldRemove(reason) }
        }
        return true
    }

    /// Drop this frame's groups from memory, if nothing would be lost. Refuses (returns false) while
    /// a load is in flight, the frame has an unsaved edit or a save under way, a client holds the
    /// groups, or a run still needs them: this frame's merge or a neighbour's is queued or running. Counts stay on the observer; the groups
    /// reload from disk on demand.
    ///
    /// Decisions made in this session are saved first, under the rule a finish follows: without
    /// `writeOutlierGroupFiles` no decision file is created (#458), and they are held in memory instead.
    public func releaseOutlierGroups() async -> Bool {
        guard inFlightLoad == nil, editsInFlight == 0, outlierGroups != nil else { return false }
        let editsBefore = editsStarted
        if let frame, await frame.hasUnsavedEdits() { return false }
        if frame?.holdsOutlierGroups ?? false { return false }
        let config = await configManager.config()
        let saves = FrameAirplaneRemover.savesDecisionsOnFinish(frameIndex: frameIndex, config: config)
        if saves, !outliersLoadedFromFile || classifiedSinceLoad {
            // computed or classified in this session: make sure its decisions are on disk before they leave memory
            await writeOutliersRemoveReasons()
        }
        let previous = await frame?.getPreviousFrame()
        let next = await frame?.getNextFrame()
        if await frame?.isSaving() ?? false { return false }
        let counts = await outlierGroups?.currentCounts()
        var held: [UInt16: RemoveReason]?
        if !saves, let groups = outlierGroups {
            var decisions: [UInt16: RemoveReason] = [:]
            for (id, group) in await groups.getMembers() {
                if let reason = await group.shouldRemove() { decisions[id] = reason }
            }
            held = decisions
        }
        // no await from here on, so a merge cannot be built and find the groups in between
        if [previous, frame, next].contains(where: { $0?.pendingMerges.isPending ?? false }) { return false }
        // a client may have taken hold of them, or another caller released them, while this one waited
        if frame?.holdsOutlierGroups ?? false || outlierGroups == nil { return false }
        if editsInFlight > 0 || editsStarted != editsBefore { return false }
        outlierGroups = nil
        releasedCounts = counts
        unsavedDecisions = held
        outliersLoadedFromFile = false
        classifiedSinceLoad = false
        return true
    }

    /// Set the observer's counts from `OutlierCounts.json` without loading any groups. A frame
    /// without the summary (a sequence from before it existed) is loaded once, which writes the
    /// summary, and released again. Returns false when the frame has no outliers on disk.
    @discardableResult
    public func loadCountsFromSummary() async -> Bool {
        let dir = await outliersDirname
        if outlierGroups != nil {
            await frame?.updateCombineSubjects()
            return true
        }
        // what is held in memory is newer than anything on disk, and a load here would spend it
        if unsavedDecisions != nil, let releasedCounts {
            await show(releasedCounts)
            return true
        }
        guard let counts = OutlierCounts.load(frameDir: dir) else {
            guard FileManager.default.fileExists(atPath: await blobBinaryFilename) else { return false }
            try? await loadOutliers(loadOnly: true)
            guard let groups = outlierGroups else { return false }
            // writes OutlierCounts.json, so the next open needs no full load
            let config = await configManager.config()
            if FrameAirplaneRemover.savesDecisionsOnFinish(frameIndex: frameIndex, config: config) {
                try? await groups.write(to: config.outlierOutputDirname)
            } else {
                try? await groups.writeCounts(frameDir: dir)
            }
            await frame?.updateCombineSubjects()
            _ = await releaseOutlierGroups()
            return true
        }
        await show(counts)
        return true
    }

    private func show(_ counts: OutlierCounts) async {
        if let observer = await frame?.getObserver() {
            await observer.set(numberOfPositiveOutliers: counts.positive,
                               numberOfNegativeOutliers: counts.negative,
                               numberOfUndecidedOutliers: counts.undecided,
                               numberOfTrashOutliers: counts.trash)
        }
    }

    public func initializeEmptyOutlierGroups() async {
        unsavedDecisions = nil
        outlierGroups = OutlierGroups(
          frameIndex: frameIndex,
          config: await configManager.config()
        )
    }
    
    public func foreachOutlierGroup(
      includingTrash: Bool,
      _ closure: @Sendable (OutlierGroup, Bool) async -> Bool
    ) async -> Bool {
        var didChange = false
        if let outlierGroups {
            for (_, group) in await outlierGroups.getMembers() {
                if await closure(group, false) { didChange = true }
            }
            if includingTrash {
                for (_, group) in await outlierGroups.getTrash() {
                    if await closure(group, true) { didChange = true }
                }
            }
        }
        return didChange
    }

    // returns true if any outlier group was changed
    public func foreachOutlierGroupMulti(
      includingTrash: Bool,
      _ closure: @Sendable @escaping (OutlierGroup, Bool) async -> Bool
    ) async -> Bool {
        var didChange = false
        if let outlierGroups {
            didChange = await Task.detached(priority: .userInitiated) {

                let outliers = await Array(outlierGroups.getMembers().values)
                var trash: [OutlierGroup] = []

                if includingTrash {
                    trash = await Array(outlierGroups.getTrash().values)
                }
                return await foreachOutlier(in: outliers, with: trash, closure)
            }.value
        }
        return didChange
    }

    public func outlierGroup(named outlierName: UInt16) async -> OutlierGroup? {
        await outlierGroups?.getMembers()[outlierName]
    }

    /// Like `outlierGroup(named:)`, but reloads the frame's groups from disk first if they were released,
    /// so a click on a group never meets a frame with nothing loaded.
    public func outlierGroupLoading(named outlierName: UInt16) async -> OutlierGroup? {
        if outlierGroups == nil {
            try? await loadOutliers(loadOnly: true)
        }
        return await outlierGroup(named: outlierName)
    }

    // returns true if anything changed 
    public func foreachOutlierGroupMulti(
      between startLocation: CGPoint,
      and endLocation: CGPoint,
      includingTrash: Bool, 
      _ closure: @Sendable @escaping (OutlierGroup, Bool) async -> Bool
    ) async -> Bool {
        // first get bounding box from start and end location
        var minX: CGFloat = CGFloat.greatestFiniteMagnitude
        var maxX: CGFloat = 0
        var minY: CGFloat = CGFloat.greatestFiniteMagnitude
        var maxY: CGFloat = 0

        if startLocation.x < minX { minX = startLocation.x }
        if startLocation.x > maxX { maxX = startLocation.x }
        if startLocation.y < minY { minY = startLocation.y }
        if startLocation.y > maxY { maxY = startLocation.y }
        
        if endLocation.x < minX { minX = endLocation.x }
        if endLocation.x > maxX { maxX = endLocation.x }
        if endLocation.y < minY { minY = endLocation.y }
        if endLocation.y > maxY { maxY = endLocation.y }

        let gestureBounds = BoundingBox(min: Coord(x: Int(minX), y: Int(minY)),
                                        max: Coord(x: Int(maxX), y: Int(maxY)))

        editsStarted += 1
        editsInFlight += 1
        defer { editsInFlight -= 1 }
        // a released frame has no groups in memory, and there would be nothing to change
        await ensureOutliersLoaded()
        
        return await foreachOutlierGroupMulti(includingTrash: includingTrash) { group, isInTrash in
            var didChange = false
            if gestureBounds.contains(other: group.bounds) {
                // check to make sure this outlier's bounding box is fully contained
                // otherwise don't change removal status
                if !isInTrash || (includingTrash && isInTrash) {
                    if await closure(group, isInTrash) { didChange = true }
                }
            }
            return didChange
        }
    }

    public func maybeApplyOutlierGroupClassifier() async throws {

        var shouldUseDecisionTree = true
        /*
         logic here to do validation instead of decision tree

         if:
           - we calculated the outlier groups here, not loaded from file
           - and a validation image already exists for this frame
         then:
           - load the validation image
           - don't apply decision tree, use the validation image instead
         */

        if let image = try await imageAccessor.load(frameIndex: frameIndex,
                                                    type: .validation,
                                                    atSize: .original)
        {
            if image.width != width || image.height != height {
                Log.w("frame \(frameIndex) ignoring a \(image.width)x\(image.height) validation image for a \(width)x\(height) frame")
            } else {
                switch image.imageData {
                case .thirtyTwoBit(_):
                    throw "frame \(frameIndex) cannot load 32 bit validation image"
                
                case .eightBit(let validationArr):
                    await classifyOutliers(with: validationArr)
                    shouldUseDecisionTree = false
                    await frame?.markAsChanged()
                
                case .sixteenBit(_):
                    Log.e("frame \(frameIndex) cannot load 16 bit validation image")
                }
            }
        } else {
            Log.i("frame \(frameIndex) couldn't load validation image from")
        }
/*
        if config.writeOutlierGroupFiles,
           let outlierGroups
        {
            // calculate decision tree values first 
            for group in outlierGroups.members.values {
                let _ = group.decisionTreeValues
            }
        }
  */      
        if shouldUseDecisionTree {
            Log.i("frame \(frameIndex) classifying outliers with decision tree")
            await frame?.set(state: .secondClassification)
            await self.applyDecisionTreeToAllOutliers()
        }
    }

    // used to classify outliers given a validation image.
    // this validation image contains a non zero pixel for each outlier
    // that should be removed.
    // any outlier that matches any pixels is classified to remove here.
    private func classifyOutliers(with validationData: UnsafeBufferPointer<UInt8>) async {
        Log.d("frame \(frameIndex) classifying outliers with validation image data")

        if let outlierGroups {

            for group in await outlierGroups.getMembers().values {
                var groupIsValid = false
                for x in 0 ..< group.bounds.width {
                    for y in 0 ..< group.bounds.height {
                        if group.pixels[y*group.bounds.width+x] != 0 {
                            // test this non zero group pixel against the validation image

                            let validationX = group.bounds.min.x + x
                            let validationY = group.bounds.min.y + y
                            let validationIdx = validationY * width + validationX

                            if validationX >= 0, validationX < width,
                               validationIdx >= 0, validationIdx < validationData.count,
                               validationData[validationIdx] != 0
                            {
                                //Log.d("frame \(frameIndex) group \(group.id) is valid based upon validation image data")
                                groupIsValid = true
                                break
                            }
                        }
                    }
                    if groupIsValid { break }
                }
                //Log.d("group \(group) shouldRemove \(String(describing: group.shouldRemove))")
                _ = await group.shouldRemove(.userSelected(groupIsValid))
            }
        } else {
            Log.w("cannot classify nil outlier groups")
        }
    }

    public func outlierGroupList() async -> [OutlierGroup]? {
        if let outlierGroups {
            let groups = await outlierGroups.getMembers()
            return groups.map {$0.value}
        }
        return nil
    }

    public func outlierGroupTrashList() async -> [OutlierGroup]? {
        if let outlierGroups {
            let groups = await outlierGroups.getTrash()
            return groups.map {$0.value}
        } else {
            try? await loadOutliers()
            if let outlierGroups {
                let groups = await outlierGroups.getTrash()
                return groups.map {$0.value}
            } else {
                Log.w("NO GROUPS")
            }
        }
        return nil
    }

    // used for saving different images of blobs
    public func saveImages(for blobs: [Blob], as frameImageType: FrameViewMode) async throws {
        var blobImageData = ImageBuffer<UInt8>(width: width, height: height)
        for blob in blobs {
            for pixel in await blob.getPixels() {
                let imageIntensity = pixel.uInt16Value >> 8
                blobImageData[pixel.y*width+pixel.x] = UInt8(imageIntensity)//0xFF // make different per blob?
            }
        }
        let fuck = frameImageType
        if let blobImage = blobImageData.image {

            let (_) = await (/*try imageAccessor.save(blobImage, as: fuck,
                               atSize: .original, overwrite: true),*/
              try imageAccessor.save(blobImage,
                                     frameIndex: frameIndex,
                                     as: fuck,
                                     atSize: .preview, overwrite: true))
        } else {
            Log.w("frame \(frameIndex) unable to get blob image to save")
        }
        
    }

    public func applyRazor(in boundingBox: BoundingBox, includingTrash: Bool) async throws {
        /*
         - find all outliers that have some match with this bounding box
         - remove them from outlier groups list
         - convert them to blobs
         - do intersection with bounding box to create new blob
         - convert all of them back to outlier groups
         */

        if await outlierGroups?.applyRazor(in: boundingBox,
                                           includingTrash: includingTrash) ?? false
        {
            await frame?.markAsChanged()

            try await outlierGroups?.writeOutliersBinary(to: await outliersDirname)

            await updateUserSlices(with: boundingBox)

            await frame?.updateCombineSubjects()            
        }
    }

    private func updateUserSlices(with newSlice: BoundingBox) async {

        if userSlices == nil { await loadUserSlices() }

        guard let userSlices else { return }
        
        // XXX update this to load them first if not present
        
        var newSlices: [BoundingBox] = [newSlice]

        // append bounding box to this frame's razor list
        // if any overlap, keep the latest
            
        for slice in userSlices {
            if slice.overlap(with: newSlice) == nil {
                newSlices.append(slice)
            }
        }

        self.userSlices = newSlices
        await saveUserSlices()
    }
    
    public func saveUserSlices() async {
        guard let userSlices else { return }
        let encoder = JSONEncoder()
        do {
            let jsonData = try encoder.encode(userSlices)

            let fullPath = await userSliceFilename
            Log.i("creating \(fullPath)")
            try jsonData.write(to: URL(fileURLWithPath: fullPath), options: .atomic)
        } catch {
            Log.e("frame \(frameIndex) could not save user slices: \(error)")
            await StarWarnings.shared.post(
              .decisionsSaveFailed(frameIndex: frameIndex, reason: "\(error)"))
        }
    }
    
    public func loadUserSlices() async {
        do {
            let slices_url = NSURL(fileURLWithPath: await userSliceFilename,
                                   isDirectory: false) as URL
            // a local file: read it directly. URLSession fails these loads on Linux (-1002) and
            // deadlocks in corelibs when tasks are cancelled while others start.
            let data = try Data(contentsOf: slices_url)
            let decoder = JSONDecoder()
            userSlices = try decoder.decode([BoundingBox].self, from: data)
        } catch {
            //Log.e("cannot load user slices: \(error)")

            mkdir(await userSliceDirname)
        }
    }

    public var outliersDirname: String {
        get async {
            let config = await configManager.config()
            return "\(config.outlierOutputDirname)/\(frameIndex)"
        }
    }

    public func promoteDust(in boundingBox: BoundingBox) async throws -> [OutlierGroup] {
        try await loadOrCreateOutlierGroups()
        
        guard let outlierGroups else { return [] }
        let ret = await outlierGroups.promoteDust(in: boundingBox)

        await frame?.markAsChanged()
        await frame?.updateCombineSubjects()

        try await outlierGroups.writeOutliersBinary(to: await outliersDirname)

        return ret
    }

    
    public func deleteOutliers() async throws {
        // Through the type rather than through `outlierGroups?`: whether this frame's
        // groups happen to be loaded in memory has nothing to do with whether there is a
        // file to delete, and going through the optional meant a frame that had never been
        // looked at kept its stale binary — which the next run loaded.
        try OutlierGroups.removeOutliersBinary(from: await self.outliersDirname)
        outlierGroups = nil
        releasedCounts = nil
        unsavedDecisions = nil
    }
    
    public func deleteOutliers(in boundingBox: BoundingBox) async throws {
        await outlierGroups?.deleteOutliers(in: boundingBox)

        await frame?.markAsChanged()
        
        try await outlierGroups?.writeOutliersBinary(to: await outliersDirname)
        // XXX add y-axis here too
    }

    // Mark - UI

    /*
     UI related methods
     */
    
    public func applyDecisionTreeToAutoSelectedOutliers(includingTrash: Bool,
                                                        overwrite: Bool = false,
                                                        minimumSize: Int? = nil) async throws {
        if let classifier = await currentClassifier.get(for: .all) {
            if classifier.wantsSkyPersistence, let frame, let outlierGroups {
                var wanted = Array(await outlierGroups.getMembers().values)
                if includingTrash { wanted += await outlierGroups.getTrash().values }
                if let minimumSize { wanted = wanted.filter { $0.size >= minimumSize } }
                await frame.computeSkyPersistence(for: wanted)
            }
            _ = await foreachOutlierGroupMulti(includingTrash: includingTrash) { group, isInTrash in
                if let minimumSize,
                   group.size < minimumSize { return false }
                
                var apply = true
                if !overwrite,
                   let shouldRemove = await group.shouldRemove() {
                    switch shouldRemove {
                    case .userSelected(_):
                        // leave user selected ones in place
                        apply = false
                    default:
                        break
                    }
                }
                var didChange = false
                if apply {
                    Log.d("applying decision tree")
                    if isInTrash {
                        await self.outlierGroups?.promoteFromTrash(group)
                        didChange = true
                    }
                    if await group.shouldRemove(.fromClassifier(await classifier.classification(of: group))) { didChange = true }
                }
                return didChange
            }
            try await writePromotions()
        } else {
            Log.w("no classifier")
        }
    }

    /// A bulk edit that took groups out of the trash has to rewrite both binaries, or they are
    /// back in the trash on reopen.
    private func writePromotions() async throws {
        try await outlierGroups?.writePromotions(to: await outliersDirname)
    }

    public func clearOutlierGroupValueCaches(includingTrash: Bool) async {
        _ = await foreachOutlierGroupMulti(includingTrash: includingTrash) { group, _ in
            await group.clearFeatureValueCache()
            return false
        }
    }

    public func applyDecisionTreeToAllOutliers(
      overwrite: Bool = true,
      keepingUserDecisions: Bool = false,
      minimumSize: Int? = nil
    ) async {
      if Log.isEnabled(.debug) {
          let groupCount = await outlierGroups?.members.count ?? 0
          Log.d("frame \(frameIndex) applyDecisionTreeToAll \(groupCount) Outliers")
      }
        let startTime = Date().timeIntervalSince1970
        if let outlierGroups {
            classifiedSinceLoad = true
            let groups = await outlierGroups.getMembers()
            let classifierFrame = frame
            await Task.detached(priority: .userInitiated) {
                guard let classifierFrame else { return }
                let classifier = OutlierClassifier(frame: classifierFrame)

                var values = Array(groups.values)

                if let minimumSize {
                    values = values.filter { $0.size > minimumSize }
                }

                await classifier.classifyAll(values, overwrite: overwrite, keepingUserDecisions: keepingUserDecisions)
                let endTime = Date().timeIntervalSince1970
                Task { @MainActor in
                    await classifierFrame.updateCombineSubjects()
                }

                Log.i("frame \(classifierFrame.frameIndex) spent \(endTime - startTime) seconds classifing outlier groups");
            }.value
        } else {
            Log.w("no classifier")
        }
        Log.d("frame \(frameIndex) DONE applyDecisionTreeToAllOutliers")
    }
    
    /// Make sure this frame's saved outlier groups are in memory before a bulk user decision.
    ///
    /// `foreachOutlierGroupMulti` does nothing while `outlierGroups` is nil, so Remove All, Keep All
    /// and Clear Undecided used on a frame whose groups are still being read from disk (the gui
    /// loads them asynchronously after a frame is shown) silently changed nothing. A load already in
    /// flight is waited for by `loadOutliers`.
    /// Never calculates outliers: a frame with none on disk stays as it is.
    private func ensureOutliersLoaded() async {
        try? await loadOutliers(loadOnly: true)
    }

    /// The frame's saved groups, or empty ones when it has no outlier file. For an edit that writes the
    /// binaries: empty groups standing in for a file that exists would be written over it, so a file
    /// that cannot be read throws.
    private func loadOrCreateOutlierGroups() async throws {
        try await loadOutliers(loadOnly: true)
        guard outlierGroups == nil else { return }
        let config = await configManager.config()
        // a load or another edit may have supplied them while this one waited
        guard outlierGroups == nil else { return }
        unsavedDecisions = nil // ids start over
        outlierGroups = OutlierGroups(frameIndex: frameIndex, config: config)
    }

    public func userSelectAllOutliers(toShouldRemove shouldRemove: Bool,
                                      includingTrash: Bool) async throws -> Bool
    {
        await ensureOutliersLoaded()
        let didChange = await Task.detached(priority: .userInitiated) {
            await self.foreachOutlierGroupMulti(includingTrash: includingTrash) { group, isInTrash in
                var didChange = false
                if isInTrash {
                    await self.outlierGroups?.promoteFromTrash(group)
                    didChange = true
                }
                if await group.shouldRemove(.userSelected(shouldRemove)) { didChange = true }
                return didChange
            }
        }.value
        Task { @MainActor in
            if didChange {
                await frame?.markAsChanged() // only mark as changed if we have changed something
            }
            await frame?.updateCombineSubjects()
        }
        // after the frame is marked, so that a failed write still leaves its decisions to be saved
        try await writePromotions()
        return didChange
    }

    public func userSelectUndecidedOutliers(toShouldRemove shouldRemove: Bool,
                                            includingTrash: Bool) async throws -> Bool
    {
        await ensureOutliersLoaded()
        let didChange = await Task.detached(priority: .userInitiated) {
            await self.foreachOutlierGroupMulti(includingTrash: includingTrash) { group, isInTrash in
                var didChange = false
                if await group.shouldRemove() == nil {
                    if isInTrash {
                        await self.outlierGroups?.promoteFromTrash(group)
                        didChange = true
                    }
                    if await group.shouldRemove(.userSelected(shouldRemove)) { didChange = true }
                }
                return didChange
            }
        }.value
        Task { @MainActor in
            if didChange {
                await frame?.markAsChanged()
            }
            await frame?.updateCombineSubjects()
        }
        try await writePromotions()
        return didChange
    }

    /// Decide every group overlapping `group` (from another frame). The saved groups are loaded first:
    /// a released frame has none in memory, and saving the decisions of empty ones would wipe its file.
    /// A frame with no outlier file, or one that cannot be read, is left alone.
    public func userSelectAllOutliers(toShouldRemove shouldRemove: Bool,
                                      overlapping group: OutlierGroup) async -> Bool
    {
        editsStarted += 1
        editsInFlight += 1
        defer { editsInFlight -= 1 }

        await ensureOutliersLoaded()
        guard let outlierGroups else { return false }

        var didChange = false
        for group in await outlierGroups.groups(overlapping: group) {
            if await group.shouldRemove(.userSelected(shouldRemove)) { didChange = true }
        }
        // marked before returning: an unsaved edit is what keeps the groups from being released
        if didChange { await frame?.markAsChanged() }
        await frame?.updateCombineSubjects()
        return didChange
    }
    
    /// Decide every group inside the rectangle. True if any decision changed or any group came out of the trash.
    @discardableResult
    public func userSelectAllOutliers(toShouldRemove shouldRemove: Bool,
                                      between startLocation: CGPoint,
                                      and endLocation: CGPoint,
                                      includingTrash: Bool) async throws -> Bool
    {
        editsStarted += 1
        editsInFlight += 1
        defer { editsInFlight -= 1 }

        let didChange = await foreachOutlierGroupMulti(
          between: startLocation,
          and: endLocation,
          includingTrash: includingTrash)
        { group, isInTrash in
            var didChange = false
            if isInTrash {
                await self.outlierGroups?.promoteFromTrash(group)
                didChange = true
            }
            if await group.shouldRemove(.userSelected(shouldRemove)) { didChange = true }
            return didChange
        }
        if didChange { await frame?.markAsChanged() }
        await frame?.updateCombineSubjects()
        try await writePromotions()
        return didChange
    }
    // Mark - File output

    // write out just the OutlierGroupValueMatrix, which just what
    // the decision tree needs, and not very large
    public func writeOutlierValuesCSV() async throws {
        try await fileSystemMonitor.save() { try await self.writeOutlierValuesCSVInt() }
    }
    
    private func writeOutlierValuesCSVInt() async throws {

        Log.d("frame \(frameIndex) writeOutlierValuesCSV")
        let config = await configManager.config()
        
        if config.writeOutlierGroupFiles {
            // write out the decision tree value matrix too
            Log.d("frame \(frameIndex) writeOutlierValuesCSV 1")

            let frameOutlierDir = "\(config.outlierOutputDirname)/\(frameIndex)"
            let csvFilename = "\(frameOutlierDir)/\(CondensedOutlierGroupValueMatrix.outlierDataFilename)"

            let csvFrame = frame
            await Task.detached(priority: .userInitiated) {
                guard let csvFrame else { return }
                do {
                    try await writeOutlierValuesCSVPrivate(to: csvFilename,
                                                           frameOutlierDir: frameOutlierDir,
                                                           frame: csvFrame)
                } catch {
                    Log.e("frame \(csvFrame.frameIndex) unable to write outlier values csv to \(csvFilename)")
                }
            }.value
        }
        Log.d("frame \(frameIndex) DONE writeOutlierValuesCSV")
    }

    /// Saves the keep/remove decisions (OutlierGroupPaintData.json, tiny), the only place they are
    /// persisted: the outlier binary carries none. They are user intent, so they are saved whether or
    /// not `writeOutlierGroupFiles` is on. Gating this on that debug-ish option lost every decision
    /// on a sequence made by the cli without -w, which showed as "0 will remove" after Close and reopen.
    public func writeOutliersRemoveReasons() async {
        do {
            try await saveOutliersRemoveReasons()
        } catch {
            Log.e("error \(error)")
            await StarWarnings.shared.post(
              .decisionsSaveFailed(frameIndex: frameIndex, reason: "\(error)"))
        }
    }

    /// `writeOutliersRemoveReasons` for a caller that reports the failure itself.
    public func saveOutliersRemoveReasons() async throws {
        let config = await configManager.config()
        try await fileSystemMonitor.save() {
            try await outlierGroups?.write(to: config.outlierOutputDirname)
        }
    }


    /// The size at or below which a group whose center is `centerY` of the way down the frame
    /// is trash without being classified.  `smallTrashMax` is in pixels at the reference size.
    static func smallTrashFloor(_ smallTrashMax: Int,
                                centerY: Double,
                                width: Double,
                                height: Double) -> Int
    {
        let factor = FrameScale(width: width, height: height).factor
        return Int(Double(smallTrashMax)*factor*factor*(1.0 - centerY))
    }
}

fileprivate func writeOutlierValuesCSVPrivate(to csvFilename: String,
                                              frameOutlierDir: String,
                                              frame: FrameAirplaneRemover) async throws
{
    // check to see if both of these files exist already
    if FileManager.default.fileExists(atPath: csvFilename) {
        Log.i("frame \(frame.frameIndex) not recalculating outlier values with existing files")
    } else {
        let valueMatrix = await CondensedOutlierGroupValueMatrix(for: frame)

        // every row holds every feature, and these read other frames: once for all the groups
        var wanted = await frame.outlierGroupList() ?? []
        wanted += await frame.getOutlierGroups()?.getTrash().values.map { $0 } ?? []
        await frame.computeSkyPersistence(for: wanted)

        if let outliers = await frame.outlierGroupList() {
            Log.d("frame \(frame.frameIndex) writeOutlierValuesCSV 1a \(outliers.count) outliers")
            let startTime = Date().timeIntervalSince1970
            // XXX start time
            
            for (index, outlier) in outliers.enumerated() {
                if index % 100 == 0 {
                    let duration = Date().timeIntervalSince1970 - startTime
                    Log.d("frame \(frame.frameIndex) writeOutlierValuesCSV 1b \(index) after \(duration) seconds")
                }
                await valueMatrix.append(outlierGroup: outlier)
            }
        }
        Log.d("frame \(frame.frameIndex) writeOutlierValuesCSV 2a")
        // append trash values too
        if let trash = await frame.getOutlierGroups()?.getTrash().values {
            Log.d("frame \(frame.frameIndex) writeOutlierValuesCSV appending trash")
            for outlier in trash {
                await valueMatrix.append(outlierGroup: outlier)
            }
        }
        Log.d("frame \(frame.frameIndex) writeOutlierValuesCSV 2")

        try await valueMatrix.writeCSV(to: frameOutlierDir)
        Log.d("frame \(frame.frameIndex) writeOutlierValuesCSV 3")
    }
}


fileprivate let outliersFileSystemMonitor = FileSystemMonitor(max: 50)

fileprivate struct OutlierSorter: Sendable {
    public let classification: Double
    public let outlier: OutlierGroup
}

// executes the classification of .isolated blobs in parallel
fileprivate class OutlierClassifier {

    let frameIndex: Int
    let frame: FrameAirplaneRemover
    
    public init(frame: FrameAirplaneRemover)
    {
        frameIndex = frame.frameIndex
        self.frame = frame
    }

    /// The frame's original, loaded once and held for a whole classification pass.
    ///
    /// `borderBrightness` reads the original for every group it scores, through a cache that
    /// holds images weakly: with nothing else holding the decoded frame, each group's read
    /// decoded it again. A strong reference held across the pass keeps the cache entry alive,
    /// so every group after the first is a cache hit.
    func holdOriginal() async -> PixelatedImage? {
        try? await frame.imageAccessor.loadFinal(frameIndex: frameIndex, type: .original, atSize: .original)
    }

    // classifies OutlierGroup actors in OutlierGroups, marking them as removable or not
    // uses the .all classifier, which digs into neighboring frames for more data
    func classifyAll(_ outliers: [OutlierGroup], overwrite: Bool = false, keepingUserDecisions: Bool = false) async {
//        await Task.detached(priority: .userInitiated) {
        //let dataHarvester = await FrameDataHarvester(for: self.frame)
            let heldOriginal = outliers.isEmpty ? nil : await holdOriginal()
            defer { withExtendedLifetime(heldOriginal) {} }
            if await currentClassifier.get(for: .all)?.wantsSkyPersistence ?? false {
                var wanted: [OutlierGroup] = []
                for group in outliers {
                    let existing = await group.shouldRemove()
                    if case .userSelected = existing, keepingUserDecisions { continue }
                    if existing == nil || overwrite { wanted.append(group) }
                }
                await frame.computeSkyPersistence(for: wanted)
            }
            await withTaskGroup(of: Void.self) { taskGroup in
                guard let classifier = await currentClassifier.get(for: .all) else { return }

                let max = 10            // XXX hardcoded constant

                if outliers.count > 0 {
                    for chunk in outliers.split(into: max) {
                        taskGroup.addTask {
                            for group in chunk {
                                let existing = await group.shouldRemove()
                                // a user's Keep/Remove is not the classifier's to replace when a run
                                // (the merge, on a frame edited but not yet rendered) asks to keep them
                                if case .userSelected = existing, keepingUserDecisions { continue }
                                if existing == nil || overwrite {
                                    // only apply classifier when no other classification is otherwise present
                                    //let featureData = await group.featureData(dataHarvester: dataHarvester)
                                    let classification = await classifier.classification(of: group)
                                    _ = await group.shouldRemove(.fromClassifier(classification))
                                }
                            }
                        }
                    }
                }
                await taskGroup.waitForAll()
            }
//        }.value
    }

    // classifies blobs with the .isolated classifier, and promotes them to separate groups
    func promoteAndClassify(_ blobs: [Blob],
                            trashLevel: Double = 0.0,
                            smallTrashMax: Int = 20) async
      -> ([OutlierGroup], [OutlierGroup], TimeInterval, TimeInterval, Int)
    {
        let frame = self.frame
        let frameIndex = frameIndex
        // Captured before detaching, like `frame` above: the work below runs off
        // this actor and cannot reach `self`.
        let imageWidth = Double(frame.width)
        let imageHeight = Double(frame.height)
        
        let heldOriginal = blobs.isEmpty ? nil : await holdOriginal()
        defer { withExtendedLifetime(heldOriginal) {} }

        return await Task.detached(priority: .userInitiated) {
            // promote found blobs to outlier groups for further processing
            let classifier = await currentClassifier.get(for: .isolated) 

            // Sky persistence reads other frames, so it is worked out for all the blobs that will
            // be classified before any of them is, rather than by each on its own.
            var premade: [OutlierGroup] = []
            if classifier?.wantsSkyPersistence ?? false {
                var wanted: [OutlierGroup] = []
                for blob in blobs {
                    let group = await blob.outlierGroup(at: frameIndex,
                                                        imageWidth: imageWidth,
                                                        imageHeight: imageHeight)
                    premade.append(group)
                    let minSize = FrameOutlierProcessor.smallTrashFloor(
                      smallTrashMax,
                      centerY: Double(group.bounds.center.y)/imageHeight,
                      width: imageWidth,
                      height: imageHeight)
                    if group.size > minSize { wanted.append(group) }
                }
                await frame.computeSkyPersistence(for: wanted)
            }
            let groups = premade

            return await withTaskGroup(of: ([OutlierSorter], TimeInterval, TimeInterval, Int).self) { taskGroup in

                //let dataHarvester = await FrameDataHarvester(for: frame, treeType: .isolated)

                let max = 20            // XXX hardcoded constant

                if blobs.count > 0 {
                    
                    for chunk in Array(blobs.indices).split(into: max) {
                        taskGroup.addTask {
                            var featureDataTime: TimeInterval = 0
                            var classificationTime: TimeInterval = 0
                    
                            var ret: [OutlierSorter] = []
                            for index in chunk {

                                // make outlier group from this blob, unless it was made above
                                let outlierGroup: OutlierGroup
                                if groups.isEmpty {
                                    outlierGroup = await blobs[index].outlierGroup(at: frameIndex,
                                                                                   imageWidth: imageWidth,
                                                                                   imageHeight: imageHeight)
                                } else {
                                    outlierGroup = groups[index]
                                }

                                // vertical position on screen of the center of this outlier group
                                // 0 is top
                                // 1 is bottom
                                let centerY = Double(outlierGroup.bounds.center.y)/imageHeight

                                /*
                                 to speed things up, smaller blobs are discarded.
                                 minimum blob size is relative to the y position on screen of the outlier

                                 min at the top of the screen - 20
                                 min at the middle of the screen - 10
                                 min at the bottom of the screen - 0
                                 
                                 */
                                let minSize = FrameOutlierProcessor.smallTrashFloor(smallTrashMax,
                                                                   centerY: centerY,
                                                                   width: imageWidth,
                                                                   height: imageHeight)

                                // don't process smaller blobs any further
                                if outlierGroup.size <= minSize {
                                    ret.append(.init(classification: -1, // classified based on size only
                                                     outlier: outlierGroup))
                                    continue
                                }
                           
                                //Log.i("frame \(frameIndex) promoting \(blob) to outlier group \(outlierGroup.id) line \(String(describing: blob.line))")
                                await outlierGroup.set(frame: frame)

                                // when promoting blobs to outlier groups, we first use the .isolated classifier
                                // and separate blobs into two groups based upon a threshold in this classification.
                                // one group is the trash, which has a very high likelyhood of not being useful
                                // the other group are the outlier groups that will get processed further

                                if let classifier {
                                    let startTime = Date().timeIntervalSince1970

                                    let featureTime = Date().timeIntervalSince1970
                                    let classification = await classifier.classification(of: outlierGroup)
                                    let classTime = Date().timeIntervalSince1970

                                    // -1 classification means bad
                                    //  1 classification means good
                                    //  0 is undecided
                                    ret.append(OutlierSorter(classification: classification,
                                                             outlier: outlierGroup))
                                    featureDataTime += featureTime - startTime
                                    classificationTime += classTime - featureTime
                                } else {
                                    Log.w("No .isolated classifier!!") // assume it's good
                                  ret.append(.init(classification: 1,
                                                   outlier: outlierGroup))
                                }
                            }
                            return (ret,
                                    featureDataTime,
                                    classificationTime,
                                    chunk.count)
                        }
                    }
                }

                var good: [OutlierGroup] = []
                var bad: [OutlierGroup] = []

                var totalFeatureTime: TimeInterval = 0
                var totalClassificationTime: TimeInterval = 0
                var totalOutliers: Int = 0
                
                for await (values, featureTime, classTime, chunkCount) in taskGroup {
                    totalFeatureTime += featureTime
                    totalClassificationTime += classTime
                    totalOutliers += chunkCount
                    for value in values {
                        if value.classification > trashLevel {
                            // it's good
                            good.append(value.outlier)
                        } else {
                            // it's bad
                            bad.append(value.outlier)
                        }
                    }
                }

                return (good, bad, totalFeatureTime, totalClassificationTime, totalOutliers)
            }
        }.value
    }
}

// closure returns true if an outlier was changed
fileprivate func foreachOutlier(in outliers: [OutlierGroup],
                                with trash: [OutlierGroup],
                                _ closure: @Sendable @escaping (OutlierGroup, Bool) async -> Bool) async -> Bool {
    return await withTaskGroup(of: Bool.self) { taskGroup in
        var didChange = false         // did anything change?
        // max number of concurrent tasks (for each outliers and trash)
        let max = 10            // XXX hardcoded constant

        let outlierChunkSize = outliers.count/max
        let trashChunkSize = trash.count/max

        if outliers.count > 0 {
            for chunk in outliers.chunks(of: outlierChunkSize) {
                taskGroup.addTask() {
                    var didChange = false
                    for group in chunk {
                        // false: these are members, not trash.  The trash loop below passes true.
                        if await closure(group, false) { didChange = true }
                    }
                    return didChange
                }
            }
        }
        if trash.count > 0 {
            for chunk in trash.chunks(of: trashChunkSize) {
                taskGroup.addTask() {
                    var didChange = false
                    for group in chunk {
                        if await closure(group, true) { didChange = true }
                    }
                    return didChange
                }
            }
        }
        for await (result) in taskGroup { if result { didChange = true } }
        return didChange
    }
}
