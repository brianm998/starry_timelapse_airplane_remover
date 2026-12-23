import Foundation
import SwiftUI
import Cocoa
import StarCore
import logging
import StarCppBridge
import Combine

// UI view class used for each frame
@MainActor @Observable
public class FrameViewModel {

    var reloadID = UUID()

    let config: ConfigManager
    
    init(_ config: ConfigManager, _ frameIndex: Int) {
        self.config = config
        self.frameIndex = frameIndex
        let overrides = config.config().pixelReplacementOverrides
        if let overriddenValue = overrides[frameIndex] {
            self.defaultCleanMethod = overriddenValue
        } else {
            self.defaultCleanMethod = config.config().cleanMethod
        }
    }

    /// The sequence this frame belongs to, told when an edit of the frame fails. Set by `ImageSequenceViewModel`.
    @ObservationIgnored weak var sequence: ImageSequenceViewModel?

    /// False while this frame's original has not been extracted from its video yet.
    var isExtracted = true

    /// This frame's original has come out of its video.
    func originalExtracted() {
        isExtracted = true
        existingImages.insert(.original)
    }

    var existingImages: Set<FrameViewMode> = [] {
        didSet { reportAvailabilityChange(from: oldValue, to: existingImages) }
    }

    /// Told when this frame gains image types (`added`) or loses some (`removed`), so the sequence
    /// can keep one running answer to "which image types does any frame have" instead of asking every
    /// frame each time a view draws. Set by `ImageSequenceViewModel`.
    @ObservationIgnored var onImageAvailabilityChange: ((_ added: Set<FrameViewMode>, _ removed: Bool) -> Void)?

    private func reportAvailabilityChange(from old: Set<FrameViewMode>, to new: Set<FrameViewMode>) {
        let added = new.subtracting(old)
        let removed = !old.subtracting(new).isEmpty
        if !added.isEmpty || removed { onImageAvailabilityChange?(added, removed) }
    }

    /// Every horizon line this frame has, one per kind, sized for its filmstrip thumbnail.
    /// Empty until `refreshHorizonOverlay()` completes, or when the frame has none.
    var horizonOverlays: [HorizonThumbnailOverlay] = []

    /// The same lines for the main frame edit view, in full frame pixel space
    /// (yPerColumn.count == frame.width).  Only the current frame holds them (`isCurrentFrame`):
    /// empty on every other one, and until `refreshFrameHorizonOverlay()` completes.
    var frameHorizonOverlays: [HorizonThumbnailOverlay] = []

    /// The same lines sized to the current grid cell dimensions.  The grid falls back to
    /// `horizonOverlays` until these are ready.  Empty until
    /// `refreshGridHorizonOverlay(width:height:)` completes.
    var gridHorizonOverlays: [HorizonThumbnailOverlay] = []

    /// Monotonically-increasing counter. Each call to refreshHorizonOverlay()
    /// stamps the launched task; only the most-recently-requested result is applied.
    private(set) var horizonOverlayVersion: UInt = 0
    /// The version whose result `horizonOverlays` last took; equals `horizonOverlayVersion` once a refresh is done.
    @ObservationIgnored private(set) var appliedHorizonOverlayVersion: UInt = 0
    private var frameHorizonOverlayVersion: UInt = 0
    private var gridHorizonOverlayVersion: UInt = 0
    
    var frameObserver = FrameObserver()

    var frameState: FrameProcessingState?

    let defaultCleanMethod: CleanMethod

    var cleanMethod: CleanMethod {
        get {
            frameObserver.cleanMethod ?? defaultCleanMethod
        }
    }
    
    var outliersLoaded: OutlierLoadingState = .unloaded

    var outlierLoadIndex = 0 // used to indicate when we've reloaded outliers
    
    private var cancelBag = Set<AnyCancellable>()

    /// Set on the one frame the edit view is showing (`ImageSequenceViewModel.updateFullSizeLinesFrame`).
    /// Its full-size horizon lines are made when it becomes current and dropped when it stops being:
    /// eight bytes a column per line, too much to hold for every frame of a long sequence.
    var isCurrentFrame: Bool = false {
        didSet {
            guard isCurrentFrame != oldValue else { return }
            if isCurrentFrame {
                refreshFrameHorizonOverlay()
            } else {
                frameHorizonOverlayVersion &+= 1   // a load still in flight is for nobody now
                if !frameHorizonOverlays.isEmpty { frameHorizonOverlays = [] }
            }
        }
    }

