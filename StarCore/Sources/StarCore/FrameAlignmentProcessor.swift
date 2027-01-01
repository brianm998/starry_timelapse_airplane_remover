import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import StarCppBridge
import logging

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

// Owns all image-alignment state for one frame: neighbor indices, keypoints,
// homography transforms, and the aligned-image pipeline.
// Held by FrameAirplaneRemover, which provides the public API and forwards here.
final public actor FrameAlignmentProcessor {
    /// Tests point this at a private monitor.
    var memoryMonitor: MemoryMonitor = .shared
    func setMemoryMonitor(_ m: MemoryMonitor) { memoryMonitor = m }


    nonisolated public let frameIndex: Int
    private let width: Int
    private let height: Int
    private let componentsPerPixel: Int
    nonisolated public let imageAccessor: ImageAccessor
    let configManager: ConfigManager
    private weak var imageSequence: ImageSequence?

    // back-reference to the owning frame for state updates, observer
    // notifications, and horizon mask access
    weak var frame: FrameAirplaneRemover?

    private var skyKeyPoints: OCVFeatureSet? = nil {
        didSet {
            Log.d("frame \(frameIndex) did set skyKeyPoints \(skyKeyPoints as Any)")
            Task {
                if let frame {
                    let obs = await frame.getObserver()
                    await obs?.set(numberOfSkyKeyPoints: skyKeyPointCount())
                }
            }
        }
    }

    private var earthKeyPoints: OCVFeatureSet? = nil {
        didSet {
            Task {
                if let frame {
                    let obs = await frame.getObserver()
                    await obs?.set(numberOfEarthKeyPoints: earthKeyPointCount())
                }
            }
        }
    }

    private var neighborEarthHomography: HomographyResultsCodable? = nil
    private var neighborStarHomography: HomographyResultsCodable? = nil

    /// The star fit over the sky pairs this frame measured in this run; not stored.
    private(set) var starFit: StarFitGrid? = nil

    /// Why this run's keypoint detection failed, per aligned type, so the homography step
    /// reports it instead of detecting a second time.
    private var detectionFailures: [FrameViewMode: any Error] = [:]
    /// How many times detection has been started, for tests.
    private(set) var detectionAttempts = 0

    /// Called where a run starts: an earlier run's failure is not this one's, nor its star fit.
    func clearDetectionFailures() {
        detectionFailures = [:]
        starFit = nil
    }

    private var alignmentFrames: [Int] = []
    private var staticNeighborFrames: [Int] = []

    let neighborStarHomographyFilename  = "neighbor_star_homography.json"
    let neighborEarthHomographyFilename = "neighbor_earth_homography.json"

    init(
        frameIndex: Int,
        width: Int,
        height: Int,
        componentsPerPixel: Int,
        imageAccessor: ImageAccessor,
        configManager: ConfigManager,
        imageSequence: ImageSequence?
    ) {
        self.frameIndex = frameIndex
        self.width = width
        self.height = height
        self.componentsPerPixel = componentsPerPixel
        self.imageAccessor = imageAccessor
        self.configManager = configManager
        self.imageSequence = imageSequence
    }

    func setFrame(_ frame: FrameAirplaneRemover) {
        self.frame = frame
    }

    private var outputSizes: [ImageDisplaySize] {
        get async {
            var sizes: [ImageDisplaySize] = [.original]
            let config = await configManager.config()
            if config.writeFramePreviewFiles { sizes.append(.preview) }
            return sizes
        }
    }

    /// Sizes to write a freshly built aligned image at.
    ///
    /// The full-size aligned TIFF is only a cache, and only worth its 2 x 196MB per frame
    /// when something reads it back. In `.automatic(false)` nothing does: the merge
    /// consumes the in-memory result, and a resume or a re-render recomputes it (~0.1s of
    /// GPU plus the neighbour decodes, which costs less than writing and re-reading it
    /// on a slow drive). Outlier modes finish from the saved aligned reference instead
    /// (`AlignedReferenceStore`), except where none is kept (`Config.keepsAlignedReference`):
    /// there they reload these in `createAutoProcessedImage` / `finishSelective`. Previews are
    /// written whenever previews are on.
    private func alignedImageSizes(forceFullSize: Bool) async -> [ImageDisplaySize] {
        var sizes = await outputSizes
        if !forceFullSize, let frame {
            let method = await frame.cleanMethod
            let config = await configManager.config()
            if !method.usesOutliers || config.keepsAlignedReference {
                sizes.removeAll { $0 == .original }
            }
        }
        return sizes
    }

    // MARK: - Accessors

    public func skyKeyPointCount() -> Int {
        if let skyKeyPoints { skyKeyPoints.keypointCount } else { 0 }
    }

    public func earthKeyPointCount() -> Int {
        if let earthKeyPoints { earthKeyPoints.keypointCount } else { 0 }
    }

    public var numberOfAlignedFrames: Int { alignmentFrames.count }

    /// The `groundHorizonExtension` handed to `ImageAligner.findFeatures`: the pixels below the
    /// horizon over which the earth detection mask is ramped from 0 to 255.  Its two consumers
    /// (`toGray8UWithMask`'s `copyTo` and AKAZE's mask) keep any non-zero pixel, so the ramp
    /// selects the same ground as a hard edge and there is nothing here to set.
    static let groundMaskRamp: Int32 = 100

    public func getAlignmentFrameIndices() -> [Int] { alignmentFrames }

    public func getStaticNeighborFrames() -> [Int] { staticNeighborFrames }

    /// Hold the decoded neighbours of this frame's merges, so the star and earth builds of
    /// one op decode each file once between them. Release it when the op's merges are done.
    ///
    /// A static (non-moving) earth also merges `staticNeighborFrames` -- up to 16 sources, only
    /// some of them the aligned neighbours -- so those are held too, unless that merge streams
    /// its sources one at a time (then holding them would defeat the streaming).
    func pinNeighborDecodes() async -> DecodedFrameStore.Pin {
        var paths = pinnedAlignmentPaths()
        let config = await configManager.config()
        if !config.tripodHeadWasMoving,
           !config.mergeStreams(sourceCount: staticNeighborFrames.count + 1)
        {
            paths += getStaticNeighborFilenames()
        }
        return DecodedFrameStore.shared.pin(paths)
    }

    func pinnedAlignmentPaths() -> [String] {
        var paths: [String] = []
        for neighborIndex in alignmentFilenames.keys {
            if let filename = imageAccessor.nameForImage(frameIndex: neighborIndex,
                                                         ofType: .original,
                                                         atSize: .original) {
                paths.append(filename)
            }
        }
        return paths
    }

    public func getStaticNeighborFilenames() -> [String] {
        staticNeighbors().map(\.filename)
    }

    /// The static neighbors with an original to merge, each with its frame index.
    func staticNeighbors() -> [(frameIndex: Int, filename: String)] {
        var ret: [(frameIndex: Int, filename: String)] = []
        for neighborIndex in staticNeighborFrames {
            // the flag is only set once a load has seen the mismatch, so the C++ merge
            // is what catches the rest
            if imageAccessor.originalMismatchesSequence(frameIndex: neighborIndex) { continue }
            if let filename = imageAccessor.nameForImage(
                 frameIndex: neighborIndex,
                 ofType: .original,
                 atSize: .original
               )
            {
                ret.append((neighborIndex, filename))
            }
        }
        return ret
    }

    // the filenames of the original files that we should align with this frame
    private var alignmentFilenames: [Int:String] {
        guard let imageSequence else {
            Log.e("cannot get alignemnt frames images without an image sequence")
            return [:]
        }
        var ret: [Int:String] = [:]
        for alignmentFrame in alignmentFrames {
            // a frame whose original is not the sequence's format cannot be aligned against
            if alignmentFrame < imageSequence.filenames.count,
               !imageAccessor.originalMismatchesSequence(frameIndex: alignmentFrame) {
                ret[alignmentFrame] = imageSequence.filenames[alignmentFrame]
            }
        }
        return ret
    }

    // MARK: - Neighbor Frame Configuration

    public func setNumberOfStaticNeighborFrames(with config: Config? = nil) async {
        if let config {
            self.staticNeighborFrames = calculateNeighborIndices(config.numberStaticNeighborFrames(for: frameIndex))
        } else {
            let config = await configManager.config()
            self.staticNeighborFrames = calculateNeighborIndices(config.numberStaticNeighborFrames(for: frameIndex))
        }
    }

    public func setNumberOfAlignedFrames(with config: Config? = nil) async {
        if let config {
            self.alignmentFrames = calculateNeighborIndices(config.numberAlignedNeighborFrames(for: frameIndex))
        } else {
            let config = await configManager.config()
            self.alignmentFrames = calculateNeighborIndices(config.numberAlignedNeighborFrames(for: frameIndex))
        }
        Log.d("frame \(frameIndex) set alignedNeighborFrames \(self.alignmentFrames)")
    }

    public func calculateNeighborIndices(_ alignmentNumber: Int) -> [Int] {
        Log.d("frame \(frameIndex) calculateNeighborIndices(alignmentNumber: \(alignmentNumber))")
        guard let imageSequence else {
            Log.e("cannot set number of alignment images without an image sequence")
            return []
        }
        if alignmentNumber < 1 {
            Log.e("invalid alignmentNumbernumberOfImage \(alignmentNumber)")
            return []
        }

        var halfNumber = alignmentNumber/2
        if alignmentNumber % 2 == 1 { halfNumber += 1 } // round up

        var startFrame = frameIndex - halfNumber
        var endFrame = startFrame + alignmentNumber + 1

        if startFrame < 0 { startFrame = 0 }
        // endFrame is exclusive, so it clamps to count, not count - 1.  Clamping to
        // count - 1 stopped one frame short, which kept the last frame of the sequence
        // out of every other frame's neighbour list.
        if endFrame > imageSequence.filenames.count {
            endFrame = imageSequence.filenames.count
        }

        var ret: [Int] = []
        for index in startFrame..<endFrame {
            if index == frameIndex { continue }
            ret.append(index)
        }
        return ret
    }

    public func getHorizonMergeIndices() async -> [Int] {
        let config = await configManager.config()
        if config.tripodHeadWasMoving {
            return alignmentFrames
        } else {
            return staticNeighborFrames
        }
    }

    // MARK: - Homography

    public func set(neighborStarHomography: HomographyResultsCodable) async {
        await set(neighborStarHomography, type: .star)
    }

    public func set(neighborEarthHomography: HomographyResultsCodable) async {
        await set(neighborEarthHomography, type: .earth)
    }

    /// Takes on `results` and has it stored before returning.
    private func set(_ results: HomographyResultsCodable,
                     type: HomographyDatabase.HomographyType) async
    {
        await adopt(results, type: type)
        _ = await persist(results, type: type)
        await invalidateHomographyChain(type)
        await notifyObserver(of: results, type: type)
    }

    /// Makes `results` this frame's set, without storing it: the caller does that.
    ///
    /// Where a matrix differs from the set it replaces, the cached aligned images warped by
    /// the old one are deleted, so the next use rebuilds them from the new one.
    func adopt(_ results: HomographyResultsCodable,
               type: HomographyDatabase.HomographyType) async
    {
        var previous = type == .star ? neighborStarHomography : neighborEarthHomography
        if previous == nil {
            previous = try? await configManager.homographyDatabase.read(frameIndex: frameIndex,
                                                                        type: type)
        }
        switch type {
        case .star:  neighborStarHomography = results
        case .earth: neighborEarthHomography = results
        }
        Log.d("frame \(frameIndex) set \(type.rawValue) homography of " +
              "\(results.total) neighbors")

        func matrices(_ set: HomographyResultsCodable) -> [Int: [Double]] {
            var ret: [Int: [Double]] = [:]
            for warp in set.neighborHomography { ret[warp.frameIndex] = warp.homography }
            return ret
        }
        if previous.map(matrices) != matrices(results) {
            imageAccessor.deleteImages(
              frameIndex: frameIndex,
              ofTypes: type == .star ? [.starAligned, .subtraction] : [.earthAligned],
              atSizes: [.original, .preview])
        }
    }

    func notifyObserver(of results: HomographyResultsCodable,
                        type: HomographyDatabase.HomographyType) async
    {
        guard let frame else { return }
        let obs = await frame.getObserver()
        switch type {
        case .star:  await obs?.set(starAlignmentResults: results)
        case .earth: await obs?.set(earthAlignmentResults: results)
        }
    }

    public func getNeighborStarHomography() -> HomographyResultsCodable? { neighborStarHomography }

    public func getNeighborEarthHomography() -> HomographyResultsCodable? { neighborEarthHomography }

    /// `baseMask` shrunk to the sky this frame's star-aligned image really has.
    ///
    /// With `Config.starMergeExcludesWarpedGround` the merge took no samples from warped
    /// ground, so a pixel is sky while at least 3 samples are left (the base frame's and two
    /// neighbours'); with fewer it falls to the ground layer.  Without it, any one warp's
    /// ground is ground.
    ///
    /// The merge behind `loadOrCreateStarAlignedImage` warps each neighbour into this
    /// frame by its star homography, and those warps can land neighbour ground above
    /// this frame's own horizon — see `StarAlignedHorizonMask` for the geometry.  The
    /// same homographies say exactly how far, so the composite paths ask here rather
    /// than shifting the mask by a hand-entered guess.
    ///
    /// Comes back unchanged when this frame has no star homography: in that case the
    /// merge warped nothing (the "aligned" image is the frame's own pixels), so there
    /// is no smear to keep out of the sky.  Also unchanged, with a warning, if the
    /// mask arithmetic itself fails — a mask that admits the smear band beats no
    /// composite at all, which is what the old shift-by-N fallbacks settled for too.
    public func starAlignedHorizonMask(from baseMask: PixelatedImage) async -> PixelatedImage {
        // In-memory first, then the database, for the same reason the merge itself
        // reads this way: "no field" is not "no homography" on a resume.
        if neighborStarHomography == nil {
            neighborStarHomography = await readStarNeighborHomographyForThisFrame()
        }
        let homographies = (neighborStarHomography?.neighborHomography ?? [])
          .compactMap { $0.homography }
          .filter { AlignmentWarpInfoCodable.usable($0) }
        guard !homographies.isEmpty else { return baseMask }

        let excluded = await configManager.config().starMergeExcludesWarpedGround
        if let adjusted = await starAlignedHorizonMaskCache.mask(
             from: baseMask,
             homographies: homographies,
             allowedGroundSources: excluded ? max(0, homographies.count - 2) : nil
           )
        {
            return adjusted
        }
        Log.w("frame \(frameIndex) could not compute the star-aligned horizon mask " +
              "over \(homographies.count) homographies, using the base mask unchanged")
        return baseMask
    }

    func clearHomographyCache() {
        self.neighborStarHomography = nil
        self.neighborEarthHomography = nil
    }

    /// Matches this frame's keypoints against its alignment neighbours' and fits a warp to
    /// each.  A `groundFocalLength` fits the ground at it instead of calibrating one.
    private func measureHomography(of type: FrameViewMode,
                                   alignmentType: AlignmentType,
                                   config: Config,
                                   groundFocalLength: Double? = nil) async throws -> HomographyResult?
    {
        var neighbors: [AlignmentNeighborInfo] = []

        for neighborIndex in alignmentFilenames.keys {
            if let filename = self.imageAccessor.nameForImage(
                 frameIndex: neighborIndex,
                 ofType: .original,
                 atSize: .original
               )
            {
                // Must match what loadOrCreateOCVFeatures wrote for this neighbour,
                // including the detection-scale suffix, and what FrameGraphBuilder
                // stat'd when it decided whether to build a KeypointOp at all — so the
                // path is built in one place, see Config.keypointPath.
                var keypoints: OCVFeatureSet? = nil
                if let keypointPath = config.existingKeypointPath(frameIndex: neighborIndex,
                                                                  ofType: type)
                                        ?? config.keypointPath(frameIndex: neighborIndex,
                                                               ofType: type)
                {
                    keypoints = await keypointCache.load(fromFilename: keypointPath)
                } else {
                    Log.e("not loading keypoints for type \(type)")
                }
                switch alignmentType {
                case .earth:
                    if let maskFilename = self.imageAccessor.nameForImage(
                         frameIndex: neighborIndex,
                         ofType: .horizon,
                         atSize: .original
                       )
                    {
                        neighbors.append(
                          AlignmentNeighborInfo(
                            filename: filename,
                            maskFilename: maskFilename,
                            keypoints: keypoints,
                            frameIndex: Int32(neighborIndex)
                          )
                        )
                    } else {
                        Log.w("frame \(frameIndex) unable to get filename mask original image at frame index \(neighborIndex)")
                    }
                case .sky:
                    neighbors.append(
                      AlignmentNeighborInfo(
                        filename: filename,
                        maskFilename: nil,
                        keypoints: keypoints,
                        frameIndex: Int32(neighborIndex)
                      )
                    )
                default:
                    break
                }
            }
        }

        Log.d("frame \(frameIndex) doing real alignment for type \(alignmentType)")

        var baseKeypoints: OCVFeatureSet? = nil

        switch alignmentType {
        case .sky:
            baseKeypoints = self.skyKeyPoints
        case .earth:
            baseKeypoints = self.earthKeyPoints
        default:
            break
        }

        if baseKeypoints == nil {
            // Normally a cheap load of the keypoint file this frame's KeypointOp wrote.
            // But if that op failed — or was never created, as happens when the graph is
            // built for a subrange, since keypoint ops are made only for the range while
            // homography ops are made for every frame — this re-runs full detection. This
            // op reserved nothing (.starHomography/.earthHomography multiply by 0) and
            // holds no limiter slot, so selfGating makes the call take both itself.
            Log.w("frame \(frameIndex) didn't have keypoints in ram for alignment type \(alignmentType), trying to load or create them")
            baseKeypoints = try await loadOrCreateOCVFeatures(of: type, selfGating: true)
        }

        guard let baseKeypoints else {
            Log.w("frame \(frameIndex) has no base keypoints for alignment type \(alignmentType)")
            return nil
        }

        Log.d("frame \(frameIndex) has base keypoints \(baseKeypoints) and \(neighbors.count) neighbors")

        // Off the cooperative pool, like the other two.  The progress handler
        // below is safe to fire from a non-cooperative thread: it builds a
        // value and calls `set(state:)`, which is `nonisolated` and only
        // spawns a Task, so it touches no actor state synchronously.
        let homographyKeypoints = baseKeypoints
        let homographyNeighbors = neighbors
        let homographyConfig = config
        let homographyIndex = self.frameIndex
        let homographyAlignmentType = alignmentType
        let homographyWidth = Int32(self.width)
        let homographyHeight = Int32(self.height)
        return try await NativeWork.runUnlessCancelled { [self] in
            try ImageAligner.computeHomography(
             baseKeypoints: homographyKeypoints,
             frameIndex: Int32(homographyIndex),
             neighbors: homographyNeighbors,
             // BFMatcher's knnMatch with Lowe's ratio test.  Fully
             // deterministic.  FLANN's KDTree uses random splits in its
             // internal RNG (not exposed via OpenCV) so the same input could
             // return slightly different top-2 matches across runs, which
             // combined with RANSAC variance produced the intermittent
             // bad-homography frames.
             matchMethod: .knnLowes,
             alignmentType: homographyAlignmentType,
             maxKeypoints: Int32(homographyConfig.alignmentMaxKeypoints),
             writeDebugImages: homographyConfig.alignmentWriteDebugImages,
             // The ground is fitted as a camera turning about the frame's centre.
             imageWidth: homographyWidth,
             imageHeight: homographyHeight,
             groundFocalLength: groundFocalLength,
             handler: { frameIndex,
                        alignmentType,
                        alignmentStep,
                        neighborNumber in

                 // a refit during validation leaves the frame's stage as it is
                 if groundFocalLength != nil { return }
                 Log.d("frame \(frameIndex) got alignment step update \(alignmentStep)")
                 var processingState: FrameProcessingState? = nil

                 if let step = AlignmentStep(
                      from: alignmentStep,
                      neighborNumber: Int(neighborNumber))
                 {
                     switch alignmentType {
                     case .sky:
                         processingState = .starAlignment(step)
                     case .earth:
                         processingState = .earthAlignment(step)
                     default:
                         break
                     }
                 } else {
                     Log.w("frame \(frameIndex) unable to process alignment step \(alignmentStep)")
                 }

                 if let processingState {
                     Log.d("frame \(frameIndex) setting processingState \(processingState)")
                     self.set(state: processingState)
                 }
             })
        }
    }

    /// Fits this frame's ground again at a focal length the rest of the sequence measured,
    /// and takes the result as this frame's earth homography.  See `GroundFocalConsensus`.
    /// The set it has is kept when this cannot be done.
    func refitEarthHomography(groundFocalLength: Double) async {
        do {
            let config = await configManager.config()
            guard let result = try await measureHomography(of: .earthAligned,
                                                           alignmentType: .earth,
                                                           config: config,
                                                           groundFocalLength: groundFocalLength),
                  result.warpInfo.contains(where: { $0.homography != nil })
            else {
                Log.w("frame \(frameIndex) could not refit its ground homography, keeping it")
                return
            }
            await set(HomographyResultsCodable(from: result,
                                               groundFocal: GroundFocal(refit: groundFocalLength)),
                      type: .earth)
        } catch {
            Log.w("frame \(frameIndex) could not refit its ground homography, keeping it: \(error)")
        }
    }

    internal func loadOrCreateHomography(
      of type: FrameViewMode
    ) async throws -> HomographyResultsCodable? {
        var alignmentType: AlignmentType = .sky

        Log.d("frame \(frameIndex) loadOrCreateHomography of type \(type) ")

        switch type {
        case .starAligned:
            alignmentType = .sky
        case .earthAligned:
            alignmentType = .earth
        default:
            throw "unable to load homography of type \(type)"
        }

        // try to load from ram/file first
        switch alignmentType {
        case .sky:
            if let ret = neighborStarHomography {
                return ret
            } else if let results = await self.readStarNeighborHomographyForThisFrame() {
                let ret = HomographyResultsCodable(for: frameIndex,
                                                   with: results.neighborHomography,
                                                   measured: results.measuredNeighborHomography)
                self.neighborStarHomography = ret
                return ret
            }
        case .earth:
            if let ret = neighborEarthHomography {
                return ret
            } else if let results = await self.readEarthNeighborHomographyForThisFrame() {
                let ret = HomographyResultsCodable(for: frameIndex,
                                                   with: results.neighborHomography,
                                                   measured: results.measuredNeighborHomography,
                                                   groundFocal: results.groundFocal)
                self.neighborEarthHomography = ret
                return ret
            }
        default:
            break
        }

        // cached loads failed — calculate homography from feature points

        Log.i("frame \(frameIndex) creating aligned image of type \(type)")

        let config = await configManager.config()

        switch type {
        case .starAligned:
            await frame?.set(state: .starAlignment(.start))
        case .earthAligned:
            if config.tripodHeadWasMoving {
                await frame?.set(state: .earthAlignment(.start))
            }
        default:
            break
        }

        let result = try await measureHomography(of: type, alignmentType: alignmentType,
                                                 config: config)
        if let result {
            Log.d("frame \(frameIndex) got homography result \(result)")
            let ret = HomographyResultsCodable(
              from: result,
              groundFocal: alignmentType == .earth
                ? GroundFocal(calibrated: result.calibratedGroundFocalLength) : nil)
            Log.d("frame \(frameIndex) alignedWarps \(ret.neighborHomography)")

            switch type {
            case .starAligned:
                // kept first: a result that cannot be stored is still a result
                self.neighborStarHomography = ret
                self.starFit = result.warpInfo.compactMap(\.starFit).reduce(nil) { sum, fit in
                    var total = sum ?? StarFitGrid()
                    total += fit
                    return total
                }
                _ = await persist(ret, type: .star)
                await invalidateHomographyChain(.star)
                await notifyObserver(of: ret, type: .star)
            case .earthAligned:
                self.neighborEarthHomography = ret
                _ = await persist(ret, type: .earth)
                // `EarthHomographyChain` memoises what it reads, including the *absence* of a
                // record -- which is what every frame's record is on a first run, since the
                // horizon merge happens before alignment.  Without this the chain would answer a
                // later refinement out of that emptiness and the painted references would fall
                // back to being interpolated for the life of the process.
                await earthHomographyChain.invalidate()
                await notifyObserver(of: ret, type: .earth)
            default:
                break
            }

            return ret
        }

        return nil
    }

    // MARK: - Feature Detection

    // uses opencv2 for dark ground specific detection logic
    public func loadOrCreateEarthFeatures() async throws -> OCVFeatureSet? {
        if let earthKeyPoints {
            return earthKeyPoints
        } else {
            self.earthKeyPoints = try await loadOrCreateOCVFeatures(of: .earthAligned)
            return self.earthKeyPoints
        }
    }

    // uses opencv2 for SIFT fast, accurate image alignment
    public func loadOrCreateStarFeatures() async throws -> OCVFeatureSet? {
        if let skyKeyPoints {
            Log.d("frame \(frameIndex) returning \(skyKeyPoints) skyKeyPoints")
            return skyKeyPoints
        } else {
            self.skyKeyPoints = try await loadOrCreateOCVFeatures(of: .starAligned)
            Log.d("frame \(frameIndex) loaded \(self.skyKeyPoints as Any) skyKeyPoints")
            return self.skyKeyPoints
        }
    }

    // key points detected in the image are OpenCV features
    //
    // `selfGating` is for callers that are NOT already inside a KeypointOp. A KeypointOp
    // holds a KeypointLimiter slot and an AsyncOperation memory reservation for the whole
    // time it runs, so it passes false. The homography fallback holds neither — its op is
    // typed .starHomography/.earthHomography, whose memory multiplier is 0 — so it passes
    // true and this function acquires both itself, but only around the detection, since
    // the common case is a cheap load from the keypoint file.
    func loadOrCreateOCVFeatures(
      of type: FrameViewMode,
      selfGating: Bool = false
    ) async throws -> OCVFeatureSet? {
        var alignmentType: AlignmentType = .sky

        Log.d("frame \(frameIndex) loadOrCreateOCVFeatures")

        let config = await configManager.config()

        switch type {
        case .starAligned:  alignmentType = .sky
        case .earthAligned: alignmentType = .earth
        default:
            throw "unable to loadOrCreateOCVFeatures of type \(type)"
        }

        guard let fullPath = config.keypointPath(frameIndex: frameIndex, ofType: type) else {
            throw "unable to loadOrCreateOCVFeatures of type \(type)"
        }

        // A legacy .yaml is loaded as is (cached under its own path); new files are .kpb.
        if let features = await keypointCache.load(fromFilename: fullPath) {
            return features
        }
        let legacyPath = Config.legacyKeypointPath(forKeypointPath: fullPath)
        if let features = await keypointCache.load(fromFilename: legacyPath) {
            return features
        }

        // The homography fallback does not retry what this run's KeypointOp already failed at.
        if selfGating, let failure = detectionFailures[type] { throw failure }

        // Past this point we are going to run SIFT/AKAZE, which measures ~42x the raw
        // frame — 9.9GB at 42MP. A caller that is not a KeypointOp has to take the same
        // limiter slot and reservation a KeypointOp would, or N of these run concurrently
        // with no gating at all. That is a feedback loop, not just an overshoot: memory
        // pressure makes keypoint detection throw, a failed KeypointOp leaves no
        // keypoint file, and the homography phase then re-runs detection for every
        // affected frame at once.
        var heldLimiterSlot = false
        var reservedBytes: UInt64 = 0
        if selfGating {
            Log.w("frame \(frameIndex) running keypoint detection outside a KeypointOp " +
                  "for type \(type) — gating it as one")
            heldLimiterSlot = await frameGraphBuilder.keypointLimiter.acquire()
            if !heldLimiterSlot {
                Log.w("frame \(frameIndex) timed out waiting for a keypoint slot, proceeding")
            }
            reservedBytes = config.workingFrameBytes * UInt64(
              config.effectiveKeypointMemoryMultiplier(for: type == .earthAligned ? .earth : .sky))
            let wanted = reservedBytes
            reservedBytes = 0
            if wanted > 0 {
                do {
                    try await memoryMonitor.reserveOrCancel(bytes: wanted)
                } catch {
                    // The defer below is not registered yet, so give the slot back here.
                    if heldLimiterSlot { frameGraphBuilder.keypointLimiter.release() }
                    throw error
                }
                reservedBytes = wanted
            }
        }
        defer {
            if heldLimiterSlot { frameGraphBuilder.keypointLimiter.release() }
            if reservedBytes > 0 {
                let toRelease = reservedBytes
                Task { [memoryMonitor] in await memoryMonitor.release(bytes: toRelease) }
            }
        }

        detectionAttempts += 1
        detectionFailures[type] = nil
        do {
            return try await detectFeatures(of: type, alignmentType: alignmentType,
                                            config: config, writingTo: fullPath)
        } catch let error as CancellationError {
            throw error
        } catch {
            detectionFailures[type] = error
            throw error
        }
    }

    private func detectFeatures(
      of type: FrameViewMode,
      alignmentType: AlignmentType,
      config: Config,
      writingTo fullPath: String
    ) async throws -> OCVFeatureSet {
        Log.i("frame \(frameIndex) creating aligned image of type \(type)")
        switch type {
        case .starAligned:
            await frame?.set(state: .starKeypoints)
        case .earthAligned:
            await frame?.set(state: .earthKeypoints)
        default:
            break
        }

        guard let originalFrame = try await imageAccessor.load(
                frameIndex: frameIndex,
                type: .original,
                atSize: .original)
        else {
            throw "frame \(frameIndex) unable to load original frame for keypoint detection"
        }

        if originalFrame.isEmpty { Log.w("EMPTY IMAGE") }

        Log.d("frame \(frameIndex) original frame \(originalFrame.description)")

        var horizonMask: HorizonMask? = nil
        if config.horizonDetectionEnabled {
            horizonMask = try await frame?.loadOrCreateFinalHorizonMask()
            if let horizonMask {
                Log.d("horizon mask \(horizonMask.image.description)")
            }
        }

        Log.d("frame \(frameIndex) finding keypoints of type \(alignmentType)")

        // The gate that used to be here was a call to MemoryMonitor.waitForMemory, which
        // is an empty stub — it never gated anything. Its estimate was also wrong by 4x:
        // the comment claimed ~2.5GB per 42MP frame where the measured figure is 9.9GB.
        // The real reservation is taken by whoever owns this work: the KeypointOp via
        // AsyncOperation, or the selfGating block above.

        let originalFilename = imageAccessor.nameForImage(
          frameIndex: frameIndex, ofType: .original, atSize: .original
        ) ?? "<no name>"
        Log.i("""
              frame \(frameIndex) findFeatures input: \
              original=\(originalFrame.description) \
              originalFile=\(originalFilename) \
              mask=\(horizonMask?.image.description ?? "<none>")
              """)

        // Off the cooperative pool: SIFT detection at full resolution holds a
        // thread for a long time, and the pool cannot grow to replace it.
        let baseMat = originalFrame.mat
        let maskMat = horizonMask?.image.mat
        let featureConfig = config
        let featureIndex = self.frameIndex
        let featureAlignmentType = alignmentType
        let results = try await NativeWork.runUnlessCancelled {
            try ImageAligner.findFeatures(
             baseImage: baseMat,
             frameIndex: Int32(featureIndex),
             matchMethod: .knnLowes,
             mask: maskMat,
             alignmentType: featureAlignmentType,
             maxKeypoints: Int32(featureConfig.alignmentMaxKeypoints),
             writeDebugImages: featureConfig.alignmentWriteDebugImages,
             groundHorizonExtension: Self.groundMaskRamp,
             skyHorizonExtension: Int32(featureConfig.alignmentSkyHorizonExtension),
             baseImageDilateSize: Int32(featureConfig.alignmentBaseImageDilateSize),
             baseImageThresholdValue: Int32(featureConfig.alignmentBaseImageThresholdValue),
             // A scale, not the divisor — `ia_find_features` treats anything >= 1.0 as
             // full resolution and says nothing, so handing it 1.5 would silently detect
             // at full size while keypointFilename named a reduced-scale cache file.
             // Config does the conversion and the clamping in one place.
             detectionScale: featureConfig.keypointDetectionScale,
             // Ignored on the earth branch. Off by default — see
             // Config.useGPUForSIFT's doc comment for why this is a separate,
             // more cautious flag than Config.useGPUForMerge.
             useGPUForSift: featureConfig.useGPUForSIFT,
             // Ignored on the sky branch. Off by default — see
             // Config.useGPUForAKAZE's doc comment.
             useGPUForAKAZE: featureConfig.useGPUForAKAZE
           )
        }
        Log.d("frame \(frameIndex) got \(results.keypointCount) keypoints")

        // Blocking file write of the whole feature set: off the cooperative pool.
        let wrote = await NativeWork.run { results.write(toFilename: fullPath) }
        if wrote {
            Log.d("frame \(frameIndex) wrote results to \(fullPath)")
        } else {
            Log.w("frame \(frameIndex) failed to write results to \(fullPath)")
        }

        // Pre-populate the keypoint cache so neighbor HomographyOps find
        // this frame's features without a disk round-trip.
        await keypointCache.store(results, forFilename: fullPath)

        switch type {
        case .starAligned:
            self.skyKeyPoints = results
        case .earthAligned:
            self.earthKeyPoints = results
        default:
            throw "unknown type \(type)"
        }

        return results
    }

    // MARK: - Aligned Image Creation

    // uses opencv2 for dark ground specific detection logic
    /// `rows`, for a caller that will read only those rows of the image (the final composite reads
    /// the earth from the horizon down): only those rows are merged where the merge can say so, the
    /// rest being the frame's own pixels, and an image made that way is never written to disk at
    /// full size, where something else would load it as a whole one.  An aligned image that already
    /// exists is returned as it is.
    internal func loadOrCreateEarthAlignedImage(
      forceFullSizeSave: Bool = false,
      rows: Range<Int>? = nil
    ) async throws -> WarpedImageResult {
        try await loadOrCreateAlignedImage(
          forceFullSizeSave: forceFullSizeSave,
          of: .earthAligned,
          withFailedType: .failedEarthAligned,
          rows: rows
        )
    }

    // uses opencv2 for SIFT fast, accurate image alignment
    internal func loadOrCreateStarAlignedImage(
      forceFullSizeSave: Bool = false
    ) async throws -> WarpedImageResult {
        try await loadOrCreateAlignedImage(
          forceFullSizeSave: forceFullSizeSave,
          of: .starAligned,
          withFailedType: .failedStarAligned
        )
    }

    // XXX break this up into:
    // - get and save neighbor homography
    // - align neighbors with given homography

    /*

     This method expects homography to have been computed for all neighbors
     and stored in neighborStarHomography or neighborEarthHomography

     */
    private func loadOrCreateAlignedImage(
      forceFullSizeSave: Bool = false,
      of type: FrameViewMode,
      withFailedType failedType: FrameViewMode? = nil,
      rows: Range<Int>? = nil
    ) async throws -> WarpedImageResult {
        var alignmentType: AlignmentType = .sky

        // No gate here either: this was another waitForMemory call, and that function is
        // an empty stub. The reservation for this work belongs to the op that drives it —
        // MergeOp or OutlierOp, at mergeMemoryMultiplier / outlierMemoryMultiplier, which
        // were re-derived to cover exactly this path (it is the dominant cost in both).

        Log.d("frame \(frameIndex) loadOrCreateAlignedImage of type \(type)")

        switch type {
        case .starAligned:
            alignmentType = .sky
        case .earthAligned:
            alignmentType = .earth
        default:
            throw "unable to loadOrCreateAlignedImage of type \(type)"
        }

        let config = await configManager.config()

        // load or create the aligned frame
        if let alignedFrame = try await imageAccessor.load(
             frameIndex: frameIndex,
             type: type,
             atSize: .original
           )
        {
            Log.d("frame \(frameIndex) loaded aligned frame")

            // Only with horizon detection on: FrameGraphBuilder builds no horizon ops
            // without it, so asking here detects and merges a horizon nothing reads.
            // The final mask, as the freshly merged path below hands back: it is the
            // horizon consensus where one applies, and the merged mask otherwise.
            var horizonMask: HorizonMask? = nil
            if config.horizonDetectionEnabled {
                horizonMask = try await frame?.loadOrCreateFinalHorizonMask()
            }
            var results: HomographyResultsCodable? = nil
            switch alignmentType {
            case .earth:
                results = await self.readEarthNeighborHomographyForThisFrame()
                if let results {
                    if let frame {
                        let obs = await frame.getObserver()
                        await obs?.set(earthAlignmentResults: results)
                    }
                }
            case .sky:
                results = await self.readStarNeighborHomographyForThisFrame()
                if let results {
                    if let frame {
                        let obs = await frame.getObserver()
                        await obs?.set(starAlignmentResults: results)
                    }
                }
            default:
                break
            }

            return WarpedImageResult(
              warpedFrame: alignedFrame.mat,
              warpedHorizon: horizonMask?.image.mat
            )
        } else {
            Log.d("frame \(frameIndex) unable to load image of type \(type)")
            // Nothing in the pipeline writes a `.failedStarAligned` or
            // `.failedEarthAligned` image — the types, their config directories and this
            // fallback exist, but the write side was never built, so both directories
            // are always empty.  Ask whether the file is there before trying to load it:
            // unconditionally, this warned twice per frame about an image that cannot
            // exist, which is ~3500 warnings on a 1449 frame sequence and buries the one
            // just below that says the alignment actually gave up.
            if let failedType,
               imageAccessor.imageExists(frameIndex: frameIndex,
                                         ofType: failedType,
                                         atSize: .original)
            {
                if let failedFrame = try await imageAccessor.load(
                     frameIndex: frameIndex,
                     type: failedType,
                     atSize: .original
                   )
                {
                    Log.d("frame \(frameIndex) trying to load image of type \(failedType) because we were unable to load image of type \(type)")
                    var horizonMask: HorizonMask? = nil
                    if config.horizonDetectionEnabled {
                        horizonMask = try await frame?.loadOrCreateFinalHorizonMask()
                    }
                    var results: HomographyResultsCodable? = nil
                    switch alignmentType {
                    case .earth:
                        results = await self.readEarthNeighborHomographyForThisFrame()
                        if let results {
                            if let frame {
                                let obs = await frame.getObserver()
                                await obs?.set(earthAlignmentResults: results)
                            }
                        }
                    case .sky:
                        results = await self.readStarNeighborHomographyForThisFrame()
                        if let results {
                            if let frame {
                                let obs = await frame.getObserver()
                                await obs?.set(starAlignmentResults: results)
                            }
                        }
                    default:
                        break
                    }
                    Log.d("frame \(frameIndex) successfully loaded failed image of type \(failedType)")

                    return WarpedImageResult(
                      warpedFrame: failedFrame.mat,
                      warpedHorizon: horizonMask?.image.mat
                    )
                } else {
                    Log.w("frame \(frameIndex) unable to load image of failed type \(failedType) when missing image of type \(type)")
                }
            }
        }
        // with no saved aligned frame, first load or create the set of aligned frames
        // that we used to create the final aligned frame

        Log.i("frame \(frameIndex) creating aligned image of type \(type)")

        switch type {
        case .starAligned:
            await frame?.set(state: .creatingStarAlignedFrame)
        case .earthAligned:
            await frame?.set(state: .creatingEarthAlignedFrame)
        default:
            break
        }

        guard let originalFrame = try await imageAccessor.load(
                frameIndex: frameIndex,
                type: .original,
                atSize: .original)
        else {
            throw "frame \(frameIndex) unable to load original frame for star alignment"
        }

        if originalFrame.isEmpty { Log.w("EMPTY IMAGE") }

        Log.d("frame \(frameIndex) original frame \(originalFrame.description)")

        var neighbors: [AlignmentNeighborInfo] = []

        for neighborIndex in alignmentFilenames.keys {
            if let filename = self.imageAccessor.nameForImage(
                 frameIndex: neighborIndex,
                 ofType: .original,
                 atSize: .original
               )
            {
                // No keypoints needed here. This is the warp path: the homographies were
                // computed earlier and are passed in, and ia_align_and_median_merge reads
                // only filename, maskFilename and frameIndex off each neighbour — it
                // never touches the keypoints field. Loading them was pinning up to
                // numberAlignedNeighborFrames feature sets per frame in the strong,
                // never-evicted keypointCache for nothing. (The homography path, which
                // does need them, loads them separately.)
                let keypoints: OCVFeatureSet? = nil

                switch alignmentType {
                case .earth:
                    if let maskFilename = self.imageAccessor.nameForImage(
                         frameIndex: neighborIndex,
                         ofType: .horizon,
                         atSize: .original
                       )
                    {
                        neighbors.append(
                          AlignmentNeighborInfo(
                            filename: filename,
                            maskFilename: maskFilename,
                            keypoints: keypoints,
                            frameIndex: Int32(neighborIndex)
                          )
                        )
                    } else {
                        Log.w("frame \(frameIndex) unable to get filename mask original image at frame index \(neighborIndex)")
                    }
                case .sky:
                    neighbors.append(
                      AlignmentNeighborInfo(
                        filename: filename,
                        maskFilename: nil,
                        keypoints: keypoints,
                        frameIndex: Int32(neighborIndex)
                      )
                    )
                default:
                    break
                }
            } else {
                Log.w("frame \(frameIndex) unable to get filename for original image at frame index \(neighborIndex)")
            }
        }

        Log.d("frame \(frameIndex) original frame \(originalFrame.description)")

        var warpedResult: WarpedImageResult? = nil

        let pixelThreshold = await frame?.pixelThreshold ?? 0

        if alignmentType == .earth,
           !config.tripodHeadWasMoving
        {
            Log.d("frame \(frameIndex) not aliging earth, just merging")
            // don't try to align if we're combining not moving earth,
            // just median merge them all

            // This is the heaviest merge in the pipeline: base plus
            // numberStaticNeighborFrames sources, all resident at once unless the
            // config lets it stream (~4.3GB vs a few hundred MB at 42MP).
            // Off the cooperative pool for the same reason as the aligned merge
            // below — this one is bigger still.
            let staticBase = originalFrame
            let staticSources = self.staticNeighbors()
            let staticNeighbors = staticSources.map(\.filename)
            let staticOffsets = staticSources.map { $0.frameIndex - self.frameIndex }
            let staticThreshold = pixelThreshold
            let staticConfig = config
            let staticRows = rows
            // Before the merge, which matches exposure on the ground this mask shows: the
            // static merged horizons.  Without one (detection off) it matches on the whole frame.
            var horizonMask: HorizonMask? = nil
            if config.horizonDetectionEnabled, !staticNeighbors.isEmpty {
                horizonMask = try await frame?.loadOrCreateMergedHorizonMask()
            }
            let staticLevelMask = horizonMask?.image
            // A merge that broke throws and fails the frame.  Nil, or no neighbour at all,
            // is nothing to merge: the fallback below, and its warning.
            let mergedImage = try await NativeWork.run {
                try staticNeighbors.isEmpty ? nil : staticBase.medianMerge(
                  with: staticNeighbors,
                  outlierThreshold: staticThreshold,
                  config: staticConfig,
                  rows: staticRows,
                  frameOffsets: staticOffsets,
                  levelMask: staticLevelMask,
                  levelFromGround: staticLevelMask != nil
                )
            }
            if let mergedImage {
                warpedResult = WarpedImageResult(
                  warpedFrame: mergedImage.mat,
                  warpedHorizon: horizonMask?.image.mat
                )
            }
        } else {
            // tripod head is moving or stars, do full alignment
            var horizonMask: HorizonMask? = nil
            if config.horizonDetectionEnabled {
                Log.d("frame \(frameIndex) calling loadFinalHorizonMask()")
                horizonMask = try await frame?.loadOrCreateFinalHorizonMask()
                if let horizonMask {
                    Log.d("horizon mask \(horizonMask.image.description)")
                }
            }

            Log.d("frame \(frameIndex) doing real alignment for type \(alignmentType)")
            // In-memory first, then the database.  The homography op that ran before
            // this leaves the result in the field, but "no field" is not the same as
            // "no homography": a frame can reach the merge without one — a graph built
            // for a subrange, a resume, an op that was skipped — and the else branch
            // below treats that as nothing to warp by and hands back the unwarped
            // frame, so the merge quietly does not happen.  The read is cheap and it
            // is the same row the op would have written.
            var homography: [Int: MatWrapper]? = nil
            switch type {
            case .starAligned:
                if neighborStarHomography == nil {
                    neighborStarHomography = await readStarNeighborHomographyForThisFrame()
                }
                homography = neighborStarHomography?.mappedHomography()
            case .earthAligned:
                if neighborEarthHomography == nil {
                    neighborEarthHomography = await readEarthNeighborHomographyForThisFrame()
                }
                homography = neighborEarthHomography?.mappedHomography()
            default:
                break
            }
            Log.d("frame \(frameIndex) using homography \(homography as Any)")
            if let homography {
                // Aligning and merging in one call, rather than aligning into an
                // array and merging that, is what keeps this off ten resident
                // frames: the warps never come back here, so each one can be
                // spilled to scratch and released as it is produced. See
                // Config.mergeStreamingThresholdMB for when that engages.
                // Off the cooperative pool.  This is the longest single native
                // call in the run — a full-resolution warp of every neighbour
                // followed by the merge — and holding a cooperative thread for
                // its duration is what starves the async plumbing around it.
                let mergeBase = originalFrame.mat
                let mergeNeighbors = neighbors
                let mergeConfig = config
                let mergeIndex = frameIndex
                // The cloud-aware stage belongs to the star aligned merge alone: this
                // branch also builds the moving-camera earth merge, which must never
                // run it, so the alignment type is checked and not just the flag.
                // It is kept off the ground by the final horizon mask loaded above,
                // nil when horizon detection is off, which makes the whole frame sky.
                let mergeCloudAware = type == .starAligned && mergeConfig.cloudAwareMerge
                // Only the earth merge is ever asked for a band, and only with the star
                // aligned merge's cloud stage out of it.
                let mergeRows = type == .earthAligned ? rows : nil
                let mergeSkyMask = mergeCloudAware ? horizonMask?.image.mat : nil
                // Neighbour ground warped into this frame's sky is no sample for the star
                // merge; `starAlignedHorizonMask` reads the same switch.
                let mergeGroundMask =
                  type == .starAligned && mergeConfig.starMergeExcludesWarpedGround
                  ? horizonMask?.image.mat : nil
                // Exposure is matched on the sky for the star merge and on the ground for
                // the earth merge.
                let mergeLevelMask = horizonMask?.image.mat
                let mergeLevelFromGround = type == .earthAligned
                let mergeCloudDebugDir: String? =
                  mergeCloudAware && mergeConfig.alignmentWriteDebugImages
                  ? mergeConfig.tempOutputPath + "/cloud-debug" : nil
                // Throws when the merge broke, which fails the frame: no output, and a
                // resume tries it again.  Nil is only "nothing to align".
                let result = try await NativeWork.run {
                    try ImageAligner.alignAndMedianMerge(
                      baseImage: mergeBase,
                      baseFrameIndex: Int32(mergeIndex),
                      neighbors: mergeNeighbors,
                      homography: homography,
                      outlierThreshold: mergeConfig.pixelThreshold,
                      includeAll: false,
                      scratchDir: mergeConfig.tempOutputPath,
                      streamingThresholdBytes:
                        Int64(mergeConfig.mergeStreamingThresholdMB) * 1024 * 1024,
                      loadConcurrency: mergeConfig.mergeLoadConcurrency,
                      useGPU: mergeConfig.useGPUForMerge,
                      cloudAware: mergeCloudAware,
                      skyMask: mergeSkyMask,
                      cloudDebugDir: mergeCloudDebugDir,
                      rows: mergeRows,
                      matchExposure: true,
                      levelMask: mergeLevelMask,
                      levelFromGround: mergeLevelFromGround,
                      groundMask: mergeGroundMask
                    )
                }

                if let result {
                    Log.d("frame \(frameIndex) merged \(result.warpCount) aligned neighbors")

                    warpedResult = WarpedImageResult(
                      warpedFrame: result.merged,
                      // XXX still unused downstream, and no longer computed: the
                      // warped neighbour masks were being built and dropped here.
                      warpedHorizon: nil
                    )
                } else {
                    Log.w("frame \(frameIndex) alignment returned no results")
                }
            } else {
                Log.e("frame \(frameIndex) has no \(type) homography, so nothing was " +
                      "warped or merged — the caller gets this frame's own pixels back " +
                      "and whatever it replaces with them will be unchanged")
            }
        }
        Log.i("frame \(frameIndex) got alignment result \(warpedResult as Any) for type \(type)")
        guard let warpedResult else {
            // Only "nothing to align" gets here: a merge that broke has thrown.  Returning
            // the original is the safe answer — it is what the pipeline does with this
            // alignment turned off — but it is not the answer that was asked for, and it
            // is indistinguishable downstream from a merge that found nothing to remove.
            // So say it in the log, and once per run to the user.
            Log.e("frame \(frameIndex) got no \(type) alignment result, " +
                  "falling back to the unaligned original frame")
            await UnalignedFrames.shared.report(frameIndex: frameIndex)
            return WarpedImageResult(
              warpedFrame: originalFrame.mat,
              warpedHorizon: nil
            )
        }

        switch type {
        case .starAligned:
            await frame?.set(state: .creatingStarAlignedFrame)
        case .earthAligned:
            await frame?.set(state: .creatingEarthAlignedFrame)
        default:
            break
        }

        if let aligned = warpedResult.warpedFrame,
           let image = PixelatedImage(mat: aligned)
        {
            Log.i("frame \(frameIndex) writing out a successfully aligned image of type \(type)")
            // A merge of a band of rows is not the aligned image: never at full size, where the
            // next load of it would hand it to something that reads the rest.
            var alignedSizes = await self.alignedImageSizes(forceFullSize: forceFullSizeSave)
            if rows != nil, !forceFullSizeSave { alignedSizes.removeAll { $0 == .original } }
            try await imageAccessor.save(
              image,
              frameIndex: frameIndex,
              as: type,
              atSizes: alignedSizes,
              overwrite: true
            )
        }

        // `warpedHorizon` is only for the caller. It is the merged mask just read back (or the
        // reference that stands in for it), so it is not saved: rewriting it would replace this
        // frame's hard link to the one mask a static sequence shares with a private copy.
        return warpedResult
    }

    // MARK: - Homography I/O

    public func removeNeighborStarHomography() async throws {
        do {
            try await configManager.homographyDatabase.delete(frameIndex: frameIndex, type: .star)
        } catch {
            Log.e("frame \(frameIndex): could not delete star homography: \(error)")
        }
        await invalidateHomographyChain(.star)
        deleteHomographyJSONFile(neighborStarHomographyFilename)
    }

    /// Stores a result. A failure is not the caller's: the database holds on to what it
    /// could not write and warns the user.
    private func persist(_ results: HomographyResultsCodable,
                         type: HomographyDatabase.HomographyType) async -> Bool
    {
        do {
            try await configManager.homographyDatabase.write(frameIndex: frameIndex,
                                                             type: type,
                                                             results: results)
            return true
        } catch {
            Log.w("frame \(frameIndex) unable to persist \(type.rawValue) homography: \(error)")
            return false
        }
    }

    public func readStarNeighborHomographyForThisFrame() async -> HomographyResultsCodable? {
        await readHomographyResults(type: .star)
    }

    public func readEarthNeighborHomographyForThisFrame() async -> HomographyResultsCodable? {
        await readHomographyResults(type: .earth)
    }

    private func readHomographyResults(type: HomographyDatabase.HomographyType) async -> HomographyResultsCodable? {
        let db = configManager.homographyDatabase
        if let result = try? await db.read(frameIndex: frameIndex, type: type) {
            return result
        }
        // Migration path: read legacy JSON file, write to DB, delete the file
        let filename = type == .star ? neighborStarHomographyFilename : neighborEarthHomographyFilename
        guard let result = await readHomographyFromJSONFile(filename) else { return nil }
        // the JSON is the only stored copy until the database has it
        if await persist(result, type: type) {
            deleteHomographyJSONFile(filename)
        }
        return result
    }

    private func readHomographyFromJSONFile(_ filename: String) async -> HomographyResultsCodable? {
        guard let dirname = imageAccessor.dirForImage(ofType: .starAligned, atSize: .original) else {
            return nil
        }
        do {
            let fullPath = "\(dirname)/\(frameIndex)/\(filename)"
            let url = NSURL(fileURLWithPath: fullPath, isDirectory: false) as URL
            // a local file: read it directly, URLSession fails these loads on Linux and can deadlock
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode(HomographyResultsCodable.self, from: data)
        } catch {
            return nil
        }
    }

    private func deleteHomographyJSONFile(_ filename: String) {
        guard let dirname = imageAccessor.dirForImage(ofType: .starAligned, atSize: .original) else { return }
        try? FileManager.default.removeItem(atPath: "\(dirname)/\(frameIndex)/\(filename)")
    }

    public func removeNumberOfAlignedImagesForThisFrameFile() async throws {
        do {
            try await configManager.homographyDatabase.deleteAll(frameIndex: frameIndex)
        } catch {
            Log.e("frame \(frameIndex): could not delete homographies: \(error)")
        }
        await invalidateHomographyChain(.earth)
        await invalidateHomographyChain(.star)
        // Also clean up any legacy JSON files from pre-DB runs
        if let dirname = imageAccessor.dirForImage(ofType: .starAligned, atSize: .original) {
            try? removeFiles(withSuffix: ".json", in: "\(dirname)/\(frameIndex)")
        }
    }

    // MARK: - State forwarding (synchronous hop to the owning frame's executor)

    // Called from within the homography handler closure which is @Sendable and
    // non-isolated, so we can't directly await frame — schedule a fire-and-forget Task.
    nonisolated func set(state: FrameProcessingState) {
        Task {
            await frame?.set(state: state)
        }
    }
}
