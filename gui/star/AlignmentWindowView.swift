import SwiftUI
import StarCppBridge
import StarCore
import logging
import Charts
import AppKit

struct AlignmentWindowView: View {
    @Environment(ViewModel.self) var viewModel: ViewModel

    @State private var showingInfo = false

    @State private var showStarDeviation = true
    @State private var showEarthDeviation = true
    
    @State private var showStarKeypoints = true
    @State private var showEarthKeypoints = true

    var body: some View {

        return ZStack {
            if let viewModel = viewModel.imageSequence {
                self.mainView(viewModel)
            } else {
                VStack {
                    if Self.emptyStateArt(hasSequence: false, hasData: false, processing: false) != nil { WaitingArt() }
                    Text(localized("ui.no_image_sequence_loaded"))
                    Text(localized("ui.load_an_image_sequence_in_the_main_star"))
                }
            }
        }
          .padding(20)
          .navigationTitle(localized("ui.star_alignment_info"))
          .toolbar {
              ToolbarItem {
                  AlignmentInfoButton { showingInfo = true }
              }
          }
          .sheet(isPresented: $showingInfo) {
              AlignmentInfoContent(cameraMoving: viewModel.imageSequence?.cameraMotion == .moving) { showingInfo = false }
                .frame(width: 560)
          }
    }
        
    /// What the window says in place of its charts, as catalogue keys in order (nothing when there is data to chart).  The desktop
    /// client's `AlignmentWindowTexts.emptyState` is the same rule; both are held to `gherkin/ui/vectors/alignmentWindow.json`.
    /// The gui always has the alignment data in its view model, so the vector's `fetched` is true here.
    static func emptyState(hasSequence: Bool, hasData: Bool, processing: Bool) -> [String] {
        if !hasSequence {
            return ["ui.no_image_sequence_loaded", "ui.load_an_image_sequence_in_the_main_star"]
        }
        if hasData { return [] }
        return processing
          ? ["ui.waiting_for_alignment_data"]
          : ["ui.no_alignment_data_process_the_sequence_first"]
    }

    /// The art above the empty-state lines: the waiting robot whenever `emptyState` has lines, nothing otherwise.
    static func emptyStateArt(hasSequence: Bool, hasData: Bool, processing: Bool) -> StarArt? {
        emptyState(hasSequence: hasSequence, hasData: hasData, processing: processing).isEmpty ? nil : .waiting
    }

    func mainView(_ viewModel: ImageSequenceViewModel) -> some View {
        @Bindable var viewModel = viewModel
        let hasData = viewModel.starAlignmentInfo.contains(where: { !$0.isEmpty })
          || (viewModel.allowEarthAlignment && viewModel.earthAlignmentInfo.contains(where: { !$0.isEmpty }))
        let empty = Self.emptyState(
          hasSequence: true,
          hasData: hasData,
          processing: viewModel.isProcessingFrames
        )
        if !empty.isEmpty {
            return AnyView(
              VStack {
                  if Self.emptyStateArt(hasSequence: true, hasData: hasData, processing: viewModel.isProcessingFrames) != nil {
                      WaitingArt()
                  }
                  ForEach(empty, id: \.self) { Text(localized($0)) }
              }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            )
        }
        return AnyView(HStack {
            ScrollView {
                VStack(alignment: .leading) {
                    Text(localized("ui.alignment_chart_help"))
                      .font(.caption)
                      .foregroundColor(.secondary)
                    // Gated on the sequence's alignment data rather than on the current
                    // frame's results: mid-run the current frame is often not aligned yet,
                    // which left this window with only its legend.
                    if viewModel.starAlignmentInfo.contains(where: { !$0.isEmpty }) {
                        if showStarDeviation {
                            Text(localized("ui.deviation_in_star_alignment"))
                            AlignmentDeviationChart(
                              frames: viewModel.starAlignmentInfo,
                              foregroundColor: .gray,
                              imageWidth: viewModel.config.config().imageWidth,
                              imageHeight: viewModel.config.config().imageHeight
                            )
                              .frame(minHeight: 320)
                        }
                        if showStarKeypoints {
                            Text(localized("ui.star_keypoints"))
                            AlignmentKeypointsChart(
                              keyPoints: viewModel.skyKeypointCounts
                            )
                        }
                    }
                    if viewModel.allowEarthAlignment,
                       viewModel.earthAlignmentInfo.contains(where: { !$0.isEmpty })
                    {
                        if showEarthDeviation {
                            Text(localized("ui.deviation_in_earth_alignment"))
                            AlignmentDeviationChart(
                              frames: viewModel.earthAlignmentInfo,
                              foregroundColor: .gray,
                              imageWidth: viewModel.config.config().imageWidth,
                              imageHeight: viewModel.config.config().imageHeight
                            )
                              .frame(minHeight: 320)
                        }
                        if showEarthKeypoints {
                            Text(localized("ui.earth_keypoints"))
                            AlignmentKeypointsChart(
                              keyPoints: viewModel.earthKeypointCounts
                            )
                        }
                    }
                }
            }
            self.controlsView
        }
          .environment(viewModel))
    }