    /// Whether this frame's image file is on disk.  Replaceable so a test can see which thread asks.
    @ObservationIgnored var imageExists: @Sendable (ImageAccessor, Int, FrameViewMode) -> Bool = {
        $0.imageExists(frameIndex: $1, ofType: $2, atSize: .original)
    }

    var isPendingHorizonRefinement: Bool = false

    /// Aligned images this frame can build on demand: its homographies exist even though, in
    /// the default mode, the full-size aligned TIFFs are never written.
    var producibleImages: Set<FrameViewMode> = [] {
        didSet { reportAvailabilityChange(from: oldValue, to: producibleImages) }
    }

    func refreshProducibleImages() async {
        guard let frame else { return }
        var producible: Set<FrameViewMode> = []
        for type in [FrameViewMode.starAligned, .earthAligned] {
            if await frame.canProduceAlignedImage(of: type) { producible.insert(type) }
        }
        producibleImages = producible
    }

    func hasImage(type: FrameViewMode) -> Bool {
        existingImages.contains(type) || producibleImages.contains(type)
    }
    
    let frameIndex: Int

    func saved(
      image: PixelatedImage,
      ofType type: FrameViewMode,
      atSize size: ImageDisplaySize)
    {
        existingImages.insert(type)
        // a new picture of this frame and size: the loader drops what it holds and loads it again
        if let path = frame?.imageAccessor.nameForImage(frameIndex: frameIndex, ofType: type, atSize: size) {
            FrameImageLoader.shared.invalidate(path: path)
        }
        if size == .preview {
            reloadID = UUID()
        }
    }
    
    var frame: FrameAirplaneRemover? {
        didSet {
            //        Log.d("frame \(frameIndex) set frame to \(String(describing: frame))")

            // Opening a sequence sets each frame's `.frame` twice (once directly, once through
            // the frame check closure); the second set has nothing new to do.
            if let old = oldValue, let frame, old === frame { return }
            cancelBag.removeAll()
            // What is on disk is surveyed off the main actor by `ImageSequenceViewModel.refresh(frame:)`,
            // which `append(frame:)` runs for every frame.
            if let frame {
                Task { await self.refreshProducibleImages() }
                Task.detached {
                    await frame.set(observer: self.frameObserver)
                    // counts only: full groups load for the frames near the current one
                    // (ImageSequenceViewModel.updateOutlierWindow)
                    await frame.loadOutlierCountsFromSummary()
                    Task { @MainActor in
                        self.refreshHorizonOverlay()
                        self.refreshFrameHorizonOverlay()   // only if current
                    }
                }
            }
        }
    }

    // optional to distinguish between not loaded and empty list
    var outlierViews: [OutlierGroupViewModel]?
    var loadingOutlierViews: Bool = false

    var trashImage: Image?
    var loadingTrashViews: Bool = false

    // images for all outliers too small to have their own UI views
    var positiveOutlierImage: Image?
    var negativeOutlierImage: Image?
    
    /// The path of this frame's picture; string work only, no file access.
    private func picturePath(type: FrameViewMode, size: ImageDisplaySize) -> String? {
        frame?.imageAccessor.nameForImage(frameIndex: frameIndex, ofType: type, atSize: size)
    }

    /// Makes the picture at a smaller size from the original, as the loader finds it missing.
    private func queuePreview(type: FrameViewMode, size: ImageDisplaySize) {
        guard let frame = self.frame else { return }
        Task {
            let op = PreviewOp(
              frameView: self,
              imageAccessor: frame.imageAccessor,
              frameIndex: frame.frameIndex,
              type: type,
              size: size,
              // A preview loads the full-resolution image to downscale it;
              // without a unit the .preview multiplier gates nothing.
              rawImageBytes: await frame.configManager.config().workingFrameBytes
            ) { errorString in
                Log.e("frame \(frame.frameIndex) unable to create \(size) image: \(errorString)")
            }
            op.queuePriority = .veryHigh
            await frameGraphBuilder.add(operation: op)
        }
    }

    @ViewBuilder
    public var thumbnailImage: some View {
        LoaderPicture(
          path: picturePath(type: .original, size: .thumbnail),
          failure: .thumbnail,
          resizable: false,
          reloadToken: reloadID,
          onMissing: { [weak self] in self?.queuePreview(type: .original, size: .thumbnail) })
    }

    @ViewBuilder
    public func previewImage(type: FrameViewMode) -> some View {
        LoaderPicture(
          path: picturePath(type: type, size: .preview),
          failure: .preview(type.longName),
          reloadToken: reloadID,
          onMissing: { [weak self] in self?.queuePreview(type: type, size: .preview) })
    }

    /// The path of this frame's picture of `type` at `size`, for views that load it themselves.
    func imagePath(type: FrameViewMode, size: ImageDisplaySize) -> String? {
        picturePath(type: type, size: size)
    }

