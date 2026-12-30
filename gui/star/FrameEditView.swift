import SwiftUI
import StarCore
import logging

/// How the edit view zooms, the same as the desktop's `FrameTransform`.  A zoom is a scale: 1 is one image pixel per point.
enum FrameZoom {
    /// The scale at which all of `content` is inside `view`: whichever of width and height runs out first.
    static func fit(view: CGSize, content: CGSize) -> CGFloat {
        guard view.width > 0, view.height > 0, content.width > 0, content.height > 0 else { return 1 }
        return min(view.width / content.width, view.height / content.height)
    }

    /// The zoom after the view changes size: it stays as far above fit as it was (at fit it stays at fit), inside the new limits.
    static func resized(_ scale: CGFloat, oldFit: CGFloat, newFit: CGFloat, max maxScale: CGFloat) -> CGFloat {
        guard oldFit > 0 else { return newFit }
        return min(max(scale / oldFit * newFit, newFit), max(maxScale, newFit))
    }

    /// A double-click: from fit to 100% (or as close as the limits allow), and from anything closer in back to fit.
    static func doubleClicked(_ scale: CGFloat, fit: CGFloat, max maxScale: CGFloat) -> CGFloat {
        if scale > fit * 1.001 { return fit }
        return min(max(1, fit), max(maxScale, fit))
    }

    /// The scale after turning a wheel `notches` with Command held: up is in, 10% a notch.
    static func wheeled(_ scale: CGFloat, notches: CGFloat, fit: CGFloat, max maxScale: CGFloat) -> CGFloat {
        min(max(scale * pow(1.1, notches), fit), max(maxScale, fit))
    }
}

// the view for when the user wants to edit what outlier groups are painted and not

actor ArrayActor<T> {
    private var elements: [T] = []
    
    public func getElements() -> [T] { elements }
    public func append(_ element: T) { elements.append(element) }
}

struct FrameEditView: View {
    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel
    @Environment(ViewModel.self) var topViewModel: ViewModel
    @Environment(\.openWindow) private var openWindow

    // this one is optional, but it's passed as non-optional below
    @State private var currentZoomScale: CGFloat? = nil

    /// Owned here so both `HorizonPainterView` (canvas, scaled) and
    /// `HorizonPainterToolbarView` (toolbar, screen-sized) share the same state.
    @State private var horizonPaintState: HorizonPaintState? = nil