    private var controlsView: some View {
        VStack(alignment: .leading) {
            Space(height: 60)
            Text(localized("ui.show_2"))
            Toggle(localized("ui.star_deviation"), isOn: $showStarDeviation)
            Toggle(localized("ui.star_keypoints"), isOn: $showStarKeypoints)
            if let viewModel = viewModel.imageSequence,
               viewModel.allowEarthAlignment
            {
                Toggle(localized("ui.earth_deviation"), isOn: $showEarthDeviation)
                Toggle(localized("ui.earth_keypoints"), isOn: $showEarthKeypoints)
            }
            Divider()
              .fixedSize(horizontal: true, vertical: false)
            Spacer()
            Text(localized("ui.legend"))
            OffsetLegendView(offsets: allVisibleOffsets)
        }
    }

    var allVisibleOffsets: [Int] {
        var offsets = Set<Int>()

        func collect(from frames: [[AlignmentWarpInfoCodable]]) {
            for (base, neighbors) in frames.enumerated() {
                for n in neighbors {
                    let offset = n.frameIndex - base
                    if offset != 0 {
                        offsets.insert(offset)
                    }
                }
            }
        }
        if let viewModel = viewModel.imageSequence {
            if showStarDeviation || showStarKeypoints {
                collect(from: viewModel.starAlignmentInfo)
            }

            if showEarthDeviation || showEarthKeypoints {
                collect(from: viewModel.earthAlignmentInfo)
            }
        }

        return offsets.sorted()
    }
}

/// Zoom with the scroll wheel while the pointer is over the view and Command or Control is held (what the help line
/// `ui.alignment_chart_help` says; the desktop client's charts do the same).  A plain scroll is left to the page the
/// charts are on.  The event monitor is app-wide, so it is installed only while the pointer is over the view.
private struct ScrollWheelZoom: ViewModifier {
    let onZoom: (Double) -> Void
    @State private var monitor = ScrollMonitor()

    func body(content: Content) -> some View {
        content
          .onHover { inside in
              if inside { monitor.install(onZoom) } else { monitor.remove() }
          }
          .onDisappear { monitor.remove() }
    }
}

private final class ScrollMonitor {
    private var token: Any?

    func install(_ onZoom: @escaping (Double) -> Void) {
        guard token == nil else { return }
        token = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            guard event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) else {
                return event
            }
            // Scrolling up zooms in, 12% a notch (a trackpad reports tenths of one).
            let notches = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 10 : event.scrollingDeltaY
            if notches != 0 { onZoom(pow(1.12, Double(notches))) }
            return nil
        }
    }

    func remove() {
        if let token { NSEvent.removeMonitor(token) }
        token = nil
    }

    deinit { remove() }
}

private extension View {
    func scrollWheelZoom(_ onZoom: @escaping (Double) -> Void) -> some View {
        modifier(ScrollWheelZoom(onZoom: onZoom))
    }
}

struct DeviationPoint: Identifiable {
    /// Stable across recomputation: a base frame has at most one neighbor per offset.
    struct ID: Hashable { let baseFrame: Int; let offset: Int }
    var id: ID { ID(baseFrame: baseFrame, offset: offset) }
    let baseFrame: Int
    let offset: Int          // neighbor.frameIndex - baseFrame
    let signedDeviation: Double
    let alignmentState: AlignmentState
    let isGood: Bool
}

struct GraphKeyPoint: Identifiable {
    /// Stable across recomputation: one point per frame.
    var id: Int { baseFrame }
    let baseFrame: Int
    let keyPointCount: Int
}

struct AlignmentKeypointsChart: View {
    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel

    let keyPoints: [Int]

    @State private var hoveredFrame: Int?
//    @State private var hoveredOffset: Int?

    @State private var xDomain: ClosedRange<Int>
    