    // puts view outliers into the trash
    public func dumpInTrash(between selectionStart: CGPoint,
                              and end_location: CGPoint)
    {
        let gestureBounds = BoundingBox(between: selectionStart, and: end_location)

        var newOutlierViews: [OutlierGroupViewModel] = []
        var trash: [OutlierGroup] = []

        outlierViews?.forEach() { group in
            if !gestureBounds.contains(other: group.bounds) {
                newOutlierViews.append(group)
            } else {
                trash.append(group.group)   
            }
        }
        self.outlierViews = newOutlierViews

        if let frame {
            writeTrash(trash, of: frame)
        }
    }

    // puts view outliers into the trash
    public func dumpInTrash(_ badGroup: OutlierGroup) {
        var newOutlierViews: [OutlierGroupViewModel] = []
        var trash: [OutlierGroup] = []

        outlierViews?.forEach() { group in
            if group.group.id == badGroup.id {
                trash.append(group.group)   
            } else {
                newOutlierViews.append(group)
            }
        }
        self.outlierViews = newOutlierViews

        if let frame {
            writeTrash(trash, of: frame)
        }
    }

    private func writeTrash(_ trash: [OutlierGroup], of frame: FrameAirplaneRemover) {
        let sequence = self.sequence
        Task.detached(priority: .userInitiated) {
            await runOutlierEdit(frameIndex: frame.frameIndex, reportingTo: sequence) {
                await frame.getOutlierGroups()?.dumpInTrash(trash)
                await self.computeSmallOutlierImage()
                await self.computeTrashImage()
                await frame.updateCombineSubjects()
                try await frame.getOutlierGroups()?.writeOutliersBinary(to: frame.outliersDirname)
            }
        }
    }

    // pulls outliers out of the trash into the view
    public func extractDust(between selectionStart: CGPoint,
                            and end_location: CGPoint)
    {
        let gestureBounds = BoundingBox(between: selectionStart, and: end_location)

        if let frame {
            let sequence = self.sequence
            Task.detached(priority: .userInitiated) {
                await runOutlierEdit(frameIndex: frame.frameIndex, reportingTo: sequence) {
                    let _ = try await frame.promoteDust(in: gestureBounds)

                    await self.computeSmallOutlierImage()
                    // update the trash image
                    await self.computeTrashImage()

                    await self.setOutlierGroups()
                    await frame.updateCombineSubjects()
                }
            }
        }
    }


    /// Draw [pixels] into a grey + alpha overlay of a [width] x [height] image, skipping any outside it
    /// (saved outliers can come from a larger image than the current one).
    nonisolated static func overlay(_ pixels: Set<SortablePixel>, into array: inout [UInt8], width: Int, height: Int) {
        for pixel in pixels {
            guard pixel.x >= 0, pixel.x < width, pixel.y >= 0, pixel.y < height else { continue }
            let index = 2*(pixel.y*width+pixel.x)
            guard index+1 < array.count else { continue }
            array[index] = UInt8(min(pixel.uInt16Value/0xFF, UInt16(UInt8.max)))
            array[index+1] = 0xFF // make it visible
        }
    }