    var body: some View {
        // wrap the frame view with a zoomable view
        GeometryReader { geometry in
            // this is to account for the outlier arrows on the sides of the frame
            let outlierArrowLength = self.viewModel.frameWidth/self.viewModel.outlierArrowLength
            
            let contentSize = CGSize(width: viewModel.frameWidth+outlierArrowLength*2,
                                     height: viewModel.frameHeight+outlierArrowLength*2)
            let min = FrameZoom.fit(view: geometry.size, content: contentSize)
            let full_max = viewModel.maxZoomScale
            let max = min < full_max ? full_max : min

            Group {
                if let scale = currentZoomScale {
                    ZoomableView(
                      size: contentSize,
                      min: min,
                      max: max,
                      showsIndicators: true,
                      currentScale: Binding( // pass the optional currentZoomState
                        get: { scale },      // as not optional
                        set: { currentZoomScale = $0 }
                      )
                    ) {
                        self.imageView
                    }
                      .onAppear {
                          viewModel.minZoomScale = min
                          if viewModel.maxZoomScale < min {
                              viewModel.maxZoomScale = min
                          }
                      }
                      .onChange(of: geometry.size) { oldSize, newSize in
                          Log.i("onChange(of: geometry.size \(newSize))")
                          let newFit = FrameZoom.fit(view: newSize, content: contentSize)
                          if let currentZoomScale {
                              let resized = FrameZoom.resized(currentZoomScale,
                                                              oldFit: FrameZoom.fit(view: oldSize, content: contentSize),
                                                              newFit: newFit, max: viewModel.maxZoomScale)
                              viewModel.minZoomScale = newFit
                              viewModel.maxZoomScale = Swift.max(viewModel.maxZoomScale, newFit)
                              withAnimation(.none) { self.currentZoomScale = resized }
                          }
                      }
                      .onChange(of: currentZoomScale) {
                          Log.i("onChange(of: currentZoomScale \(String(describing: currentZoomScale)))")
                          if let currentZoomScale {
                              viewModel.currentZoomScale = currentZoomScale
                          }
                      }
                      .onChange(of: viewModel.currentZoomScale) {
                          Log.i("onChange(of: viewModel.currentZoomScale \(viewModel.currentZoomScale))")
                          currentZoomScale = viewModel.currentZoomScale
                      }
                      .onChange(of: viewModel.selectionMode) {
                          topViewModel.refreshCursor()
                      }
                      .onChange(of: viewModel.currentIndex) { oldValue, _ in
                          // add any changes the user may have made to the save queue
                          if oldValue >= 0,
                             oldValue < self.viewModel.frames.count
                          {
                              let frameView = self.viewModel.frames[oldValue]
                              Task {
                                  if let frameToSave = frameView.frame,
                                     await frameToSave.hasChanges()
                                  {
                                      await MainActor.run {
                                          self.viewModel.saveToFile(frame: frameToSave) {
                                              Log.d("saving frame \(frameToSave.frameIndex)")
                                              // await MainActor.run {
                                              await self.viewModel.refresh(frame: frameToSave)
                                              // }
                                          }
                                      }
                                  }
                              }
                          }
                      }
                } else {
                    Color.clear // placeholder for until we know the geometry
                      .onAppear {
                          // Sync viewModel.currentZoomScale before the ZoomableView
                          // first appears, so the imageView's horizon-overlay Canvas
                          // (which reads viewModel.currentZoomScale to compute a
                          // zoom-compensated lineWidth) renders correctly on the
                          // very first frame instead of using the stale default of 1.
                          currentZoomScale = min
                          viewModel.currentZoomScale = min
                      }
                }
            }
        }
        // ── Horizon-painter toolbar ───────────────────────────────────────
        // Placed here, *outside* the GeometryReader / ZoomableView, so it
        // renders at screen coordinates and is never scaled down with the image.
        .overlay(alignment: .bottom) {
            if viewModel.isShowingHorizonPainter, let ps = horizonPaintState {
                HorizonPainterToolbarView(paintState: ps)
            }
        }
        // ── Startup-mode instructions overlay ────────────────────────────
        .overlay(alignment: .top) {
            if viewModel.isShowingHorizonPainter,
               viewModel.horizonPainterMode == .startup
            {
                HorizonPainterStartupInstructionsView()
            }
        }
        // Create a fresh HorizonPaintState whenever the painter is opened,
        // and discard it when closed.
        .onChange(of: viewModel.isShowingHorizonPainter) { _, isShowing in
            UITestTrace.note("painter \(isShowing ? "opened" : "closed")")
            if isShowing {
                loadHorizonPainterForCurrentFrame()
            } else {
                horizonPaintState = nil
            }
        }
        // The painter can also be open before this view exists: re-opening a sequence whose
        // horizon selection was never finished puts it up while the window is still showing
        // the initial view (`resumeStartupHorizonSelectionIfUnfinished`).  There is no
        // change for `onChange` to see in that case, so the paint state has to be built
        // here or the toolbar draws over nothing.
        .onAppear {
            UITestTrace.note("editview appear painter=\(viewModel.isShowingHorizonPainter) state=\(horizonPaintState != nil)")
            if viewModel.isShowingHorizonPainter, horizonPaintState == nil {
                loadHorizonPainterForCurrentFrame()
            }
        }
        // During the startup moving-horizon flow the user advances through evenly-spaced
        // frames. Reset the painter state each time the frame changes so the user gets a
        // clean canvas for each new horizon.
        // The same goes for a frame the user moved to by hand: the paint state belongs to the
        // frame it was made on.  Frames moved to after paint has started only get here once
        // the user has confirmed (see `ImageSequenceViewModel.currentIndex`).
        .onChange(of: viewModel.currentIndex) { _, _ in
            guard viewModel.isShowingHorizonPainter else { return }
            resetPaintStateForCurrentFrame()
        }
        .onChange(of: horizonPaintState?.hasStrokes ?? false) { _, started in
            viewModel.horizonPaintingStarted = started
        }
        .alert(localized("ui.horizon_change_frame.title"),
               isPresented: Binding(get: { viewModel.pendingHorizonFrameChange != nil },
                                    set: { if !$0 { viewModel.cancelHorizonFrameChange() } }))
        {
            Button(localized("ui.horizon_change_frame.confirm"), role: .destructive) {
                viewModel.confirmHorizonFrameChange()
            }
            Button(localized("ui.horizon_change_frame.keep"), role: .cancel) {}
        } message: {
            Text(localized("ui.horizon_change_frame.message",
                           (viewModel.pendingHorizonFrameChange ?? 0) + 1))
        }
    }

