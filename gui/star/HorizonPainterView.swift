import SwiftUI
import StarCore
import logging

// MARK: - Canvas (lives inside ZoomableView, scales with the image)

/// Paint canvas overlay for the horizon painter.
///
/// Renders the blue fill and marching-ants selection outline at image
/// coordinates, overlaid on the frame image inside the `ZoomableView`.
/// It intentionally contains **no toolbar** — the toolbar lives in
/// `HorizonPainterToolbarView`, which is placed *outside* the
/// `ZoomableView` so it renders at screen size and is never scaled down.
///
/// ## Object-selection expansion
///
/// After each brush gesture ends, an async task loads the current frame
/// image, runs Canny edge detection, and snaps the bottom boundary of the
/// band (the full top-to-bottom extent of the brush strokes), finding the
/// bottommost strong Canny edge in that band as the detected horizon.  This is
/// robust for any brush size.  The full sky polygon from y = 0 to the detected
/// horizon is stored in `paintState.expandedPath` and shown via
/// `paintState.displayPath`.  While the expansion is running,
/// `paintState.isExpanding` is `true` and the toolbar shows a spinner.
/// A new stroke immediately updates `expandedPath` incrementally so the
/// top-of-frame extension is never lost between gestures.  A fresh Canny
/// expansion is triggered after each gesture ends to further refine the
/// bottom edge.  A new stroke that arrives while an expansion is in flight
/// previous expansion so the raw strokes are shown until the next pass
/// completes.
struct HorizonPainterView: View {

    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel

    /// Shared state owned by the parent (`FrameEditView`).
    let paintState: HorizonPaintState

    @State private var mousePosition:  CGPoint?               = nil
    /// The most recently launched expansion task.  Cancelled (and replaced)
    /// each time a new gesture ends so that only the latest stroke set's
    /// computation is ever in flight.
    @State private var expansionTask: Task<Void, Never>? = nil
    /// True between a drag's first event and its end, so the marching ants can
    /// stand still while the selection is actively being painted.
    @State private var isDragging: Bool = false