    func computeSmallOutlierImage() {
        guard let frame else {
            Log.w("cannot compute small outlier image with no frame reference")
            return
        }
        /*
         _Much_ better UI performance when outliers smaller than a threshold of
         around 40 pixels are not presented in the UI separate from these images

         compute here two images which are similar to the trash image,
         but instead contain all outliers smaller than a given threshold.
         One image for outliers we will paint, the other for outliers we will not.
         each is a monochrome image, can be displayed in the view layer as colored.

         XXX

         still need to:

         - make the hardcoded '40' value here in in FrameEditView a runtime UI config

         */
        
        let width  = Int(frame.width)
        let height = Int(frame.height)
        Task.detached(priority: .userInitiated) {
            var positiveOutlierArray = [UInt8](repeating: 0, count: 2*width*height)
            var negativeOutlierArray = [UInt8](repeating: 0, count: 2*width*height)
            if let outlierGroups = await frame.getOutlierGroups() {
                for group in await outlierGroups.getMembers().values {
                    if group.size <= 40 { // XXX sync with same value @ FrameEditView:139
                        if let shouldRemove = await group.shouldRemove(),
                           shouldRemove.willRemove
                      {
                            FrameViewModel.overlay(group.pixelSet, into: &positiveOutlierArray, width: width, height: height)
                        } else {
                            FrameViewModel.overlay(group.pixelSet, into: &negativeOutlierArray, width: width, height: height)
                        }
                    }
                }
            }

            if let dataProvider = CGDataProvider(data: positiveOutlierArray.data as CFData),
               let image = CGImage(width: width,
                                   height: height,
                                   bitsPerComponent: 8,
                                   bitsPerPixel: 16,
                                   bytesPerRow: 2*width,
                                   space: CGColorSpaceCreateDeviceGray(),
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                   provider: dataProvider,
                                   decode: nil,
                                   shouldInterpolate: false,
                                   intent: .defaultIntent)
            {
                let nsImage = NSImage(cgImage: image, size: .zero)
                let swiftUIImage = Image(nsImage: nsImage)
                await MainActor.run {
                    self.positiveOutlierImage = swiftUIImage
                }
            }

            if let dataProvider = CGDataProvider(data: negativeOutlierArray.data as CFData),
               let image = CGImage(width: width,
                                   height: height,
                                   bitsPerComponent: 8,
                                   bitsPerPixel: 16,
                                   bytesPerRow: 2*width,
                                   space: CGColorSpaceCreateDeviceGray(),
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                   provider: dataProvider,
                                   decode: nil,
                                   shouldInterpolate: false,
                                   intent: .defaultIntent)
            {
                let nsImage = NSImage(cgImage: image, size: .zero)
                let swiftUIImage = Image(nsImage: nsImage)
                await MainActor.run {
                    self.negativeOutlierImage = swiftUIImage
                }
            }
        }
    }
    
    func computeTrashImage() {
        guard let frame else {
            Log.w("cannot compute trash image with no frame reference")
            return
        }
        // write an image from all of the trash, as there can be too much trash
        // to make each particle an outlier view 
        let width  = Int(frame.width)
        let height = Int(frame.height)
        Log.d("computing trash image for frame \(frame.frameIndex)")
        Task.detached(priority: .userInitiated) {
            var trashArray = [UInt8](repeating: 0, count: 2*width*height)
            if let outlierGroups = await frame.outlierGroupTrashList() {
                Log.d("frame \(frame.frameIndex) has \(outlierGroups.count) trash groups")
                for group in outlierGroups {
                    FrameViewModel.overlay(group.pixelSet, into: &trashArray, width: width, height: height)
                }
            } else {
                Log.d("frame \(frame.frameIndex) has NO outliers :(")
            }

            Log.d("computed trash image for frame \(frame.frameIndex)")
            if let dataProvider = CGDataProvider(data: trashArray.data as CFData),
               let image = CGImage(width: width,
                                   height: height,
                                   bitsPerComponent: 8,
                                   bitsPerPixel: 16,
                                   bytesPerRow: 2*width,
                                   space: CGColorSpaceCreateDeviceGray(),
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                   provider: dataProvider,
                                   decode: nil,
                                   shouldInterpolate: false,
                                   intent: .defaultIntent)
            {
                let nsImage = NSImage(cgImage: image, size: .zero)
                let swiftUIImage = Image(nsImage: nsImage)
                await MainActor.run {
                    Log.d("set trash image for frame \(frame.frameIndex)")
                    self.trashImage = swiftUIImage
                }
            }
        }
    }
    
    func refreshHorizonOverlay() {
        guard let frame else {
            horizonOverlays = []
            return
        }
        let tw = config.config().thumbnailWidth
        let th = config.config().thumbnailHeight
        horizonOverlayVersion &+= 1
        let version = horizonOverlayVersion
        let imageExists = self.imageExists
        Task.detached(priority: .utility) {
            // A painted reference (the sequence's reference.tiff, or this frame's own) can be saved
            // long after the frame was surveyed, and every such save comes through here.
            let hasUserHorizon = imageExists(frame.imageAccessor, frame.frameIndex, .userHorizon)
            let overlays = await frame.loadHorizonThumbnailOverlays(
                thumbnailWidth:  tw,
                thumbnailHeight: th
            )
            await MainActor.run {
                guard self.horizonOverlayVersion == version else { return }
                if hasUserHorizon { self.existingImages.insert(.userHorizon) }
                // lines are drawn by HorizonLinesCanvas; the picture underneath did not change
                self.horizonOverlays = overlays
                self.appliedHorizonOverlayVersion = version
            }
        }
    }