    /// Creates a fresh `HorizonPaintState` for the current frame and loads any
    /// existing reference horizon, transitioning straight to refinement if found.
    private func loadHorizonPainterForCurrentFrame() {
        let ps = HorizonPaintState(
            viewWidth:  viewModel.frameWidth,
            viewHeight: viewModel.frameHeight
        )
        ps.isErasing = viewModel.horizonPainterIsErasing
        ps.setPhase(.computing)
        horizonPaintState = ps
        loadHorizonReferenceInto(ps)
    }

    /// Resets the existing `HorizonPaintState` in place for the next frame in the
    /// startup multi-frame flow.  Preserves `brushRadius` so the user's tool
    /// setting carries over, and keeps the same instance reference so SwiftUI
    /// does not re-register keyboard shortcuts bound to the painter view.
    private func resetPaintStateForCurrentFrame() {
        guard let ps = horizonPaintState else {
            loadHorizonPainterForCurrentFrame()
            return
        }
        ps.resetForNewFrame()   // clears paint data, preserves brushRadius, sets .computing
        loadHorizonReferenceInto(ps)
    }

    /// Async-loads the saved horizon reference for the current frame into `ps`.
    ///
    /// The load outliving what it was started for is a real case: the startup flow reuses
    /// one paint state across every frame, and Reset restarts the session in place, so a
    /// slow load can return to find the state it was for already gone.  Writing to it then
    /// would put one frame's saved horizon on another frame, or drag a state the user has
    /// just reset back into refinement.  `sessionGeneration` says whether that happened.
    private func loadHorizonReferenceInto(_ ps: HorizonPaintState) {
        let frameView = viewModel.currentFrameView
        let w = Int(viewModel.frameWidth)
        let h = Int(viewModel.frameHeight)
        let session = ps.sessionGeneration

        let frameIndex = frameView.frameIndex
        let source = viewModel.frameSource

        UITestTrace.note("painter load f=\(frameIndex) s=\(session) computing")
        Task { @MainActor in
            // A frame the video has not given up yet has nothing to paint on or to load a horizon for: wait for it, still "computing"
            // and out of reach (the wait panel is over it), rather than starting a session on a blank frame that the frame's arrival
            // would then run detection into.
            if let source, !source.isAvailable(frameIndex) {
                try? await source.waitUntilAvailable(frameIndex)
                guard ps.isCurrentSession(session) else {
                    UITestTrace.note("painter s=\(session) stale after wait")
                    return
                }
            }
            guard let frame = frameView.frame else {
                UITestTrace.note("painter s=\(session) no frame, current=\(ps.isCurrentSession(session)) (bandSelection if so)")
                if ps.isCurrentSession(session) { ps.setPhase(.bandSelection) }
                return
            }
            let existingY = try? await frame.loadBestExistingHorizonAsViewY(
                viewWidth:  w,
                viewHeight: h
            )
            guard ps.isCurrentSession(session) else {
                UITestTrace.note("painter s=\(session) stale after load")
                return
            }
            UITestTrace.note("painter s=\(session) \(existingY == nil ? "bandSelection" : "existing horizon")")
            if let existingY {
                let margin = max(50, h / 10)
                ps.loadExistingHorizon(existingY, margin: margin)
            } else {
                ps.setPhase(.bandSelection)
            }
        }
    }