    init(
      keyPoints: [Int]
    ) {
        self.keyPoints = keyPoints
        let pts = AlignmentKeypointsChart.makeKeyframePoints(keyPoints)
        self.points = pts
        var byFrame: [Int: GraphKeyPoint] = [:]
        for p in pts where byFrame[p.baseFrame] == nil { byFrame[p.baseFrame] = p }
        self.pointsByFrame = byFrame

        let maxFrame = max(keyPoints.count - 1, 0)
        _xDomain = State(initialValue: 0 ... maxFrame)
     }
     
    /// Computed once per input: the view is rebuilt when its parent passes new key points.
    private let points: [GraphKeyPoint]
    private let pointsByFrame: [Int: GraphKeyPoint]

    var body: some View {
        Chart {
            // === Lines ===
            ForEach(points, id: \.id) { point in
                LineMark(
                  x: .value(localized("ui.frame_capitalised"), point.baseFrame),
                  y: .value(localized("ui.keypoints_title"), point.keyPointCount)
                )
                  //.foregroundStyle(Color.byOffset(group.offset))
                //                        .foregroundStyle(by: .value(localized("ui.neighbor_offset"), group.offset))
                  .interpolationMethod(.linear)
            }
            
            // === Current frame indicator ===
            RuleMark(
              x: .value(localized("ui.current_frame"), viewModel.currentIndex)
            )
              .lineStyle(StrokeStyle(lineWidth: 2))
              .foregroundStyle(.red)
              .annotation(position: .top, alignment: .leading) {
                  Text(localized("ui.current"))
                    .font(.caption)
                    .foregroundColor(.red)
              }

            // === Hover indicator ===
            if let hoveredFrame {
                RuleMark(
                  x: .value(localized("ui.hover_frame"), hoveredFrame)
                )
                  .foregroundStyle(.gray.opacity(0.4))

                PointMark(
                  x: .value(localized("ui.frame_capitalised"), hoveredFrame),
                  y: .value(
                    localized("ui.key_points"),
                    keyPointsAt(frame: hoveredFrame)
                  )
                )
                  .symbolSize(60)
                  .annotation(position: .top) {
                      tooltipView(
                        frame: hoveredFrame
                      )
                  }
            }
        }
          .chartPlotStyle { $0.clipped() }
          .onChange(of: viewModel.currentIndex) { 
              ensureVisible(frame: viewModel.currentIndex)
          }
          .chartXScale(domain: xDomain)
//          .chartYScale(domain: 0 ... maxVisibleDeviation)
          .chartXAxisLabel(localized("ui.frame_index"))
          .chartYAxisLabel(localized("ui.number_of_key_points"))
          .chartLegend(.hidden)
          //.chartYScale(domain: symmetricDomain())
          .chartOverlay { proxy in
              GeometryReader { geo in
                  Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if let hoveredFrame {
                            viewModel.currentIndex = hoveredFrame
                        }
                    }
                    .simultaneousGesture(
                      DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            pan(by: value.translation.width)
                        }
                    )
                    .simultaneousGesture(
                      MagnificationGesture()
                        .onChanged { scale in
                            zoom(scale: scale)
                        }
                        .onEnded { _ in
                            lastMagnification = 1.0
                        }
                    )
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            updateHover(
                              location: location,
                              proxy: proxy,
                              geometry: geo
                            )
                        case .ended:
                            hoveredFrame = nil
                         //   hoveredOffset = nil
                        }
                    }
                    .scrollWheelZoom { zoom(by: $0) }
              }
          }
          .frame(minHeight: 320)
    }
    
    @State private var lastMagnification: CGFloat = 1.0

    private func zoom(scale: CGFloat) {
        let delta = scale / lastMagnification
        lastMagnification = scale
        zoom(by: Double(delta))
    }

    /// Zoom in by `delta` (more than 1) or out (less than 1) about the centre of what shows.
    private func zoom(by delta: Double) {
        let center = (xDomain.lowerBound + xDomain.upperBound) / 2
        let currentSpan = xDomain.upperBound - xDomain.lowerBound
        guard delta != 0 else { return }
        var newSpan = max(10, Int(Double(currentSpan) / delta))

        if newSpan > keyPoints.count { newSpan = keyPoints.count }
        if newSpan < 20 { newSpan = 20 }
        
        let maxFrame = keyPoints.count - 1
        let half = newSpan / 2

        let lower = max(0, center - half)
        let upper = min(maxFrame, center + half)

        xDomain = lower ... upper
    }

    
    private func pan(by translation: CGFloat) {
        let span = xDomain.upperBound - xDomain.lowerBound
        let delta = Int(Double(translation) * Double(span) / 300.0)

        shiftDomain(by: -delta)
    }

    private func shiftDomain(by delta: Int) {
        let maxFrame = keyPoints.count - 1

        let lower = max(0, xDomain.lowerBound + delta)
        let upper = min(maxFrame, lower + (xDomain.count - 1))

        if lower < upper { xDomain = lower ... upper }
    }
    
    static func makeKeyframePoints(_ keyPoints: [Int]) -> [GraphKeyPoint] {

        var points: [GraphKeyPoint] = []

        for (index, keyPointCount) in keyPoints.enumerated() {
            points.append(
              GraphKeyPoint(
                baseFrame: index,
                keyPointCount: keyPointCount
              )
            )
        }

        return points
    }

    private func ensureVisible(frame: Int) {
        guard !xDomain.contains(frame) else { return }

        let span = xDomain.upperBound - xDomain.lowerBound
        let lower = max(0, frame - span / 2)
        let upper = min(keyPoints.count - 1, lower + span)

        xDomain = lower ... upper
    }

}

