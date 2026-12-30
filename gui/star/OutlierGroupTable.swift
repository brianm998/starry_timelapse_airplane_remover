import SwiftUI
import StarCore
import logging

typealias DTColumn = TableColumn<OutlierGroupTableRow,
                                 KeyPathComparator<OutlierGroupTableRow>,
                                 Text,
                                 Text>

enum WillRemoveType: Comparable {
    case willRemove
    case keep
    case unknown
}

struct OutlierGroupTableRow: Identifiable {
  
    var id = UUID()
    
    let name: UInt16
    let size: UInt
    let willRemove: Bool?
    let centerX: Int
    let centerY: Int
    
    var willRemoveType: WillRemoveType {
        if let willRemove = willRemove {
            if willRemove {
                return .willRemove
            } else {
                return .keep
            }
        } else {
            return .unknown
        }
    }
    
    // decision tree values
    let dt_size: Double
    let dt_width: Double
    let dt_height: Double
    let dt_centerX: Double
    let dt_centerY: Double
    let dt_minX: Double
    let dt_minY: Double
    let dt_maxX: Double
    let dt_maxY: Double
    let dt_hypotenuse: Double
    let dt_aspectRatio: Double
    let dt_fillAmount: Double
    let dt_surfaceAreaRatio: Double
    let dt_averagebrightness: Double
    let dt_medianBrightness: Double
    let dt_maxBrightness: Double
    let dt_numberOfNearbyOutliersInSameFrame: Double
    let dt_maxHoughTransformCount: Double
    let dt_pixelBorderAmount: Double
    let dt_averageLineVariance: Double
    let dt_lineLength: Double

    let dt_nearbyDirectOverlapScore: Double
    let dt_boundingBoxOverlapScore: Double
    let dt_lineIntensityScore: Double
    let dt_linePixelScore: Double
    let dt_borderBrightness : Double

    let dt_bunchCount : Double
    let dt_medianBunchSize : Double
    let dt_maxBunchSize : Double

    let dt_neighborLineThetaScore: Double
    let dt_neighborLineRhoScore: Double
    let dt_neighborLineSizeScore: Double
    let dt_neighborLineBrightnessScore: Double
    let dt_neighborLineDistanceScore: Double

    let dt_classificationScore: Double
    