    var body: some View {
        ZStack {
            paintCanvas
                .allowsHitTesting(true)
                .contentShape(Rectangle())
                .gesture(paintGesture)
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        if mousePosition == nil { NSCursor.hide() }
                        mousePosition = location
                    case .ended:
                        mousePosition = nil
                        NSCursor.unhide()
                    }
                }
        }
        .onDisappear {
            NSCursor.unhide()   // safety net
        }
        // Brush-adjustment shortcuts stay here so they fire whenever the
        // mouse is over the canvas.
        .background(brushKeyboardHandlers)
        // The paint surface, for the UI tests (gherkin/ui/ids.json).
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("painter.canvas")
        .overlay(alignment: .topLeading) { testPaintButton }
    }

    /// UI tests only (`-StarUITestProbes YES`): paints the band through the same stroke path as a drag, for a CI runner whose synthesized
    /// mouse events do not reach the gesture. It has no text, so a user never sees or reads it.
    @ViewBuilder
    private var testPaintButton: some View {
        if ViewModel.uiTestProbes, paintState.phase == .bandSelection {
            Button {
                paintTestBand(via: "click")
            } label: {
                Color.clear.frame(width: 16, height: 16)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("painter.testpaint")
            .background(testPaintKeyButton)
        }
    }

    /// UI tests only: the same hook on a keyboard shortcut (⌘⌥⌃B), for a runner whose synthesized mouse events reach nothing. No text,
    /// invisible, and only in band selection under `-StarUITestProbes`.
    private var testPaintKeyButton: some View {
        Button("") { paintTestBand(via: "key") }
            .keyboardShortcut("b", modifiers: [.command, .option, .control])
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
    }

    private func paintTestBand(via how: String) {
        paintState.zoomScale = max(0.01, viewModel.currentZoomScale)
        paintState.paintTestBand(atNormalizedY: 0.4)
        UITestTrace.note("painter test band painted (\(how)), strokes=\(paintState.strokes.count)")
        completeBandIfSpanning()
    }

    /// Once a stroke ends in band selection: a band that spans the frame width starts the horizon search in it.
    private func completeBandIfSpanning() {
        guard paintState.phase == .bandSelection, paintState.isBandComplete else { return }
        let frameView = viewModel.currentFrameView
        let ps = paintState
        paintState.setPhase(.computing)
        expansionTask?.cancel()
        expansionTask = Task {
            await triggerBandComputation(paintState: ps, frameView: frameView)
        }
    }

    // MARK: - Paint canvas

    /// Whether the marching-ants dash phase should be advancing right now.
    ///
    /// Each tick re-strokes the whole selection outline twice with a dash
    /// pattern, which at frame width measured 3-7 ms — around a tenth of a core
    /// held continuously for an animation that is pure decoration.  There is no
    /// point paying it when there is nothing to outline, and none during a drag
    /// either: the outline still redraws as the brush moves (the canvas
    /// invalidates on the paint state), it just does not also need the dashes
    /// crawling while the shape underneath them is changing every event.
    private var antsShouldAnimate: Bool {
        !isDragging && !paintState.displayPath.isEmpty
    }

    private var paintCanvas: some View {
        ZStack {
            paintMaskCanvas
            TimelineView(.animation(minimumInterval: 1.0 / 20.0,
                                    paused: !antsShouldAnimate)) { timeline in
                Canvas { context, size in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    drawMarchingAnts(&context, size: size, time: t)
                    drawCursor(&context)
                }
                .allowsHitTesting(false)
            }
        }
    }

    private var paintMaskCanvas: some View {
        Canvas { context, _ in
            let fillColor: Color = paintState.phase == .refinement
                ? .blue.opacity(0.35)
                : .yellow.opacity(0.35)
            context.fill(
                paintState.displayPath,
                with: .color(fillColor)
            )
        }
        .allowsHitTesting(false)
    }

    // MARK: - Marching ants

    private func drawMarchingAnts(
        _ context: inout GraphicsContext,
        size: CGSize,
        time: Double
    ) {
        let path = paintState.displayPath
        guard !path.isEmpty else { return }

        // ZoomableView's scaleEffect is applied at the layer level after the
        // Canvas has rendered, so it is NOT reflected in the Canvas CGContext
        // CTM.  Compensate by dividing nominal screen sizes by currentZoomScale
        // so the stroke and dash render at constant screen size regardless of
        // zoom level.
        let zoomScale = max(0.01, viewModel.currentZoomScale)
        let lw       = 1.5  / zoomScale
        let dashLen  = 4.0  / zoomScale
        // Phase advances at 20 screen-points/sec — constant speed regardless of zoom.
        let phase = CGFloat(time * 20.0 / Double(zoomScale))
            .truncatingRemainder(dividingBy: dashLen * 2)

        context.stroke(path, with: .color(.white),
                       style: StrokeStyle(lineWidth: lw,
                                          dash: [dashLen, dashLen],
                                          dashPhase: phase))
        context.stroke(path, with: .color(.black),
                       style: StrokeStyle(lineWidth: lw,
                                          dash: [dashLen, dashLen],
                                          dashPhase: phase + dashLen))
    }

    // MARK: - Cursor

    private func drawCursor(_ context: inout GraphicsContext) {
        guard let pos = mousePosition else { return }

        // ZoomableView's scaleEffect is applied at the layer level after the
        // Canvas has rendered, so it is NOT reflected in the Canvas CGContext
        // CTM.  Compensate by dividing nominal screen sizes by currentZoomScale
        // so the brush ring, dot, and label all render at constant screen size
        // regardless of zoom level.
        let zoomScale = max(0.01, viewModel.currentZoomScale)

        // Color and label depend on the current interaction phase.
        let color: Color
        let label: String
        switch paintState.phase {
        case .bandSelection:
            color = .yellow
            label = localized("ui.select_area_with_horizon")
        case .computing:
            color = .gray
            label = localized("ui.calculating")
        case .refinement:
            if paintState.isExpanding {
                color = .gray
                label = localized("ui.calculating")
            } else if paintState.isErasing {
                color = .red
                label = localized("ui.select_ground")
            } else {
                color = .green
                label = localized("ui.select_sky")
            }
        }

        // Draw the brush ring.
        let r    = paintState.activeBrushScreenRadius / zoomScale
        let rect = CGRect(x: pos.x - r, y: pos.y - r, width: r * 2, height: r * 2)
        let ring = Path(ellipseIn: rect)
        context.stroke(ring, with: .color(.black.opacity(0.5)),
                       style: StrokeStyle(lineWidth: 3.0 / zoomScale))
        context.stroke(ring, with: .color(color),
                       style: StrokeStyle(lineWidth: 1.5 / zoomScale))
        let dotR = 2.0 / zoomScale
        let dot  = Path(ellipseIn: CGRect(x: pos.x - dotR, y: pos.y - dotR,
                                          width: dotR * 2, height: dotR * 2))
        context.fill(dot, with: .color(color))

        // Draw label to the upper-right of the cursor ring.
        let labelOffset: CGFloat = 6.0 / zoomScale
        let labelOrigin = CGPoint(x: pos.x + r + labelOffset, y: pos.y - r - labelOffset)
        let text = Text(label)
            .font(.system(size: 11.0 / zoomScale, weight: .medium))
            .foregroundColor(color)
        context.draw(text, at: labelOrigin, anchor: .bottomLeading)
    }

    // MARK: - Gesture

    private var paintGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { gesture in
                guard paintState.phase != .computing else { return }
                if !isDragging {
                    UITestTrace.note("painter drag start \(UITestTrace.point(gesture.location)) phase=\(paintState.phase), strokes=\(paintState.strokes.count)")
                }
                isDragging = true
                paintState.zoomScale = max(0.01, viewModel.currentZoomScale)
                paintState.addStroke(at: gesture.location)
                mousePosition = gesture.location
            }
            .onEnded { gesture in
                UITestTrace.note("painter drag end \(UITestTrace.point(gesture.location)) phase=\(paintState.phase)")
                isDragging = false
                guard paintState.phase != .computing else {
                    paintState.endSegment()
                    return
                }
                paintState.zoomScale = max(0.01, viewModel.currentZoomScale)
                paintState.addStroke(at: gesture.location)
                paintState.endSegment()

                let frameView = viewModel.currentFrameView
                let ps        = paintState

                switch paintState.phase {
                case .bandSelection:
                    // Check if the band now spans the full frame width.
                    completeBandIfSpanning()
                    // No SIOX triggered per-gesture during band selection.

                case .computing:
                    break   // Ignore gestures while computing.

                case .refinement:
                    let wasErasing = paintState.isErasing
                    // Commit the gesture to the known-region map SYNCHRONOUSLY here,
                    // before the Task is queued.  If we deferred this to inside the
                    // Task, a second gesture's addStroke (which also runs on the main
                    // actor) could reset gestureColumnBottom/Top before the Task even
                    // starts, causing commitRefinementGesture to read the wrong data.
                    // The columns the stroke contradicts are read first, for the same reason.
                    let columns = paintState.contradictedColumns(erasing: wasErasing)
                    paintState.commitRefinementGesture(isErasing: wasErasing)
                    // A stroke that agrees with the line moves nothing and starts no solve.
                    guard !columns.isEmpty else { break }
                    // Do not cancel a prior refinement task — it targets different
                    // columns and its result should still be applied.  Both tasks
                    // run concurrently; each merges only its own affected columns
                    // into lastHorizonY, so they compose safely.
                    // The solve is counted in flight *now*, not when the Task starts, so Undo
                    // cannot slip in between the stroke ending and the solve beginning.
                    ps.beginExpanding()
                    Task {
                        await triggerObjectSelection(paintState: ps,
                                                     frameView: frameView,
                                                     columns: columns,
                                                     isErasingGesture: wasErasing)
                    }
                }
            }
    }

    /// Reset: in refinement back to the first fit, in band selection start the band again.
    private func resetPressed() {
        if paintState.phase == .refinement { paintState.resetToFirstFit() } else { paintState.clear() }
    }

    // MARK: - Keyboard shortcuts (brush only)

    @ViewBuilder
    private var brushKeyboardHandlers: some View {
        Button("") { paintState.shrinkBrush() }
            .keyboardShortcut("[", modifiers: [])
            .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)

        Button("") { paintState.growBrush() }
            .keyboardShortcut("]", modifiers: [])
            .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)

        Button("") {
            if paintState.phase == .refinement {
                paintState.isErasing.toggle()
                viewModel.horizonPainterIsErasing = paintState.isErasing
            }
        }
        .keyboardShortcut("-", modifiers: [])
        .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)

        Button("") {
            if paintState.phase == .refinement {
                paintState.isErasing = false
                viewModel.horizonPainterIsErasing = false
            }
        }
        .keyboardShortcut("p", modifiers: [])
        .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)

        Button("") {
            if paintState.phase == .refinement {
                paintState.isErasing = true
                viewModel.horizonPainterIsErasing = true
            }
        }
        .keyboardShortcut("e", modifiers: [])
        .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)

        Button("") { resetPressed() }
            .keyboardShortcut("r", modifiers: [])
            .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)

        Button("") { paintState.undo() }
            .keyboardShortcut("z", modifiers: .command)
            .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)

        Button("") { paintState.redo() }
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
    }
}