struct AlignmentDeviationChart: View {

    /// Optional so an example chart can be hosted with no sequence at all: SwiftUI resolves a
    /// non-optional `@Environment(Type.self)` on every update, read or not, and traps when
    /// nothing provides it.  The real charts always sit under a view model.
    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel?

    let frames: [[AlignmentWarpInfoCodable]]

    let foregroundColor: Color
    
    @State private var hoveredFrame: Int?
    @State private var hoveredOffset: Int?

    @State private var xDomain: ClosedRange<Int>

    /// The points of an example chart (the "About the alignment charts" panel), taken as they
    /// are.  An example has no height slider, no current-frame line, no hover and no tap, so it
    /// reads nothing from the sequence (and never touches `viewModel`).
    private let examplePoints: [DeviationPoint]?

    private var isExample: Bool { examplePoints != nil }

    init(
      frames: [[AlignmentWarpInfoCodable]],
      foregroundColor: Color,
      imageWidth: Int = 0,
      imageHeight: Int = 0
    ) {
        self.init(
          index: PointIndex(AlignmentDeviationChart.deviationPoints(frames: frames,
                                                                    imageWidth: imageWidth,
                                                                    imageHeight: imageHeight)),
          frames: frames,
          examplePoints: nil,
          foregroundColor: foregroundColor,
          maxFrame: max(frames.count - 1, 0))
    }

    init(
      example points: [DeviationPoint],
      foregroundColor: Color
    ) {
        self.init(
          index: PointIndex(points),
          frames: [],
          examplePoints: points,
          foregroundColor: foregroundColor,
          maxFrame: max((points.map(\.baseFrame).max() ?? 0), 0))
    }

    // Computed once per input in init (the view is rebuilt when its parent passes new frames),
    // not on every access: partitioning the warps is not cheap and a render reads these often.
    private let points: [DeviationPoint]
    private let badPoints: [DeviationPoint]
    private let pointsByOffset: [(offset: Int, points: [DeviationPoint])]
    private let pointsByFrame: [Int: [DeviationPoint]]
    private let pointsByKey: [DeviationPoint.ID: DeviationPoint]

    private struct PointIndex {
        let points: [DeviationPoint]
        let badPoints: [DeviationPoint]
        let byOffset: [(offset: Int, points: [DeviationPoint])]
        let byFrame: [Int: [DeviationPoint]]
        let byKey: [DeviationPoint.ID: DeviationPoint]

        init(_ pts: [DeviationPoint]) {
            points = pts
            badPoints = pts.filter { !$0.isGood }
            byOffset = Dictionary(grouping: pts, by: \.offset)
              .map { offset, group in
                  (offset: offset, points: group.sorted { $0.baseFrame < $1.baseFrame })
              }
              .sorted { $0.offset < $1.offset }
            byFrame = Dictionary(grouping: pts, by: \.baseFrame)
            var k: [DeviationPoint.ID: DeviationPoint] = [:]
            for p in pts where k[p.id] == nil { k[p.id] = p }
            byKey = k
        }
    }

    private init(index: PointIndex, frames: [[AlignmentWarpInfoCodable]], examplePoints: [DeviationPoint]?, foregroundColor: Color, maxFrame: Int) {
        self.frames = frames
        self.foregroundColor = foregroundColor
        self.examplePoints = examplePoints
        self.points = index.points
        self.badPoints = index.badPoints
        self.pointsByOffset = index.byOffset
        self.pointsByFrame = index.byFrame
        self.pointsByKey = index.byKey
        _xDomain = State(initialValue: 0 ... maxFrame)
    }

    @State private var maxVisibleDeviation: Double = 50.0