    init(_ group: OutlierGroup) async {
        name = group.id
        size = group.size
        centerX = group.bounds.center.x
        centerY = group.bounds.center.y

        let shouldRemove = await group.shouldRemove()
        if let shouldRemove = shouldRemove {
            willRemove = shouldRemove.willRemove
        } else {
            willRemove = nil
        }

        dt_size = await group.decisionTreeValueAsync(for: .size)
        dt_width = await group.decisionTreeValueAsync(for: .width)
        dt_height = await group.decisionTreeValueAsync(for: .height)
        dt_centerX = await group.decisionTreeValueAsync(for: .centerX)
        dt_centerY = await group.decisionTreeValueAsync(for: .centerY)
        dt_minX = await group.decisionTreeValueAsync(for: .minX)
        dt_minY = await group.decisionTreeValueAsync(for: .minY)
        dt_maxX = await group.decisionTreeValueAsync(for: .maxX)
        dt_maxY = await group.decisionTreeValueAsync(for: .maxY)
        dt_hypotenuse = await group.decisionTreeValueAsync(for: .hypotenuse)
        dt_aspectRatio = await group.decisionTreeValueAsync(for: .aspectRatio)
        dt_fillAmount = await group.decisionTreeValueAsync(for: .fillAmount)
        dt_surfaceAreaRatio = await group.decisionTreeValueAsync(for: .surfaceAreaRatio)
        dt_averagebrightness = await group.decisionTreeValueAsync(for: .averagebrightness)
        dt_medianBrightness = await group.decisionTreeValueAsync(for: .medianBrightness)
        dt_maxBrightness = await group.decisionTreeValueAsync(for: .maxBrightness)
        dt_numberOfNearbyOutliersInSameFrame = await group.decisionTreeValueAsync(for: .numberOfNearbyOutliersInSameFrame)

        dt_maxHoughTransformCount = await group.decisionTreeValueAsync(for: .maxHoughTransformCount)

        dt_pixelBorderAmount = await group.decisionTreeValueAsync(for: .pixelBorderAmount)
        dt_averageLineVariance = await group.decisionTreeValueAsync(for: .averageLineVariance)
        dt_lineLength = await group.decisionTreeValueAsync(for: .lineLength)

        dt_nearbyDirectOverlapScore = await group.decisionTreeValueAsync(for: .nearbyDirectOverlapScore)
        dt_boundingBoxOverlapScore = await group.decisionTreeValueAsync(for: .boundingBoxOverlapScore)
        dt_lineIntensityScore = await group.decisionTreeValueAsync(for: .lineIntensityScore)
        dt_linePixelScore = await group.decisionTreeValueAsync(for: .linePixelScore)
        dt_borderBrightness = await group.decisionTreeValueAsync(for: .borderBrightness)

        dt_bunchCount = await group.decisionTreeValueAsync(for: .bunchCount)
        dt_medianBunchSize = await group.decisionTreeValueAsync(for: .medianBunchSize)
        dt_maxBunchSize = await group.decisionTreeValueAsync(for: .maxBunchSize)
        dt_neighborLineThetaScore = await group.decisionTreeValueAsync(for: .neighborLineThetaScore)
        dt_neighborLineRhoScore = await group.decisionTreeValueAsync(for: .neighborLineRhoScore)
        dt_neighborLineSizeScore = await group.decisionTreeValueAsync(for: .neighborLineSizeScore)
        dt_neighborLineBrightnessScore = await group.decisionTreeValueAsync(for: .neighborLineBrightnessScore)
        dt_neighborLineDistanceScore = await group.decisionTreeValueAsync(for: .neighborLineDistanceScore)
        dt_classificationScore = await classification(of: group)
    }
}

func classification(of group: OutlierGroup) async -> Double {
    guard let classifier = await currentClassifier.get(for: .all) else { return 0 }
    return await classifier.classification(of: group)
}

struct OutlierGroupTable: View {
    @Environment(ViewModel.self) var viewModel: ViewModel
    @Environment(OutlierWindowViewModel.self) var outlierWindowViewModel: OutlierWindowViewModel

    var closure: () -> Void

    public init(_ closure: @escaping () -> Void) {
        self.closure = closure
    }

    /// A column's title: its name in the catalogue, as the desktop's table and this window's column list say it.
    /// The keys are written out so that i18n/client_parity.py sees each one.
    static func header(for column: String) -> String {
        switch column {
        case "remove": return localized("ui.remove")
        case "size": return localized("ui.size")
        case "name": return localized("ui.name")
        case "width": return localized("ui.width")
        case "height": return localized("ui.height")
        case "centerX": return localized("ui.centerx")
        case "centerY": return localized("ui.centery")
        case "minX": return localized("ui.minx")
        case "minY": return localized("ui.miny")
        case "maxX": return localized("ui.maxx")
        case "maxY": return localized("ui.maxy")
        case "hypotenuse": return localized("ui.hypotenuse")
        case "aspectRatio": return localized("ui.aspectratio")
        case "fillAmount": return localized("ui.fillamount")
        case "surfaceAreaRatio": return localized("ui.surfacearearatio")
        case "averagebrightness": return localized("ui.averagebrightness")
        case "medianBrightness": return localized("ui.medianbrightness")
        case "maxBrightness": return localized("ui.maxbrightness")
        case "numberOfNearbyOutliersInSameFrame": return localized("ui.numberofnearbyoutliersinsameframe")
        case "maxHoughTransformCount": return localized("ui.maxhoughtransformcount")
        case "pixelBorderAmount": return localized("ui.pixelborderamount")
        case "averageLineVariance": return localized("ui.averagelinevariance")
        case "lineLength": return localized("ui.linelength")
        case "nearbyDirectOverlapScore": return localized("ui.nearbydirectoverlapscore")
        case "boundingBoxOverlapScore": return localized("ui.boundingboxoverlapscore")
        case "lineIntensityScore": return localized("ui.lineintensityscore")
        case "linePixelScore": return localized("ui.linepixelscore")
        case "borderBrightness": return localized("ui.borderbrightness")
        case "bunchCount": return localized("ui.bunchcount")
        case "medianBunchSize": return localized("ui.medianbunchsize")
        case "maxBunchSize": return localized("ui.maxbunchsize")
        case "neighborLineThetaScore": return localized("ui.neighborlinethetascore")
        case "neighborLineRhoScore": return localized("ui.neighborlinerhoscore")
        case "neighborLineSizeScore": return localized("ui.neighborlinesizescore")
        case "neighborLineBrightnessScore": return localized("ui.neighborlinebrightnessscore")
        case "neighborLineDistanceScore": return localized("ui.neighborlinedistancescore")
        case "classificationScore": return localized("ui.classification_score")
        default: return column
        }
    }