    var imageView: some View {
        ZStack() {
            // the main image shown

            FrameEditImageView(frameViewModel: viewModel.frames[viewModel.currentIndex])
              .frame(width: viewModel.frameWidth, height: viewModel.frameHeight)

            // this is the selection overlay
            if let selectionStart = viewModel.selectionStart,
               let selectionEnd = viewModel.selectionEnd
            {
                let width = abs(selectionStart.x-selectionEnd.x)
                let height = abs(selectionStart.y-selectionEnd.y)

                let drag_x_offset = selectionEnd.x > selectionStart.x ? selectionStart.x : selectionEnd.x
                let drag_y_offset = selectionEnd.y > selectionStart.y ?  selectionStart.y : selectionEnd.y

                Rectangle()
                  .fill(viewModel.selectionColor.opacity(0.2))
                  .overlay(
                    Rectangle()
                      .stroke(style: StrokeStyle(lineWidth: 2))
                      .foregroundColor(viewModel.selectionColor.opacity(0.8))
                  )
                  .frame(width: width, height: height)
                  .offset(x: drag_x_offset - CGFloat(viewModel.frameWidth/2) + width/2,
                          y: drag_y_offset - CGFloat(viewModel.frameHeight/2) + height/2)
            }

            // Horizon line overlay — drawn when the right-panel toggle is on.
            // Uses full-frame-resolution yPerColumn so coordinates map 1:1 to
            // frame pixels. lineWidth is scaled by 1/zoom so the stroke stays
            // a constant visual thickness regardless of zoom level.
            if viewModel.userPreferences.showHorizonOnMainView ?? false {
                let frameView = viewModel.frames[viewModel.currentIndex]
                HorizonLinesCanvas(
                  overlays: frameView.frameHorizonOverlays,
                  visibleKinds: viewModel.userPreferences.visibleHorizonLineKinds,
                  isPendingRefinement: frameView.isPendingHorizonRefinement,
                  lineWidth: 4 / viewModel.currentZoomScale)
                .frame(width: viewModel.frameWidth, height: viewModel.frameHeight)
            }

            // Horizon painter canvas — overlaid at image coordinates so that
            // view-space brush strokes map directly to image pixels.
            // The toolbar is rendered outside the ZoomableView (see .overlay
            // in body) so it is never scaled down with the image.
            if viewModel.isShowingHorizonPainter, let ps = horizonPaintState {
                HorizonPainterView(paintState: ps)
                    .frame(width: viewModel.frameWidth, height: viewModel.frameHeight)
                    .transition(.opacity)
            }
        }
        //.highPriorityGesture(self.selectionDragGesture)
          .simultaneousGesture(self.selectionDragGesture, including: Self.selectionDragMask(painterShowing: viewModel.isShowingHorizonPainter))
          .cursor(self.currentCrosshairCursor)
    }

    /// While the painter is up only the selection drag is turned off (`.subviews`). `.none` would also turn off every gesture
    /// below it, the painter's own drag among them.
    nonisolated static func selectionDragMask(painterShowing: Bool) -> GestureMask {
        painterShowing ? .subviews : .all
    }

    func currentCrosshairCursor() -> NSCursor {
        switch viewModel.selectionMode {
        case .remove:
            .removeCrosshair
        case .keep:
            .keepCrosshair
        case .shovel:
            .shovelCrosshair
        case .razor:
            .razorCrosshair
            
        case .trash:
            .deleteTrashCrosshair
            
        case .removeFromTrash:
            .extractTrashCrosshair
        case .information:
            .infoCrosshair

        case .multi:
            .multiCrosshair

        case .none:
            .arrow
        }
    }
    
    var currentPointingCursor: NSCursor {
        switch viewModel.selectionMode {
        case .remove:
            .removePointing
        case .keep:
            .keepPointing
        case .shovel:
            .shovelPointing
        case .razor:
            .razorPointing
            
        case .trash:
            .deleteTrashPointing
            
        case .removeFromTrash:
            .extractTrashPointing
        case .information:
            .infoPointing

        case .multi:
            .multiPointing

        case .none:
            .arrow
        }
    }
    
    @State private var isDragging = false
    
