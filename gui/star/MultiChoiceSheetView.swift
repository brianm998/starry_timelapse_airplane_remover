import SwiftUI
import StarCore
import logging

public enum MultiChoicePaintType: String, Equatable, CaseIterable {
    case remove
    case keep

    var localizedName: String {
        switch self {
        case .remove: localized("multi_paint.remove")
        case .keep: localized("multi_paint.keep")
        }
    }
}

struct MultiChoiceSheetView: View {
    @Binding var isVisible: Bool
    @Binding var multiChoicePaintType: MultiChoicePaintType
    @Binding var multiChoiceType: MultiSelectionType
    @Binding var frames: [FrameViewModel]
    @Binding var currentIndex: Int
    @Binding var number_of_frames: Int
    let multiChoiceOutlierView: OutlierGroupView
    
    var body: some View {
        HStack {
            Spacer()
            VStack {
                Spacer()
                Text(localized("ui.change_all_overlapping_outliers_in_other"))
                
                // the ids of the choices, which a UI test presses: "multichoice.paint.*" and "multichoice.range.*" (the case names)
                HStack(spacing: 6) {
                    ForEach(MultiChoicePaintType.allCases, id: \.self) { value in
                        ChoiceButton(title: value.localizedName, selected: multiChoicePaintType == value,
                                     identifier: "multichoice.paint.\(value.rawValue)") { multiChoicePaintType = value }
                    }
                }

                Text(localized("ui.what_frames_should_we_modify"))
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(MultiSelectionType.allCases, id: \.self) { value in
                        ChoiceButton(title: value.localizedName, selected: multiChoiceType == value,
                                     identifier: "multichoice.range.\(value.idName)", radio: true) { multiChoiceType = value }
                    }
                }
                  .frame(minWidth: 280)

                
                Group {
                    switch multiChoiceType {
                    case .all:
                        switch multiChoicePaintType {
                        case .remove:
                            Text(localized("ui.overlap.paint.all", frames.count))
                        case .keep:
                            Text(localized("ui.overlap.clear.all", frames.count))
                        }

                    case .allAfter:
                        let numFrames = frames.count - currentIndex
                        switch multiChoicePaintType {
                        case .remove:
                            Text(localized("ui.overlap.paint.after", numFrames, currentIndex))
                        case .keep:
                            Text(localized("ui.overlap.clear.after", numFrames, currentIndex))
                        }

                    case .allBefore:
                        let numFrames = currentIndex + 1
                        switch multiChoicePaintType {
                        case .remove:
                            Text(localized("ui.overlap.paint.before", numFrames, currentIndex))
                        case .keep:
                            Text(localized("ui.overlap.clear.before", numFrames, currentIndex))
                        }

                    case .someAfter:
                        Spacer().frame(minHeight: 30)

                    case .someBefore:
                        Spacer().frame(minHeight: 30)

                    }
                }
                  // the id a UI test finds the sheet's sentence by (`gherkin/ui/ids.json`)
                  .accessibilityIdentifier("multichoice.summary")

                HStack {
                    switch multiChoiceType {
                    case .all:
                        switch multiChoicePaintType {
                        case .remove:
                            Button(localized("ui.remove")) {
                                // paint all overapping outliers
                                self.updateFrames(shouldRemove: true)
                                self.isVisible = false
                            }
                              .keyboardShortcut(.defaultAction)
                              .disabled(multiChoiceType.refusesCount(number_of_frames))
                              .accessibilityIdentifier("multichoice.apply")
                        case .keep:
                            Button(localized("ui.keep")) {
                                // XXX clear all overapping outliers
                                self.updateFrames(shouldRemove: false)
                                self.isVisible = false
                            }
                              .keyboardShortcut(.defaultAction)
                              .disabled(multiChoiceType.refusesCount(number_of_frames))
                              .accessibilityIdentifier("multichoice.apply")
                        }
                    case .allAfter:
                        switch multiChoicePaintType {
                        case .remove:
                            Button(localized("ui.remove")) {
                                // paint all overapping outliers
                                // after and including currentIndex
                                self.updateFrames(shouldRemove: true,
                                                  startIndex: currentIndex)
                                self.isVisible = false
                            }
                              .keyboardShortcut(.defaultAction)
                              .disabled(multiChoiceType.refusesCount(number_of_frames))
                              .accessibilityIdentifier("multichoice.apply")
                        case .keep:
                            Button(localized("ui.keep")) {
                                // clear all overapping outliers
                                // after and including currentIndex
                                self.updateFrames(shouldRemove: false,
                                                  startIndex: currentIndex)
                                self.isVisible = false
                            }
                              .keyboardShortcut(.defaultAction)
                              .disabled(multiChoiceType.refusesCount(number_of_frames))
                              .accessibilityIdentifier("multichoice.apply")
                        }
                    case .allBefore:
                        switch multiChoicePaintType {
                        case .remove:
                            Button(localized("ui.remove")) {
                                // paint all overapping outliers
                                // before and including currentIndex
                                self.updateFrames(shouldRemove: true,
                                                  startIndex: 0,
                                                  endIndex: currentIndex)
                                self.isVisible = false
                            }
                              .keyboardShortcut(.defaultAction)
                              .disabled(multiChoiceType.refusesCount(number_of_frames))
                              .accessibilityIdentifier("multichoice.apply")
                        case .keep:
                            Button(localized("ui.keep")) {
                                // clear all overapping outliers
                                // before and including currentIndex
                                self.updateFrames(shouldRemove: false,
                                                  startIndex: 0,
                                                  endIndex: currentIndex)
                                self.isVisible = false
                            }
                              .keyboardShortcut(.defaultAction)
                              .disabled(multiChoiceType.refusesCount(number_of_frames))
                              .accessibilityIdentifier("multichoice.apply")
                        }

                    case .someAfter:
                        HStack {
                            switch multiChoicePaintType {
                            case .remove:
                                Button(localized("ui.remove")) {
                                    // paint overapping outliers in
                                    // currentIndex and number_of_frames after
                                    self.updateFrames(shouldRemove: true,
                                                      startIndex: currentIndex,
                                                      endIndex: currentIndex + number_of_frames)
                                    self.isVisible = false
                                }
                                  .keyboardShortcut(.defaultAction)
                                  .disabled(multiChoiceType.refusesCount(number_of_frames))
                                  .accessibilityIdentifier("multichoice.apply")
                            case .keep:
                                Button(localized("ui.keep")) {
                                    // clear overapping outliers in
                                    // currentIndex and number_of_frames after
                                    self.updateFrames(shouldRemove: false,
                                                      startIndex: currentIndex,
                                                      endIndex: currentIndex + number_of_frames)
                                    self.isVisible = false
                                }
                                  .keyboardShortcut(.defaultAction)
                                  .disabled(multiChoiceType.refusesCount(number_of_frames))
                                  .accessibilityIdentifier("multichoice.apply")
                            }
                            Text(localized("ui.the_next"))
                            TextField("", value: $number_of_frames, format: .number)
                              .frame(maxWidth: 40)
                              .accessibilityIdentifier("multichoice.count")
                            Text(localized("ui.frames"))
                        }
                    case .someBefore:
                        HStack {
                            switch multiChoicePaintType {
                            case .remove:
                                Button(localized("ui.remove")) {
                                    // paint overapping outliers in
                                    // currentIndex and number_of_frames before
                                    self.updateFrames(shouldRemove: true,
                                                      startIndex: currentIndex - number_of_frames,
                                                      endIndex: currentIndex)
                                    self.isVisible = false
                                }
                                  .keyboardShortcut(.defaultAction)
                                  .disabled(multiChoiceType.refusesCount(number_of_frames))
                                  .accessibilityIdentifier("multichoice.apply")
                            case .keep:
                                Button(localized("ui.keep")) {
                                    // clear overapping outliers in
                                    // currentIndex and number_of_frames before
                                    self.updateFrames(shouldRemove: false,
                                                      startIndex: currentIndex - number_of_frames,
                                                      endIndex: currentIndex)
                                    self.isVisible = false
                                }
                                  .keyboardShortcut(.defaultAction)
                                  .disabled(multiChoiceType.refusesCount(number_of_frames))
                                  .accessibilityIdentifier("multichoice.apply")
                            }
                            Text(localized("ui.the_previous"))
                            TextField("", value: $number_of_frames, format: .number)
                              .frame(maxWidth: 40)
                              .accessibilityIdentifier("multichoice.count")
                            Text(localized("ui.frames"))
                        }
                    }
                    Button(localized("ui.cancel")) {
                        self.isVisible = false
                    }
                      .keyboardShortcut(.cancelAction)
                      .accessibilityIdentifier("multichoice.cancel")
                }
                Spacer()
            }
            Spacer()
        }
        .starDialogStyle()
    }

    private func updateFrames(shouldRemove: Bool,
                              startIndex: Int = 0,
                              endIndex: Int? = nil)
    {
        Log.d("update frames shouldRemove \(shouldRemove) startIndex \(startIndex) endIndex \(String(describing: endIndex))")
        let end = endIndex ?? frames.count
        let targets = frames.filter { $0.frameIndex >= startIndex && $0.frameIndex <= end }
        let group = multiChoiceOutlierView.groupViewModel.group
        Task { await Self.apply(shouldRemove: shouldRemove, overlapping: group, to: targets) }
    }

    /// Decide the groups overlapping `group` in each of `frames` and save the decisions. Returns when
    /// every frame is done.
    static func apply(shouldRemove: Bool, overlapping group: OutlierGroup, to frames: [FrameViewModel]) async {
        let edits = frames.compactMap { frameView -> Task<Void, Never>? in
            guard let frame = frameView.frame else { return nil }
            let sequence = frameView.sequence
            return Task {
                await runOutlierEdit(frameIndex: frame.frameIndex, reportingTo: sequence) {
                    // frames away from the current one have no groups in memory; a saved file that
                    // cannot be read is reported
                    try await frame.loadOutliers(loadOnly: true)
                    _ = await frame.userSelectAllOutliers(toShouldRemove: shouldRemove, overlapping: group)
                    // save outlier paintability changes here
                    await frame.writeOutliersRemoveReasons()
                }
            }
        }
        for edit in edits { await edit.value }
    }
}