// MARK: - Band computation (initial horizon detection)

/// Runs the initial horizon detection using `CombinedHorizonDetector` within
/// the user's painted band.  Areas above the band top are always sky; areas
/// below the band bottom are always earth.  The detector runs only on the band
/// region.  Edge columns that were not painted are filled automatically.
///
/// Called once when the band first spans the full frame width.  After the
/// computation completes, transitions the paint state to `.refinement`.
@MainActor
private func triggerBandComputation(
    paintState: HorizonPaintState,
    frameView: FrameViewModel
) async {
    let bandTop    = paintState.bandColumnTop
    let bandBottom = paintState.bandColumnBottom
    let vw = Int(paintState.viewWidth)
    let vh = Int(paintState.viewHeight)
    // The session this band belongs to.  The startup flow reuses one paint state
    // across frames, so by the time the detector answers the user may have moved
    // on — see `HorizonPaintState.sessionGeneration`.
    let session = paintState.sessionGeneration

    guard let frame = frameView.frame else {
        paintState.setPhase(.bandSelection)
        return
    }

    paintState.beginExpanding()

    let horizon: [Int?]
    do {
        horizon = try await frame.computeCombinedHorizonInBand(
            topBoundaryY:    bandTop,
            bottomBoundaryY: bandBottom,
            viewWidth:       vw,
            viewHeight:      vh
        )
    } catch {
        Log.w("HorizonPainterView: band computation failed: \(error)")
        paintState.endExpanding()
        // Only send the *current* session back to band selection: a failure
        // belonging to a frame the user has already left must not disturb the
        // one now on screen.
        if paintState.isCurrentSession(session) { paintState.bandComputationFailed() }
        return
    }

    guard paintState.isCurrentSession(session) else {
        Log.d("HorizonPainterView: dropping band computation from a finished session")
        paintState.endExpanding()
        return
    }

    // A result with every column empty is a failure, not a horizon to refine.
    guard HorizonPaintState.hasDetectedColumn(horizon) else {
        paintState.bandComputationFailed()
        paintState.endExpanding()
        return
    }

    paintState.transitionToRefinement(horizon: horizon)
    paintState.endExpanding()
}