    var body: some View {
        VStack(spacing: 2) {
            if !isExample {
            HStack(spacing: 4) {/*
                Text("\(Int(maxVisibleDeviation))")
                  .font(.caption2)
                  .foregroundColor(foregroundColor)
                  .monospacedDigit()*/
                Text(localized("ui.height_2"))
                  .font(.caption2)
                  .foregroundColor(foregroundColor)
                  .monospacedDigit()
                Slider(value: $maxVisibleDeviation, in: 5...100)
                  .frame(maxWidth: .infinity)
                  .frame(height: 30)
                Spacer()
            }
            }
            chartView
        }
    }

    private var chartView: some View {
        Chart {
            // === Lines ===
            ForEach(pointsByOffset, id: \.offset) { group in
                ForEach(group.points) { point in
                    LineMark(
                      x: .value(localized("ui.frame_capitalised"), point.baseFrame),
                      y: .value(localized("ui.deviation"), point.signedDeviation),
                      // One polyline per neighbor offset.  Without an explicit series
                      // Charts joins every point into a single line, so each offset's
                      // right end connects back to the next offset's left start (the
                      // "starburst"), and the whole line takes a single color.
                      series: .value(localized("ui.neighbor_offset"), group.offset)
                    )
                      .foregroundStyle(Color.byOffset(group.offset))
                      .interpolationMethod(.linear)
                }
            }

            // === Warps the alignment heuristics distrust ===
            //
            // A per-point `.opacity` on the LineMark above used to stand here, which is
            // why it carried an "XXX doesn't work" — a LineMark's style applies to the
            // segment it draws, so varying it per point cannot fade one reading out of a
            // continuous line.  A mark of its own can be seen.
            ForEach(badPoints) { point in
                PointMark(
                  x: .value(localized("ui.frame_capitalised"), point.baseFrame),
                  y: .value(localized("ui.deviation"), point.signedDeviation)
                )
                  .symbol(.circle)
                  .symbolSize(28)
                  .foregroundStyle(.red)
            }

            // === Current frame indicator ===
            if !isExample, let viewModel {
                RuleMark(
                  x: .value(localized("ui.current_frame"), viewModel.currentIndex)
                )
                  .lineStyle(StrokeStyle(lineWidth: 2))
                  .foregroundStyle(.red)
                  .annotation(position: .top, alignment: .leading) {
                      Text(localized("ui.current"))
                        .font(.caption)
                        .foregroundColor(.red)
                  }
            }

            // === Hover indicator ===
            if let hoveredFrame, let hoveredOffset {
                RuleMark(
                  x: .value(localized("ui.hover_frame"), hoveredFrame)
                )
                  .foregroundStyle(.gray.opacity(0.4))

                PointMark(
                  x: .value(localized("ui.frame_capitalised"), hoveredFrame),
                  y: .value(
                    localized("ui.deviation"),
                    deviationAt(frame: hoveredFrame, offset: hoveredOffset)
                  )
                )
                  .symbolSize(60)
                  .annotation(position: .top) {
                      tooltipView(
                        frame: hoveredFrame,
                        offset: hoveredOffset
                      )
                  }
            }
        }
          .chartPlotStyle { $0.clipped() }
          .onChange(of: isExample ? nil : viewModel?.currentIndex) { _, current in
              guard !isExample, let current else { return }
              ensureVisible(frame: current)
          }
          .chartXScale(domain: xDomain)
          .chartXAxisLabel {
              if !isExample {
                  Text(localized("ui.frame_index"))
                    .foregroundColor(foregroundColor)
              }
          }
          .chartYAxisLabel {
              if !isExample {
                  Text(localized("ui.deviation"))
                    .foregroundColor(foregroundColor)
              }
          }
          .chartLegend(.hidden)
          .chartYScale(domain: -maxVisibleDeviation ... maxVisibleDeviation)
          .chartXAxis {
              AxisMarks {
                  AxisGridLine()
                    .foregroundStyle(foregroundColor)
                  AxisTick()
                    .foregroundStyle(foregroundColor)
              }
          }
          .chartYAxis {
              AxisMarks {
                  AxisGridLine()
                    .foregroundStyle(foregroundColor)
                  AxisTick()
                    .foregroundStyle(foregroundColor)
              }
          }
          .chartOverlay { proxy in
              GeometryReader { geo in
                  if !isExample {
                  Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if let hoveredFrame, let viewModel {
                            viewModel.currentIndex = hoveredFrame
                        }
                    }
                    .simultaneousGesture(
                      DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            pan(by: value.translation.width)
                        }
                    )
                    .simultaneousGesture(
                      MagnificationGesture()
                        .onChanged { scale in
                            zoom(scale: scale)
                        }
                        .onEnded { _ in
                            lastMagnification = 1.0
                        }
                    )
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            updateHover(
                              location: location,
                              proxy: proxy,
                              geometry: geo
                            )
                        case .ended:
                            hoveredFrame = nil
                            hoveredOffset = nil
                        }
                    }
                    .scrollWheelZoom { zoom(by: $0) }
                  }
              }
          }
    }

    private func ensureVisible(frame: Int) {
        guard !xDomain.contains(frame) else { return }

        let span = xDomain.upperBound - xDomain.lowerBound
        let lower = max(0, frame - span / 2)
        let upper = min(frames.count - 1, lower + span)

        xDomain = lower ... upper
    }

    @State private var lastMagnification: CGFloat = 1.0

    private func zoom(scale: CGFloat) {
        let delta = scale / lastMagnification
        lastMagnification = scale
        zoom(by: Double(delta))
    }

    /// Zoom in by `delta` (more than 1) or out (less than 1) about the centre of what shows.
    private func zoom(by delta: Double) {
        let center = (xDomain.lowerBound + xDomain.upperBound) / 2
        let currentSpan = xDomain.upperBound - xDomain.lowerBound
        guard delta != 0 else { return }
        var newSpan = max(10, Int(Double(currentSpan) / delta))

        if newSpan > frames.count { newSpan = frames.count }
        if newSpan < 20 { newSpan = 20 }
        
        let maxFrame = frames.count - 1
        let half = newSpan / 2

        let lower = max(0, center - half)
        let upper = min(maxFrame, center + half)

        xDomain = lower ... upper
    }

    
    private func pan(by translation: CGFloat) {
        let span = xDomain.upperBound - xDomain.lowerBound
        let delta = Int(Double(translation) * Double(span) / 300.0)

        shiftDomain(by: -delta)
    }

    private func shiftDomain(by delta: Int) {
        let maxFrame = frames.count - 1

        let lower = max(0, xDomain.lowerBound + delta)
        let upper = min(maxFrame, lower + (xDomain.count - 1))

        if lower < upper { xDomain = lower ... upper }
    }
}