    var selectionDragGesture: some Gesture {
        DragGesture()
          .onChanged { gesture in
              if !isDragging { UITestTrace.note("drag changed outliers=\(viewModel.currentFrameUsesOutliers)") }
              guard viewModel.currentFrameUsesOutliers else { return }
              let location = gesture.location
              if !isDragging { UITestTrace.note("drag start \(UITestTrace.point(gesture.startLocation)) now \(UITestTrace.point(location)) mode=\(viewModel.selectionMode)") }
              if !isDragging { topViewModel.pushCursor(self.currentPointingCursor) }
              isDragging = true
              if viewModel.selectionStart != nil {
                  // updating during drag is too slow
                  viewModel.selectionEnd = location
              } else {
                  viewModel.selectionStart = gesture.startLocation
              }
              Log.v("location \(location)")
          }
          .onEnded { gesture in
              UITestTrace.note("drag end \(UITestTrace.point(gesture.startLocation))->\(UITestTrace.point(gesture.location)) mode=\(viewModel.selectionMode) outliers=\(viewModel.currentFrameUsesOutliers) started=\(viewModel.selectionStart != nil)")
              guard viewModel.currentFrameUsesOutliers else { return }
              topViewModel.popCursor()
              isDragging = false
              let end_location = gesture.location
              if let selectionStart = viewModel.selectionStart {
                  Log.v("end location \(end_location) drag start \(selectionStart)")
                  
                  let frameView = viewModel.currentFrameView
                  
                  switch viewModel.selectionMode {
                  case .remove:
                      update(frame: frameView, shouldRemove: true,
                             between: selectionStart, and: end_location)
                      
                  case .keep:
                      update(frame: frameView, shouldRemove: false,
                             between: selectionStart, and: end_location)
                      
                  case .shovel:
                      Log.d("applying shovel")
                      applyShovel(to: frameView,
                                  between: selectionStart,
                                  and: end_location)
                      {
                          if let frame = frameView.frame {
                              // recompute small outlier images after the shovel
                              Task { 
                                  // mark first: an unmarked frame may be released meanwhile
                                  await frame.markAsChanged()
                                  await frameView.computeSmallOutlierImage()
                                  
                                  // if we are showing the trash, recompute the image after the shovel
                                  if viewModel.shouldShowTrash {
                                      await frameView.computeTrashImage()
                                  }
                              }
                          }
                      }
                      
                  case .razor:
                      applyRazor(to: frameView,
                                 between: selectionStart,
                                 and: end_location)


                  case .trash:
                      dumpInTrash(from: frameView,
                                    between: selectionStart,
                                    and: end_location) 
                      
                  case .removeFromTrash:
                      extractDust(from: frameView,
                                  between: selectionStart,
                                  and: end_location) 

                  case .information:
                      //let _ = Log.d("DETAILS")

                      if let frame = frameView.frame {
                          Task {
                              //var new_outlier_info: [OutlierGroup] = []
                              let _outlierGroupTableRows = ArrayActor<OutlierGroupTableRow>()
                              await frame.loadOutliersWithNeighbours() // the features read them
                              
                              _ = await frame.foreachOutlierGroupMulti(between: selectionStart,
                                                                   and: end_location,
                                                                   includingTrash: viewModel.shouldShowTrash) { group, isInTrash in // XXX isInTrash not presented in UI
                                  let new_row = await OutlierGroupTableRow(group)
                                  await _outlierGroupTableRows.append(new_row)
                                  return false
                              }
                              var elements = await _outlierGroupTableRows.getElements()
                              elements.sort { $0.size > $1.size }
                              await MainActor.run {
                                  self.viewModel.outlierGroupWindowFrame = frame
                                  self.viewModel.outlierGroupTableRows = elements
                                  //Log.d("outlierGroupTableRows \(viewModel.outlierGroupTableRows.count)")
                                  if self.viewModel.shouldShowOutlierGroupTableWindow() {
                                      openWindow(id: StarApp.outlierGroupTableWindowName) 
                                  }

                                  viewModel.selectionStart = nil
                                  viewModel.selectionEnd = nil
                              }
                          }
                      } 

                  case .multi:
                      self.viewModel.multiSelectSheetShowing = true

                  case .none:
                      // do nothing
                      break
                  }
              }
         }
    }

    private func applyShovel(to frameView: FrameViewModel,
                             between selectionStart: CGPoint,
                             and end_location: CGPoint,
                             completion: @escaping () -> Void)
    {
        let gestureBounds = BoundingBox(between: selectionStart, and: end_location)

        if let frame = frameView.frame {
            Log.d("shoveling frame \(frame.frameIndex) @ \(gestureBounds)")
            Task {
                await Task.detached(priority: .userInitiated) {
                    await shovelFrame(to: frame, in: gestureBounds, with: viewModel)
                }.value
                Task { @MainActor in 
                    completion()
                    viewModel.selectionStart = nil
                    viewModel.selectionEnd = nil
                }
            }
        }
    }
    
    private func applyRazor(to frameView: FrameViewModel,
                            between selectionStart: CGPoint,
                            and end_location: CGPoint)
    {
        let gestureBounds = BoundingBox(between: selectionStart, and: end_location)

        Task(priority: .userInitiated) {
            await viewModel.razor(frameView, in: gestureBounds)
            // recompute the overlay images after the razor
            await frameView.computeSmallOutlierImage()
            if viewModel.shouldShowTrash {
                await frameView.computeTrashImage()
            }
        }
    }

    // takes outliers from the view layer and dumps them in the trash
    private func dumpInTrash(from frameView: FrameViewModel,
                               between selectionStart: CGPoint,
                               and end_location: CGPoint)
    {
        frameView.dumpInTrash(between: selectionStart, and: end_location)
        viewModel.selectionStart = nil
        viewModel.selectionEnd = nil
    }