// MARK: - Object-selection expansion (refinement)

/// Re-runs horizon detection during the **refinement** phase using the
/// edge-aware Random Walker, constrained to the remaining unknown gap (area #2).
///
/// Before detecting, the gesture's affected columns are permanently
/// committed to the known-region map via `commitRefinementGesture`:
///   - **Paint** → marks brushed pixels as known sky, pushing
///     `knownSkyFloor` downward and shrinking the unknown gap.
///   - **Erase** → marks brushed pixels as known ground, pushing
///     `knownGroundCeiling` upward.
///
/// The Random Walker solves a diffusion problem across the ENTIRE gap using
/// the updated sky/ground seeds.  Because the solution is global, changing
/// seeds in brushed columns propagates and re-shapes the horizon across ALL
/// columns in area #2 — not just the directly brushed ones.  Brushed regions
/// are locked as seeds and will never be reclassified.
@MainActor
private func triggerObjectSelection(
    paintState: HorizonPaintState,
    frameView: FrameViewModel,
    columns: [Int],
    isErasingGesture: Bool = false
) async {
    let vw = Int(paintState.viewWidth)
    let vh = Int(paintState.viewHeight)

    let bandTop = paintState.bandColumnTop
    let bandBot = paintState.bandColumnBottom

    // The session these seeds belong to — see `HorizonPaintState.sessionGeneration`.
    let session = paintState.sessionGeneration

    // Gesture was already committed to the known-region map synchronously in
    // paintGesture.onEnded, before this Task was queued.  Snapshot the current
    // state (which includes that commit and any prior ones).
    let skyFloor   = paintState.knownSkyFloor
    let gndCeiling = paintState.knownGroundCeiling

    // The caller has already counted this solve in flight (`beginExpanding`).
    guard let frame = frameView.frame else {
        paintState.endExpanding()
        return
    }

    // Solver inputs for the contradicted columns only (nil elsewhere, so the C++ solver
    // processes nothing else).  No margin and no taper: a column the stroke did not contradict
    // is never re-decided.
    var localBandTop    = [Int?](repeating: nil, count: vw)
    var localBandBot    = [Int?](repeating: nil, count: vw)
    var localSkyFloor   = [Int?](repeating: nil, count: vw)
    var localGndCeiling = [Int?](repeating: nil, count: vw)
    for col in columns {
        localBandTop[col]    = bandTop[col]
        localBandBot[col]    = bandBot[col]
        localSkyFloor[col]   = skyFloor[col]
        localGndCeiling[col] = gndCeiling[col]
        // Keep the band consistent with the seeds it has to contain: the solver treats a column
        // whose sky floor sits below its band bottom (or ground ceiling above its band top) as
        // having no gap left to solve.
        if let floor = localSkyFloor[col], let bottom = localBandBot[col], floor >= bottom {
            localBandBot[col] = min(vh - 1, floor + 1)
        }
        if let ceiling = localGndCeiling[col], let top = localBandTop[col], ceiling <= top {
            localBandTop[col] = max(0, ceiling - 1)
        }
    }

    let snappedHorizon: [Int?]?
    do {
        snappedHorizon = try await frame.computeRandomWalkerHorizon(
            topBoundaryY:        localBandTop,
            bottomBoundaryY:     localBandBot,
            viewWidth:           vw,
            viewHeight:          vh,
            knownSkyFloorY:      localSkyFloor,
            knownGroundCeilingY: localGndCeiling
        )
    } catch {
        Log.w("HorizonPainterView: object selection failed: \(error)")
        paintState.endExpanding()
        if paintState.isCurrentSession(session) { paintState.refinementFailed() }
        return
    }

    guard !Task.isCancelled, paintState.isCurrentSession(session) else {
        paintState.endExpanding()
        return
    }
    guard let local = snappedHorizon else {
        paintState.refinementFailed()
        paintState.endExpanding()
        return
    }

    // Merge and clamp only the contradicted columns; every other column keeps its value.
    paintState.applyRefinedHorizon(local, columns: columns, erasing: isErasingGesture)
    paintState.endExpanding()
}