    var nameColumn: DTColumn {
        TableColumn(Self.header(for: "name"), value: \.id) { (row: OutlierGroupTableRow) in
            Text(String(row.name))
        }.width(min: 40, ideal: 60, max: 100)
    }
    
    var sizeColumn: DTColumn {
        TableColumn(Self.header(for: "size"), value: \.size) { (row: OutlierGroupTableRow) in
            Text(String(row.size))
        }.width(min: 40, ideal: 40, max: 80)
    }

    var yColumn: DTColumn {
        TableColumn("Y", value: \.centerY) { (row: OutlierGroupTableRow) in
            Text(String(row.centerY))
        }//}.width(min: 30, ideal: 40, max: 80)
    }

    func image(for type: WillRemoveType) -> Image {
        switch type {
        case .willRemove:
            return Image(systemName: "paintbrush")
        case .keep:
            return Image(systemName: "xmark.seal")
        case .unknown:
            return Image(systemName: "camera.metering.unknown")
        }
    }
    
    var willRemoveColumn: TableColumn<OutlierGroupTableRow,
                                     KeyPathComparator<OutlierGroupTableRow>,
                                     some View,
                                     Text> {
        TableColumn(Self.header(for: "remove"),
                    value: \OutlierGroupTableRow.willRemoveType) { (row: OutlierGroupTableRow) in
            // a click on the decision toggles the group, as the desktop's DecisionCell does
            Button { toggleDecision(of: row) } label: {
                image(for: row.willRemoveType)
            }.buttonStyle(.plain)
        }.width(min: 10, ideal: 20, max: 80)
    }

    /// What a click on a decision cell does to its group: the decision the Remove tool leaves (`OutlierGroupView.decisionAfterClick`,
    /// the rule a click on the group itself follows): undecided is removed, a decided group flips.  Returns the new decision.
    @discardableResult
    static func toggleDecision(of group: OutlierGroup, tool: ToolType = .remove) async -> RemoveReason {
        let decision = OutlierGroupView.decisionAfterClick(await group.shouldRemove(), tool: tool)
        _ = await group.shouldRemove(decision)
        return decision
    }

    /// The click on `row`'s decision cell: toggle that group in the current frame, queue the frame for its save, and show the new
    /// decision in the row.  Does not touch the table's selection.
    func toggleDecision(of row: OutlierGroupTableRow) {
        guard let sequence = viewModel.imageSequence else { return }
        let frameView = sequence.currentFrameView
        guard let outlierView = frameView.outlierViews?.first(where: { $0.name == row.name }) else { return }
        let group = outlierView.group
        let name = row.name
        Task {
            let decision = await Self.toggleDecision(of: group)
            // the frame's own group, as a click on the group updates it
            if let frame = frameView.frame,
               let frameGroup = await frame.getOutlierGroups()?.members[name]
            {
                _ = await frameGroup.shouldRemove(decision)
                await frame.markAsChanged()
            }
            var updated = await OutlierGroupTableRow(group)
            if let index = sequence.outlierGroupTableRows.firstIndex(where: { $0.name == name }) {
                updated.id = sequence.outlierGroupTableRows[index].id // the row stays selected
                sequence.outlierGroupTableRows[index] = updated
            }
        }
    }
    