    /// This frame's horizon lines changed on disk (`ImageAccessor.horizonChangedClosure`): draw
    /// them again, wherever they are drawn.  A burst — a mask written at two sizes, a consensus
    /// line and its image — is one reload, a quarter of a second after it starts; each reload
    /// decodes the frame's masks, so a grid set nothing has asked for stays unmade, and the
    /// frame-size set is made only for the current frame.
    func horizonLinesChanged() {
        guard !horizonReloadScheduled else { return }
        horizonReloadScheduled = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            horizonReloadScheduled = false
            refreshHorizonOverlay()
            refreshFrameHorizonOverlay()
            if let gridOverlaySize {
                refreshGridHorizonOverlay(width: gridOverlaySize.width, height: gridOverlaySize.height)
            }
        }
    }

    private var horizonReloadScheduled = false

    /// The size `gridHorizonOverlays` was last made at, to remake them at when the lines change.
    private var gridOverlaySize: (width: Int, height: Int)? = nil

    /// Does nothing unless this is the current frame.
    func refreshFrameHorizonOverlay() {
        guard isCurrentFrame else { return }
        guard let frame else {
            frameHorizonOverlays = []
            return
        }
        let fw = frame.width
        let fh = frame.height
        frameHorizonOverlayVersion &+= 1
        let version = frameHorizonOverlayVersion
        Task.detached(priority: .utility) {
            let overlays = await frame.loadHorizonThumbnailOverlays(
                thumbnailWidth:  fw,
                thumbnailHeight: fh
            )
            await MainActor.run {
                guard self.frameHorizonOverlayVersion == version else { return }
                self.frameHorizonOverlays = overlays
            }
        }
    }

    /// Regenerate the horizon overlay at the given pixel dimensions for accurate
    /// grid-cell display. Does NOT bump reloadID so the preview image is not re-fetched.
    func refreshGridHorizonOverlay(width: Int, height: Int) {
        gridOverlaySize = (width, height)
        guard let frame else {
            gridHorizonOverlays = []
            return
        }
        gridHorizonOverlayVersion &+= 1
        let version = gridHorizonOverlayVersion
        Task.detached(priority: .utility) {
            let overlays = await frame.loadHorizonThumbnailOverlays(
                thumbnailWidth:  width,
                thumbnailHeight: height
            )
            await MainActor.run {
                guard self.gridHorizonOverlayVersion == version else { return }
                self.gridHorizonOverlays = overlays
            }
        }
    }

    /// Load this frame's full outlier groups and build their views.
    func loadFullOutliers() async {
        guard let frame else { return }
        try? await frame.loadOutliers(loadOnly: true)
        if outlierViews == nil {
            await setOutlierGroups()
        }
    }

    /// Drop this frame's full outlier groups and the views built from them, unless it has an unsaved
    /// edit. Counts stay. Returns whether the groups were released.
    @discardableResult
    func unloadFullOutliers() async -> Bool {
        guard let frame else { return false }
        if await frame.getOutlierGroups() == nil {
            // groups already gone (released elsewhere): drop the views that outlived them
            if outlierViews != nil, !(await frame.hasChanges()) { outlierViews = nil }
            return false
        }
        guard await frame.releaseOutlierGroups() else { return false }
        outlierViews = nil
        trashImage = nil
        positiveOutlierImage = nil
        return true
    }

    func setOutlierGroups(forced: Bool = false) async {
        guard let frame else {
            Log.w("cannot set outlier groups with no frame reference")
            return
        }
        Task.detached(priority: .userInitiated) {
            let outlierGroups = await frame.outlierGroupList()
            if let outlierGroups {
                Log.d("got \(outlierGroups.count) groups for frame \(frame.frameIndex)")
                var newOutlierGroups: [OutlierGroupViewModel] = []
                for group in outlierGroups {
                    // testImage() is an 8-bit mask, one byte per pixel of the group's box.  It used to fill a
                    // 64-bit-per-pixel buffer with unchecked offsets (a pixel outside the group's bounds
                    // wrote past the buffer), which is the likely source of the heap corruption once
                    // noted here; the offsets are now bounds-checked.
                    if let cgImage = await group.testImage() {
                        var size = CGSize()
                        size.width = CGFloat(cgImage.width)
                        size.height = CGFloat(cgImage.height)
                        let outlierImage = NSImage(cgImage: cgImage, size: size)
                        
                        let groupView = await OutlierGroupViewModel(viewModel: self,
                                                                    group: group,
                                                                    name: group.id,
                                                                    bounds: group.bounds,
                                                                    image: outlierImage)
                        newOutlierGroups.append(groupView)
                    } else {
                        Log.e("frame \(frame.frameIndex) outlier group no image")
                    }
                }
                
                let foo = newOutlierGroups
                await MainActor.run {
                    self.outlierViews = foo
                    if !forced { self.outlierLoadIndex += 1 }
                }
            } else {
                // need to load outliers, we don't have any
            }
        }
    }
    
}