extension AlignmentDeviationChart {

    /// Flatten the per-frame neighbor sets into chart points, marking the warps the
    /// alignment heuristics distrust.
    ///
    /// Internal rather than private so the starTests target can check the marking against
    /// real homographies; nothing here touches the view or the environment.
    static func deviationPoints(
      frames: [[AlignmentWarpInfoCodable]],
      imageWidth: Int = 0,
      imageHeight: Int = 0
    ) -> [DeviationPoint] {

        var points: [DeviationPoint] = []

        for (baseFrameIndex, neighbors) in frames.enumerated() {
            // Which of this frame's warps the alignment heuristics distrust.  This used
            // to be hardcoded `true`, which made the tooltip's green/red deviation
            // reading meaningless — every warp read as good, including the ones the
            // pipeline went on to treat as doubtful.
            //
            // Distrusted is not the same as unused.  `validateMovingStarAlignment` keeps
            // a frame's measured set whole as long as enough of it stands up and the
            // cross-frame reciprocity check is satisfied, so a red reading here means
            // "the per-frame heuristics did not like this one", not "this was thrown
            // away" — see `HomographyResultsCodable.partitionWarps`.
            let suspect = Set(
              HomographyResultsCodable(for: baseFrameIndex, with: neighbors)
                .partitionWarps(imageWidth: imageWidth, imageHeight: imageHeight)
                .suspect.map(\.frameIndex)
            )

            for neighbor in neighbors {
                let offset = neighbor.frameIndex - baseFrameIndex
                guard offset != 0 else { continue }

                let signedDeviation =
                  offset > 0 ? neighbor.deviation : -neighbor.deviation

                points.append(
                  DeviationPoint(
                    baseFrame: baseFrameIndex,
                    offset: offset,
                    signedDeviation: signedDeviation,
                    alignmentState: neighbor.alignmentState,
                    isGood: !suspect.contains(neighbor.frameIndex)
                  )
                )
            }
        }

        return points
    }
}

private extension AlignmentDeviationChart {