    // add paint reason

    func tableColumn(for name: String,
                     value: KeyPath<OutlierGroupTableRow,Double>,
                     closure: @escaping (OutlierGroupTableRow) -> Double) -> DTColumn
    {
        TableColumn(Self.header(for: name), value: value) { (row: OutlierGroupTableRow) in
            Text(String(format: "%.5g", closure(row)))
        }//}.width(min: 40, ideal: 60, max: 100)
    }

    @State var sortOrder: [KeyPathComparator<OutlierGroupTableRow>] = [
      .init(\.size, order: SortOrder.forward)
    ]

    var body: some View {
        @Bindable var viewModel = viewModel

        return ZStack {
            if let viewModel = viewModel.imageSequence {
                self.mainView(viewModel)
                //        let displayDtSizeColumn = viewModel.outlierGroupTableDisplayGroups[.size] ?? true
                //let displayDtSizeColumn = true
            } else {
                VStack {
                    WaitingArt()
                    Text(localized("ui.no_image_sequence_loaded"))
                    Text(localized("ui.load_an_image_sequence_in_the_main_star_3"))
                }
            }
        }
    }

    func mainView(_ viewModel: ImageSequenceViewModel) -> some View {
        @Bindable var viewModel = viewModel
        return HStack {
            Spacer()
            VStack {
                Spacer()
                Text(localized("ui.info_about_n_outlier_groups", viewModel.outlierGroupTableRows.count))
                    .accessibilityIdentifier("outlier.window.count")
                Table(viewModel.outlierGroupTableRows,
                      selection: $viewModel.selectedOutliers,
                      sortOrder: $sortOrder)
                {
                    // current compiler can't take more than 10 columns at once here

                    if self.outlierWindowViewModel.showName { nameColumn }
                    willRemoveColumn
                    self.sizeColumn

    // not used now, it's ugly being scaled w/ image size, we show actual pixels in gui
//    var dtSizeColumn: DTColumn {
//        self.tableColumn(for: "size", value: \.dt_size) { $0.dt_size }
//    }
    
                    Group {
                        if self.outlierWindowViewModel.showWidth {
                            self.tableColumn(for: "width", value: \.dt_width) { $0.dt_width }
                        }

                        if self.outlierWindowViewModel.showHeight {
                            self.tableColumn(for: "height", value: \.dt_height) { $0.dt_height }
                        }
                        
                        if self.outlierWindowViewModel.showCenterX {
                            self.tableColumn(for: "centerX", value: \.dt_centerX) { $0.dt_centerX }
                        }
                        if self.outlierWindowViewModel.showCenterY {
                            //yColumn
                            self.tableColumn(for: "centerY", value: \.dt_centerY) { $0.dt_centerY }
                        }

                    }

                    Group {
                        if self.outlierWindowViewModel.showMinX {
                            self.tableColumn(for: "minX", value: \.dt_minX) { $0.dt_minX }
                        }
                        if self.outlierWindowViewModel.showMinY {
                            self.tableColumn(for: "minY", value: \.dt_minY) { $0.dt_minY }
                        }
                        if self.outlierWindowViewModel.showMaxX {
                            self.tableColumn(for: "maxX", value: \.dt_maxX) { $0.dt_maxX }
                        }
                        if self.outlierWindowViewModel.showMaxY {
                            self.tableColumn(for: "maxY", value: \.dt_maxY) { $0.dt_maxY }
                        }

                        if self.outlierWindowViewModel.showHypotenuse {
                            self.tableColumn(for: "hypotenuse", value: \.dt_hypotenuse) { $0.dt_hypotenuse }
                        }

                        if self.outlierWindowViewModel.showAspectRatio {
                            self.tableColumn(for: "aspectRatio", value: \.dt_aspectRatio) { $0.dt_aspectRatio }
                        }
                        if self.outlierWindowViewModel.showFillAmount {
                            self.tableColumn(for: "fillAmount", value: \.dt_fillAmount) { $0.dt_fillAmount }
                        }
                        if self.outlierWindowViewModel.showSurfaceAreaRatio {
                            self.tableColumn(for: "surfaceAreaRatio", value: \.dt_surfaceAreaRatio) { row in
                                row.dt_surfaceAreaRatio
                            }
                        }
                        if self.outlierWindowViewModel.showAveragebrightness {
                            self.tableColumn(for: "averagebrightness", value: \.dt_averagebrightness) { row in
                                row.dt_averagebrightness
                            }
                        }
                    }
                    Group {
                        if self.outlierWindowViewModel.showMedianBrightness {
                            self.tableColumn(for: "medianBrightness", value: \.dt_medianBrightness) { row in
                                row.dt_medianBrightness
                            }
                        }

                        if self.outlierWindowViewModel.showMaxBrightness {
                            self.tableColumn(for: "maxBrightness", value: \.dt_maxBrightness) { row in
                                row.dt_maxBrightness
                            }
                        }
                        if self.outlierWindowViewModel.showNumberOfNearbyOutliersInSameFrame {
                            self.tableColumn(for: "numberOfNearbyOutliersInSameFrame",
                                             value: \.dt_numberOfNearbyOutliersInSameFrame) { row in
                                row.dt_numberOfNearbyOutliersInSameFrame
                            }
                        }
                        if self.outlierWindowViewModel.showMaxHoughTransformCount {
                            self.tableColumn(for: "maxHoughTransformCount",
                                             value: \.dt_maxHoughTransformCount) { row in
                                row.dt_maxHoughTransformCount
                            }
                        }
                        if self.outlierWindowViewModel.showPixelBorderAmount {
                            self.tableColumn(for: "pixelBorderAmount",
                                             value: \.dt_pixelBorderAmount) { row in
                                row.dt_pixelBorderAmount
                            }
                        }
                        if self.outlierWindowViewModel.showAverageLineVariance {
                            self.tableColumn(for: "averageLineVariance",
                                             value: \.dt_averageLineVariance) { row in
                                row.dt_averageLineVariance
                            }
                        }
                        if self.outlierWindowViewModel.showLineLength {
                            self.tableColumn(for: "lineLength",
                                             value: \.dt_lineLength) { row in
                                row.dt_lineLength
                            }
                        }
                        if self.outlierWindowViewModel.showNearbyDirectOverlapScore {
                            self.tableColumn(for: "nearbyDirectOverlapScore",
                                             value: \.dt_nearbyDirectOverlapScore) { row in
                                row.dt_nearbyDirectOverlapScore
                            }
                        }
                    }
                    Group {
                        if self.outlierWindowViewModel.showBoundingBoxOverlapScore {
                            self.tableColumn(for: "boundingBoxOverlapScore",
                                             value: \.dt_boundingBoxOverlapScore) { row in
                                row.dt_boundingBoxOverlapScore
                            }
                        }
                        if self.outlierWindowViewModel.showLineIntensityScore {
                            self.tableColumn(for: "lineIntensityScore",
                                             value: \.dt_lineIntensityScore) { row in
                                row.dt_lineIntensityScore
                            }
                        }
                        if self.outlierWindowViewModel.showLinePixelScore {
                            self.tableColumn(for: "linePixelScore",
                                             value: \.dt_linePixelScore) { row in
                                row.dt_linePixelScore
                            }
                        }
                        if self.outlierWindowViewModel.showBorderBrightness {
                            self.tableColumn(for: "borderBrightness",
                                             value: \.dt_borderBrightness) { row in
                                row.dt_borderBrightness
                            }
                        }
                        if self.outlierWindowViewModel.showBunchCount {
                            self.tableColumn(for: "bunchCount",
                                             value: \.dt_bunchCount) { row in
                                row.dt_bunchCount
                            }
                        }
                        if self.outlierWindowViewModel.showMedianBunchSize {
                            self.tableColumn(for: "medianBunchSize",
                                             value: \.dt_medianBunchSize) { row in
                                row.dt_medianBunchSize
                            }
                        }
                        if self.outlierWindowViewModel.showMaxBunchSize {
                            self.tableColumn(for: "maxBunchSize",
                                             value: \.dt_maxBunchSize) { row in
                                row.dt_maxBunchSize
                            }
                        }
                    }
                    Group {
                        if self.outlierWindowViewModel.showNeighborLineThetaScore {
                            self.tableColumn(for: "neighborLineThetaScore",
                                             value: \.dt_neighborLineThetaScore) { row in
                                row.dt_neighborLineThetaScore
                            }
                        }
                        if self.outlierWindowViewModel.showNeighborLineRhoScore {
                            self.tableColumn(for: "neighborLineRhoScore",
                                             value: \.dt_neighborLineRhoScore) { row in
                                row.dt_neighborLineRhoScore
                            }
                        }
                        if self.outlierWindowViewModel.showNeighborLineSizeScore {
                            self.tableColumn(for: "neighborLineSizeScore",
                                             value: \.dt_neighborLineSizeScore) { row in
                                row.dt_neighborLineSizeScore
                            }
                        }
                        if self.outlierWindowViewModel.showNeighborLineBrightnessScore {
                            self.tableColumn(for: "neighborLineBrightnessScore",
                                             value: \.dt_neighborLineBrightnessScore) { row in
                                row.dt_neighborLineBrightnessScore
                            }
                        }
                        if self.outlierWindowViewModel.showNeighborLineDistanceScore {
                            self.tableColumn(for: "neighborLineDistanceScore",
                                             value: \.dt_neighborLineDistanceScore) { row in
                                row.dt_neighborLineDistanceScore
                            }
                            
                        }
                        if self.outlierWindowViewModel.showClassificationScore {
                            self.tableColumn(for: "classificationScore",
                                             value: \.dt_classificationScore) { row in
                                row.dt_classificationScore
                            }
                        }
                    }
                } .onChange(of: viewModel.selectedOutliers) { 
                    let newValue = viewModel.selectedOutliers
                    Log.d("selected outliers \(newValue)")
                    Task { await outlierWindowViewModel.loadLineInfo() }
                    if let frame = viewModel.outlierGroupWindowFrame {
                        let frameView = viewModel.frames[frame.frameIndex]
                        if let outlierViews = frameView.outlierViews {

                            for outlierView in outlierViews {
                                outlierView.isSelected = false
                            }
                            outlierWindowViewModel.selectedOutliers = []
                            
                            //var outlier_is_selected = false
                            for value in newValue {
                                if let row = viewModel.outlierGroupTableRows.first(where: { $0.id == value }) {
                                    Log.d("selected row \(row.name)")
                                    for outlierView in outlierViews {
                                        if outlierView.name == row.name {
                                            // set this outlier view to selected
                                            Log.d("outlier \(outlierView.name) is selected)")
                                            outlierView.isSelected = true

                                            outlierWindowViewModel.selectedOutliers.append(outlierView.group)
                                            break
                                        }
                                    }
                                }
                            }
                        } else {
                            Log.w("no frame")
                        }
                    }
                } .onChange(of: sortOrder) {
                    viewModel.outlierGroupTableRows.sort(using: sortOrder)
                } .task(id: viewModel.currentIndex) {
                    // the window follows the frame (E6)
                    await viewModel.fillOutlierGroupTableForCurrentFrame()
                } .task(id: viewModel.currentFrameView.outlierViews?.count) {
                    // ...and fills in once the frame's groups have been loaded
                    await viewModel.fillOutlierGroupTableForCurrentFrame()
                } .onDisappear() {
                    // without this selection will persist 
                    if let frame = viewModel.outlierGroupWindowFrame {
                        let frameView = viewModel.frames[frame.frameIndex]
                        if let outlierViews = frameView.outlierViews {
                            for outlierView in outlierViews {
                                outlierView.isSelected = false
                            }
                        }
                    }
                }
                
                Spacer()
            }
            Spacer()
        }.navigationTitle(viewModel.outlierGroupWindowFrame == nil ?
                                  OTHER_WINDOW_TITLE :
                                  localized("ui.outliers_for_frame", viewModel.outlierGroupWindowFrame!.frameIndex))
    }

}