// MARK: - Saving with nobody waiting

extension ImageSequenceViewModel {
    /// Runs a horizon save that has no view of its own to say it failed in, and puts a failure in the app's alert.
    func reportingHorizonSaveFailure(_ save: @MainActor () async throws -> Void) async {
        do {
            try await save()
        } catch {
            Log.w("horizon save failed: \(error)")
            report(error: error.localizedDescription)
        }
    }
}

// MARK: - Toolbar (lives outside ZoomableView, always screen-sized)

/// Toolbar for the horizon painter.
///
/// Placed **outside** the `ZoomableView` in `FrameEditView` so it is
/// rendered at full screen size regardless of how far the image is zoomed.
/// It shares a `HorizonPaintState` reference with `HorizonPainterView`.
struct HorizonPainterToolbarView: View {

    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel

    /// Shared state owned by the parent (`FrameEditView`).
    let paintState: HorizonPaintState

    @State private var isSaving              = false
    @State private var saveError: String?    = nil
    @State private var cancelledExplicitly   = false
    @State private var savedAlready          = false
    @State private var tunedParams           = HorizonTunedParameters()
    @State private var applyToNearbyFrames   = true

    var body: some View {
        bottomToolbar
            .task { await loadTunedParams() }
            .onDisappear {
                // Auto-save when dismissed via toggle (not Cancel / Escape).
                // Only save during refinement — band selection has no horizon.
                // In startup mode the user must use Continue/Cancel explicitly.
                guard viewModel.horizonPainterMode == .normal,
                      paintState.phase == .refinement,
                      !savedAlready,
                      !cancelledExplicitly,
                      !isSaving
                else { return }

                let frame = viewModel.currentFrameView.frame
                // Prefer the SIOX-detected horizon from the live preview;
                // fall back to raw brush strokes if no expansion has run yet.
                let rawY: [Int?]
                if let refined = paintState.lastHorizonY {
                    rawY = refined
                } else {
                    rawY = paintState.horizonYPerColumn(
                        imageWidth:  Int(paintState.viewWidth),
                        imageHeight: Int(paintState.viewHeight)
                    )
                }
                let w = Int(paintState.viewWidth)
                let h = Int(paintState.viewHeight)
                let interaction = paintState.interaction
                // The painter is gone by the time the save ends, so a failure goes to the app's alert.
                let model = viewModel
                Task {
                    guard let frame else { return }
                    await model.reportingHorizonSaveFailure {
                        try await frame.saveHorizonReferenceMask(
                            paintedYPerColumn: rawY,
                            viewWidth:  w,
                            viewHeight: h,
                            interaction: interaction
                        )
                    }
                }
            }
            .background(actionKeyboardHandlers)
    }

    // MARK: - Toolbar layout (phase-aware)