    func updateHover(
        location: CGPoint,
        proxy: ChartProxy,
        geometry: GeometryProxy
    ) {
        guard let plotFrame = proxy.plotFrame else { return }
        let plotOrigin = geometry[plotFrame].origin
        let relativeX = location.x - plotOrigin.x
        let relativeY = location.y - plotOrigin.y

        guard
            let frame: Int = proxy.value(atX: relativeX),
            let deviation: Double = proxy.value(atY: relativeY)
        else { return }

        // Find closest offset at this frame
        let candidates = pointsByFrame[frame] ?? []

        guard let closest = candidates.min(by: {
            abs($0.signedDeviation - deviation) <
            abs($1.signedDeviation - deviation)
        }) else { return }

        hoveredFrame = frame
        hoveredOffset = closest.offset
    }

    func deviationAt(frame: Int, offset: Int) -> Double {
        pointsByKey[DeviationPoint.ID(baseFrame: frame, offset: offset)]?.signedDeviation ?? 0
    }
    func isGoodAt(frame: Int, offset: Int) -> Bool {
        pointsByKey[DeviationPoint.ID(baseFrame: frame, offset: offset)]?.isGood ?? false
    }

    func alignmentStateAt(frame: Int, offset: Int) -> AlignmentState {
        pointsByKey[DeviationPoint.ID(baseFrame: frame, offset: offset)]?.alignmentState ?? .unknown
    }
}


private extension AlignmentDeviationChart {

    func tooltipView(frame: Int, offset: Int) -> some View {
        let deviation = deviationAt(frame: frame, offset: offset)
  //      let keypoints = keyPointsAt(frame: frame, offset: offset)
        let isGood = isGoodAt(frame: frame, offset: offset)
        let alignmentState = alignmentStateAt(frame: frame, offset: offset)
        
        return VStack(alignment: .leading, spacing: 4) {
            Text(localized("ui.frame_n", frame))
                .font(.caption.bold())

            Text(localized("ui.neighbor_offset_value", offset > 0 ? "+" : "", offset))
                .font(.caption)

            Text(localized("ui.deviation_value", String(format: "%.3f", deviation)))
              .font(.caption.monospacedDigit())
              .foregroundColor(isGood ? .green : .red)

            Text(localized("ui.aligned_state", alignmentState))
              .font(.caption.monospacedDigit())
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(.background)
                .shadow(radius: 3)
        )
    }
}

//

private extension AlignmentKeypointsChart {

    func updateHover(
        location: CGPoint,
        proxy: ChartProxy,
        geometry: GeometryProxy
    ) {
        guard let plotFrame = proxy.plotFrame else { return }
        let plotOrigin = geometry[plotFrame].origin
        let relativeX = location.x - plotOrigin.x
        let relativeY = location.y - plotOrigin.y

        guard
            let frame: Int = proxy.value(atX: relativeX),
            let keypoints: Double = proxy.value(atY: relativeY)
        else { return }

        // Find closest offset at this frame
        let candidates = pointsByFrame[frame].map { [$0] } ?? []

        guard candidates.min(by: {
            abs($0.keyPointCount - Int(keypoints)) <
            abs($1.keyPointCount - Int(keypoints))
        }) != nil else { return }

        hoveredFrame = frame
//        hoveredOffset = closest.offset
    }


    func keyPointsAt(frame: Int) -> Int {
        pointsByFrame[frame]?.keyPointCount ?? 0
    }
}


private extension AlignmentKeypointsChart {

    func tooltipView(frame: Int) -> some View {
        let keypoints = keyPointsAt(frame: frame)
        
        return VStack(alignment: .leading, spacing: 4) {
            Text(localized("ui.frame_n", frame))
                .font(.caption.bold())

            Text(localized("ui.keypoints_n", keypoints))
                .font(.caption.monospacedDigit())
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(.background)
                .shadow(radius: 3)
        )
    }
}

struct OffsetLegendView: View {
    let offsets: [Int]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(localized("ui.neighbor_offset"))
                .font(.caption.bold())

            ForEach(offsets, id: \.self) { offset in
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(color(for: offset))
                        .frame(width: 16, height: 3)

                    Text(offset > 0 ? "+\(offset)" : "\(offset)")
                        .font(.caption.monospacedDigit())
                }
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(.background)
                .shadow(radius: 2)
        )
    }

    private func color(for offset: Int) -> Color {
        // MUST match chart mapping
        Color.byOffset(offset)
    }
}

extension Color {
    static func byOffset(_ offset: Int) -> Color {
        let palette: [Color] = [
            .blue, .green, .orange, .purple,
            .pink, .teal, .indigo, .brown
        ]
        return palette[(abs(offset) - 1) % palette.count]
    }
}