    // promotes outliers from trash to the view layer
    private func extractDust(from frameView: FrameViewModel,
                             between selectionStart: CGPoint,
                             and end_location: CGPoint)
    {
        frameView.extractDust(between: selectionStart, and: end_location)
        viewModel.selectionStart = nil
        viewModel.selectionEnd = nil
    }
    
    private func update(frame frameView: FrameViewModel,
                        shouldRemove: Bool,
                        between selectionStart: CGPoint,
                        and end_location: CGPoint)
    {
        if let frame = frameView.frame {
            let new_value = shouldRemove
            let includingTrash = viewModel.shouldShowTrash
            let sequence = viewModel
            Task.detached(priority: .userInitiated) {
                await runOutlierEdit(frameIndex: frame.frameIndex, reportingTo: sequence) {
                    try await frame.userSelectAllOutliers(toShouldRemove: new_value,
                                                          between: selectionStart,
                                                          and: end_location,
                                                          includingTrash: includingTrash)
                }
                await frameView.setOutlierGroups()
                
                await MainActor.run {
                    viewModel.selectionStart = nil
                    viewModel.selectionEnd = nil
                }

                await frameView.computeSmallOutlierImage()
                
                // if we are showing the trash, recompute the image
                if await viewModel.shouldShowTrash {
                    await frameView.computeTrashImage()
                }
            }
        } else {
            viewModel.selectionStart = nil
            viewModel.selectionEnd = nil
        }
    }
}

// MARK: - Horizon painter startup instructions

/// The diagrams above the instructions text: brush, fill and touch-up, then the
/// repeated-brushing diagram when the footage moved. The first three share a line.
func horizonPainterDiagrams(isMoving: Bool) -> [StarArt] {
    var art: [StarArt] = [.paintBrush, .paintFill, .paintTouchUp]
    if isMoving { art.append(.paintMoving) }
    return art
}

struct HorizonPainterStartupInstructionsView: View {
    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel
    @State private var isDismissed = false
    @State private var dontShowAgain = false

    private var isMoving: Bool {
        viewModel.horizonPainterStartupFrameIndices.count > 1
    }

    private var diagrams: [StarArt] { horizonPainterDiagrams(isMoving: isMoving) }

    var body: some View {
        if !isDismissed && (viewModel.userPreferences.showHorizonPainterInstructions ?? true) {
            HStack(alignment: .top, spacing: 12) {
                ArtImage(.paintRobot)
                VStack(alignment: .leading, spacing: 10) {
                    Text(localized("ui.selecting_the_horizon_with_star_is_easy"))
                      .font(.headline)
                      .foregroundColor(.white)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 12) {
                            ForEach(Array(diagrams.prefix(3)), id: \.self) { ArtImage($0) }
                        }
                        ForEach(Array(diagrams.dropFirst(3)), id: \.self) { ArtImage($0) }
                    }

                    Text(localized(isMoving ? "ui.horizon_painter_instructions_moving"
                                            : "ui.horizon_painter_instructions_static")
                         + "\n\n" + localized("ui.horizon_painter_instructions_brushing"))
                      .font(.body)
                      .foregroundColor(.white)

                    HStack(spacing: 16) {
                        Toggle(localized("ui.don_t_show_again"), isOn: $dontShowAgain)
                          .foregroundColor(.white)

                        Button(localized("ui.got_it")) {
                            if dontShowAgain {
                                viewModel.userPreferences.showHorizonPainterInstructions = false
                            }
                            withAnimation { isDismissed = true }
                        }
                        .buttonStyle(.borderedProminent)
                    }
            }
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 12)
                  .fill(Color.black.opacity(0.75))
            )
            .showsSystemCursorOverHorizonPainter()
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .transition(.opacity)
        }
    }
}

// re-process within the given bounds
func shovelFrame(to frame: FrameAirplaneRemover,
                 in gestureBounds: BoundingBox,
                 with viewModel: ImageSequenceViewModel) async
{
    Log.d("shovel frame \(frame.frameIndex)")
    await runOutlierEdit(frameIndex: frame.frameIndex, reportingTo: viewModel) {
        // discards any existing outlier pixels that are within the given bounds
        try await frame.findOutliers(within: gestureBounds)
        await Task { @MainActor in
            let frameView = viewModel.frames[frame.frameIndex]
            frameView.dropOutlierViews()
            
            await frameView.setOutlierGroups()
        }.value
        await frame.set(state: .complete)
    }
}