    private var bottomToolbar: some View {
        HStack(spacing: 16) {
            switch paintState.phase {
            case .bandSelection:
                bandSelectionToolbar
            case .computing:
                computingToolbar
            case .refinement:
                refinementToolbar
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(.regularMaterial)
                .opacity(0.92)
        )
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    // MARK: Band-selection toolbar

    @ViewBuilder
    private var bandSelectionToolbar: some View {
        startupProgressLabel

        brushSizeControls

        Divider().frame(height: 24)

        let pct = Int(paintState.bandCoverage * 100)
        Label(localized("ui.paint_across_horizon", pct),
              systemImage: "mountain.2")
            .foregroundColor(.yellow)
            .font(.caption)
            .accessibilityIdentifier("painter.band")

        Spacer()

        undoRedoButtons

        Button {
            paintState.clear()
        } label: {
            Label(localized("ui.reset"), systemImage: "arrow.counterclockwise")
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("painter.reset")
        .disabled(!paintState.hasStrokes)
        .help(localized("ui.reset_and_start_over_r"))

        Button(localized("ui.cancel")) { handleCancel() }
        .help(localized("ui.discard_and_close_esc"))
    }

    // MARK: Computing toolbar

    @ViewBuilder
    private var computingToolbar: some View {
        Spacer()
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text(localized("ui.computing_horizon"))
                .foregroundColor(.secondary)
                .font(.caption)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("painter.computing")
        Spacer()
        Button(localized("ui.cancel")) { handleCancel() }
        .help(localized("ui.discard_and_close_esc"))
    }

    // MARK: Refinement toolbar

    @ViewBuilder
    private var refinementToolbar: some View {
        startupProgressLabel

        brushSizeControls

        Divider().frame(height: 24)

        paintEraseButtons

        undoRedoButtons

        Button {
            paintState.resetToFirstFit()
        } label: {
            Label(localized("ui.reset"), systemImage: "arrow.counterclockwise")
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("painter.reset")
        .help(localized("ui.go_back_to_the_first_detected_horizon_r"))

        Button {
            paintState.startOver()
        } label: {
            Label(localized("ui.start_over"), systemImage: "arrow.uturn.backward.circle")
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("painter.start_over")
        .help(localized("ui.discard_the_horizon_and_paint_the_area_again"))

        Divider().frame(height: 24)

        maxDownwardExtensionControl

        Divider().frame(height: 24)

        Toggle(localized("ui.apply_to_nearby_frames"), isOn: $applyToNearbyFrames)
            .toggleStyle(.switch)
            .font(.caption)
            .help(localized("ui.when_on_saving_this_reference_will_trigger"))

        Spacer()

        if paintState.isExpanding {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(localized("ui.detecting"))
                    .foregroundColor(.secondary)
                    .font(.caption)
            }
            .transition(.opacity)
        }

        if let err = saveError ?? paintState.detectionError {
            Text(err)
                .foregroundColor(.red)
                .font(.caption)
                .lineLimit(1)
                .help(err)
        }

        Button {
            Task { await saveHorizonReference() }

            // XXX HERE if in startup mode for either static of moving video,
            // take the user to the next place after saving the horizon reference frame.
        } label: {
            if isSaving {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(localized("ui.saving"))
                }
            } else if viewModel.horizonPainterMode == .startup {
                let indices = viewModel.horizonPainterStartupFrameIndices
                let pos     = viewModel.horizonPainterStartupFramePosition
                let hasMore = !indices.isEmpty && pos + 1 < indices.count
                Label(localized(hasMore ? "ui.next" : "ui.continue"), systemImage: "checkmark.circle.fill")
            } else {
                Label(localized("ui.save_reference_horizon"), systemImage: "checkmark.circle.fill")
            }
        }
        .buttonStyle(.borderedProminent)
        .accessibilityIdentifier("painter.save")
        .disabled(!canSave)
        .help(viewModel.horizonPainterMode == .startup
              ? localized("ui.save_horizon_continue")
              : localized("ui.save_horizon_reference"))

        Button(localized("ui.cancel")) { handleCancel() }
        .help(localized("ui.discard_and_close_esc"))
    }

    // MARK: - Paint / Erase buttons

    /// Two-button toggle: the active mode button uses .borderedProminent (blue),
    /// the inactive one uses .bordered.  Ternary can't unify the two concrete
    /// ButtonStyle types, so if/else is used to give each branch a single type.
    @ViewBuilder
    private var paintEraseButtons: some View {
        if paintState.isErasing {
            Button {
                paintState.isErasing = false
                viewModel.horizonPainterIsErasing = false
            } label: {
                Label(localized("ui.sky"), systemImage: "paintbrush.fill")
            }
            .buttonStyle(.bordered)
            .help(localized("ui.paint_sky_adds_to_the_selection_p"))
            .accessibilityIdentifier("painter.sky")

            Button {
                paintState.isErasing = true
                viewModel.horizonPainterIsErasing = true
            } label: {
                Label(localized("ui.ground"), systemImage: "eraser.fill")
            }
            .buttonStyle(.borderedProminent)
            .help(localized("ui.erase_sky_removes_from_the_selection_e"))
            .accessibilityIdentifier("painter.ground")
            .accessibilityAddTraits(.isSelected)
        } else {
            Button {
                paintState.isErasing = false
                viewModel.horizonPainterIsErasing = false
            } label: {
                Label(localized("ui.sky"), systemImage: "paintbrush.fill")
            }
            .buttonStyle(.borderedProminent)
            .help(localized("ui.paint_sky_adds_to_the_selection_p"))
            .accessibilityIdentifier("painter.sky")
            .accessibilityAddTraits(.isSelected)

            Button {
                paintState.isErasing = true
                viewModel.horizonPainterIsErasing = true
            } label: {
                Label(localized("ui.ground"), systemImage: "eraser.fill")
            }
            .buttonStyle(.bordered)
            .help(localized("ui.erase_sky_removes_from_the_selection_e"))
            .accessibilityIdentifier("painter.ground")
        }
    }

    // MARK: - Undo / redo buttons

    @ViewBuilder
    private var undoRedoButtons: some View {
        Button {
            paintState.undo()
        } label: {
            Label(localized("ui.undo"), systemImage: "arrow.uturn.backward")
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("painter.undo")
        .disabled(!paintState.canUndo)
        .help(localized("ui.undo_the_last_stroke", "⌘Z"))

        Button {
            paintState.redo()
        } label: {
            Label(localized("ui.redo_stroke"), systemImage: "arrow.uturn.forward")
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("painter.redo")
        .disabled(!paintState.canRedo)
        .help(localized("ui.redo_the_stroke_just_undone", "⇧⌘Z"))
    }

    // MARK: - Brush size controls

    @ViewBuilder
    private var brushSizeControls: some View {
        HStack(spacing: 4) {
            Button {
                paintState.shrinkBrush()
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.bordered)
            .help(localized("ui.shrink_brush"))

            Text("\(Int(paintState.activeBrushScreenRadius))px")
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(.secondary)
                .frame(minWidth: 45, alignment: .center)

            Button {
                paintState.growBrush()
            } label: {
                Image(systemName: "plus.circle")
            }
            .buttonStyle(.bordered)
            .help(localized("ui.grow_brush"))
        }
    }

    // MARK: - Max downward extension control

    /// How far below the reference-derived line the brightness refinement may put the horizon.
    ///
    /// Zero is stored to mean "derive it from the refinement search radius", so the readout
    /// shows the derived number rather than a bare 0 — the value on screen is always the one
    /// in force.  The derivation lives in `HorizonTunedParameters` so this and the refinement
    /// cannot drift apart.
    private var effectiveMaxDownwardExtension: Int {
        HorizonTunedParameters.effectiveMaxDownwardExtension(
          configured: tunedParams.maxDownwardExtension,
          searchRadius: viewModel.referenceHorizonBrightnessRefinementSearchRadius)
    }

    @ViewBuilder
    private var maxDownwardExtensionControl: some View {
        HStack(spacing: 4) {
            Button {
                adjustMaxDownwardExtension(by: -10)
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.bordered)
            .help(localized("ui.decrease_max_downward_extension_by_10px"))
            .disabled(tunedParams.maxDownwardExtension <= 0)

            Text(verbatim: "↓\(effectiveMaxDownwardExtension)px")
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(tunedParams.maxDownwardExtension > 0 ? .secondary : .secondary.opacity(0.6))
                .frame(minWidth: 52, alignment: .center)
                .help(localized("ui.max_pixels_the_refined_horizon_may_go_below"))

            Button {
                adjustMaxDownwardExtension(by: 10)
            } label: {
                Image(systemName: "plus.circle")
            }
            .buttonStyle(.bordered)
            .help(localized("ui.increase_max_downward_extension_by_10px"))
        }
    }

    private func loadTunedParams() async {
        guard let frame = viewModel.currentFrameView.frame else { return }
        tunedParams = await frame.loadTunedHorizonParameters()
    }

    /// Steps the bound and writes it to `horizonReference/tuned_parameters.json`, which is one
    /// file for the whole sequence rather than per frame.
    ///
    /// The new value reaches a frame's horizon the next time that frame's merged horizon is
    /// built — which for the frame being painted is when this reference is saved, since that
    /// is what raises the refinement.  It does not reach back into merged horizons already on
    /// disk elsewhere in the sequence; those take it on their next merge.
    private func adjustMaxDownwardExtension(by delta: Int) {
        // Stepping down from the derived default starts from the number on screen, not from
        // the stored 0 — otherwise the first press of "−" reads as doing nothing.
        let base = tunedParams.maxDownwardExtension > 0
          ? tunedParams.maxDownwardExtension
          : effectiveMaxDownwardExtension
        tunedParams.maxDownwardExtension = max(0, base + delta)
        Task {
            guard let frame = viewModel.currentFrameView.frame else { return }
            let params = tunedParams
            await viewModel.reportingHorizonSaveFailure {
                try await frame.saveTunedHorizonParameters(params)
            }
        }
    }

    // MARK: - Startup progress label

    /// Shows "1 / N" when in startup mode with multiple frames to paint.
    @ViewBuilder
    private var startupProgressLabel: some View {
        let indices = viewModel.horizonPainterStartupFrameIndices
        if viewModel.horizonPainterMode == .startup, indices.count > 1 {
            let pos = viewModel.horizonPainterStartupFramePosition + 1
            Text("\(pos) / \(indices.count)")
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(.secondary)
            Divider().frame(height: 24)
        }
    }

    // MARK: - Cancel helper

    private func handleCancel() {
        cancelledExplicitly = true
        if viewModel.horizonPainterMode == .startup {
            viewModel.returnToMovingViewFromHorizonPainter()
        } else {
            viewModel.isShowingHorizonPainter = false
        }
    }

    // MARK: - Keyboard shortcuts (save / cancel actions)

    @ViewBuilder
    private var actionKeyboardHandlers: some View {
        Button("") { handleCancel() }
        .keyboardShortcut(.escape, modifiers: [])
        .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)

        Button("") {
            if canSave { Task { await saveHorizonReference() } }
        }
        .keyboardShortcut(.return, modifiers: [])
        .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
    }

    // MARK: - Save

    /// Whether saving is allowed right now — the condition the Save/Next button is
    /// enabled by, and the one the Return key has to share.
    ///
    /// Return used to ask only for the refinement phase.  Pressed while a detection
    /// pass was still running it saved the horizon from *before* that pass and, in the
    /// startup flow, advanced to the next frame with the pass still in flight, whose
    /// result then landed on the next frame's paint state.  Pressed twice it ran two
    /// saves at once and advanced two frames for one horizon.
    private var canSave: Bool {
        paintState.phase == .refinement
          && paintState.lastHorizonY != nil
          && !isSaving
          && !paintState.isExpanding
    }

    @MainActor
    private func saveHorizonReference() async {
        guard !isSaving else { return }
        // Allow saving when the horizon was auto-detected from band strokes OR
        // was loaded from an existing reference (lastHorizonY set, strokes empty).
        guard paintState.hasStrokes || paintState.lastHorizonY != nil else { return }
        guard let frame = viewModel.currentFrameView.frame else {
            saveError = localized("ui.no_frame_available")
            return
        }
        isSaving  = true
        saveError = nil

        // Prefer the SIOX-detected per-column horizon from the live preview
        // (matches what the user sees).  Fall back to scanning raw brush strokes
        // only when no expansion has run yet.
        let rawY: [Int?]
        if let refined = paintState.lastHorizonY {
            rawY = refined
        } else {
            rawY = paintState.horizonYPerColumn(
                imageWidth:  Int(paintState.viewWidth),
                imageHeight: Int(paintState.viewHeight)
            )
        }

        do {
            try await frame.saveHorizonReferenceMask(
                paintedYPerColumn: rawY,
                viewWidth:  Int(paintState.viewWidth),
                viewHeight: Int(paintState.viewHeight),
                interaction: paintState.interaction
            )
            Log.i("HorizonPainterToolbarView: saved reference mask for frame \(frame.frameIndex)")
            savedAlready = true
            // Still saving: what is recorded belongs to this frame, which nothing may move off yet.
            if !viewModel.horizonRelayConfigured {
                Log.i("horizon submission: no relay configured, the save of frame \(frame.frameIndex) is not recorded")
            }
            if viewModel.horizonRelayConfigured {
                let width = Int(paintState.viewWidth)
                let height = Int(paintState.viewHeight)
                let firstFit = paintState.firstFitHorizon
                let automatic = await frame.loadAutomaticHorizonAsViewY(viewWidth: width, viewHeight: height)
                Log.i("horizon submission: automatic line for frame \(frame.frameIndex) comes from "
                      + (automatic != nil ? "the stored automatic mask" : firstFit != nil ? "the painter's first fit" : "nowhere"))
                viewModel.recordHorizonSave(frameIndex: frame.frameIndex, line: rawY, width: width, height: height,
                                            automatic: automatic ?? firstFit)
            }
            isSaving     = false
            if viewModel.horizonPainterMode == .startup {
                let indices = viewModel.horizonPainterStartupFrameIndices
                let pos     = viewModel.horizonPainterStartupFramePosition
                // indices is empty for a static single-frame flow (SelectHorizonView).
                // For moving multi-frame flows it holds the evenly-spaced frame list.
                let hasMoreFrames = !indices.isEmpty && pos + 1 < indices.count
                if hasMoreFrames {
                    // Moving sequence: more horizons to paint — advance to next frame.
                    // Refresh the overlay for the frame we just painted before moving on.
                    viewModel.currentFrameView.existingImages.insert(.userHorizon)
                    viewModel.currentFrameView.refreshHorizonOverlay()
                    viewModel.currentFrameView.refreshFrameHorizonOverlay()
                    savedAlready = false  // reset so the next frame's save is treated as new
                    viewModel.advanceToNextStartupHorizonFrame()
                } else {
                    // Static single frame OR final frame of moving sequence: all done.
                    viewModel.currentFrameView.existingImages.insert(.userHorizon)
                    viewModel.currentFrameView.refreshHorizonOverlay()
                    viewModel.currentFrameView.refreshFrameHorizonOverlay()
                    viewModel.offerHorizonSubmission(savedFrameIndex: frame.frameIndex)
                    viewModel.continueToRemovalFromHorizonPainter()
                }
            } else {
                // Refresh both overlays so the change is immediately visible
                // in the filmstrip thumbnail and the frame edit view.
                // Also mark userHorizon as existing so the left-panel "Show:"
                // picker reveals it without requiring a full reload.
                viewModel.currentFrameView.existingImages.insert(.userHorizon)
                viewModel.currentFrameView.refreshHorizonOverlay()
                viewModel.currentFrameView.refreshFrameHorizonOverlay()
                viewModel.offerHorizonSubmission(savedFrameIndex: frame.frameIndex)
                if applyToNearbyFrames {
                    // Marks the neighbours and asks whether to re-run the refinement now
                    // or later — it no longer starts the run itself.
                    viewModel.promptToReprocessHorizons(
                      forUpdatedReference: viewModel.currentFrameView.frameIndex
                    )
                }
                viewModel.isShowingHorizonPainter = false
            }
        } catch {
            Log.w("HorizonPainterToolbarView: save failed: \(error)")
            isSaving  = false
            saveError = error.localizedDescription
        }
    }
}