/// The four example charts of the "About the alignment charts" panel: a fixed or a moving
/// camera, a good alignment or one to watch.  Fixed data, drawn by the real
/// `AlignmentDeviationChart`; `gherkin/ui/vectors/alignmentExamples.json` holds sample points
/// the desktop client's `AlignmentExamples` gives too.
enum AlignmentExamples {
    static let frameCount = 48
    static let offsets = [-4, -3, -2, -1, 1, 2, 3, 4]

    static func points(moving: Bool, good: Bool) -> [DeviationPoint] {
        var out: [DeviationPoint] = []
        for frame in 0 ..< frameCount {
            for offset in offsets {
                let f = Double(frame)
                let o = Double(offset)
                var deviation: Double
                var isGood = true
                if moving {
                    deviation = o * (6 + 3 * sin(2 * Double.pi * f / 48)) + 0.6 * sin(1.3 * f + o)
                    if !good {
                        if frame >= 20 { deviation += 12 }
                        if offset == -2 && (30 ... 35).contains(frame) { deviation += 10 }
                        if (36 ... 44).contains(frame) { isGood = false }
                    }
                } else {
                    deviation = 6 * o + 0.4 * sin(1.7 * f + 0.9 * o)
                    if !good {
                        if frame == 15 || frame == 16 { deviation += 30; isGood = false }
                        if offset == 3 && frame >= 30 { deviation -= 8 }
                        if (38 ... 41).contains(frame) { isGood = false }
                    }
                }
                out.append(
                  DeviationPoint(
                    baseFrame: frame,
                    offset: offset,
                    signedDeviation: deviation,
                    alignmentState: .homographySuccess,
                    isGood: isGood
                  )
                )
            }
        }
        return out
    }
}

/// The circled "i" that asks for the explanation of the alignment charts.
struct AlignmentInfoButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "info.circle")
        }
          .buttonStyle(.borderless)
          .foregroundColor(.gray)
          .help(localized("ui.alignment_info_help"))
    }
}

/// What the alignment charts show and how to read them, in words a user who has never heard
/// of a homography can follow.  Shared by the processing modal, which draws it over itself,
/// and the alignment window, which presents it as a sheet.
struct AlignmentInfoContent: View {
    /// Whether the camera moved, which changes what the charts should look like.
    let cameraMoving: Bool
    let close: () -> Void

    private func section(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(localized(title))
              .font(.headline)
            Text(localized(body))
              .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// An example deviation chart, drawn by the real chart from fixed data; it reads nothing
    /// from the sequence, so the panel looks the same from the window and the modal.
    private func example(good: Bool) -> some View {
        AlignmentDeviationChart(
          example: AlignmentExamples.points(moving: cameraMoving, good: good),
          foregroundColor: .white
        )
          .frame(width: 240, height: 100)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(localized("ui.alignment_info_title"))
              .font(.title2)
            section("ui.alignment_info_what_title", "ui.alignment_info_what_body")
            section("ui.alignment_info_good_title",
                    cameraMoving ? "ui.alignment_info_good_body_moving" : "ui.alignment_info_good_body_fixed")
            example(good: true)
            section("ui.alignment_info_bad_title",
                    cameraMoving ? "ui.alignment_info_bad_body_moving" : "ui.alignment_info_bad_body_fixed")
            example(good: false)
            Text(localized("ui.alignment_info_use_body"))
              .font(.caption)
              .foregroundColor(.secondary)
              .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(localized("ui.done"), action: close)
                  .keyboardShortcut(.defaultAction)
            }
        }
          .padding(24)
          .starDialogStyle()
    }
}

/// `AlignmentInfoContent` as a card over a dimmed backdrop, for drawing on top of the
/// processing modal, which is itself an overlay and so cannot present a sheet over itself.
struct AlignmentInfoOverlay: View {
    let cameraMoving: Bool
    let close: () -> Void

    var body: some View {
        ZStack {
            Rectangle()
              .fill(Color.black.opacity(0.5))
              .contentShape(Rectangle())
              .onTapGesture(perform: close)
            AlignmentInfoContent(cameraMoving: cameraMoving, close: close)
              .frame(width: 540)
              .background(Color(white: 0.22))
              .environment(\.colorScheme, .dark)
              .cornerRadius(14)
              .shadow(radius: 24)
        }
    }
}

/// The waiting robot for empty windows.  Scaled down to fit a small window rather than clipped.
struct WaitingArt: View {
    var body: some View {
        Image(StarArt.waiting.rawValue)
          .resizable()
          .interpolation(.high)
          .scaledToFit()
          .frame(maxWidth: 160, maxHeight: 138)
          .accessibilityHidden(true)
    }
}
