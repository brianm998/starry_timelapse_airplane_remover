import SwiftUI
import StarCore
import logging

struct ApplyAllDecisionTreeButton: View {
    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel
    
    var body: some View {
        Log.d("applyAllDecisionTreeButton")
        let action: () -> Void = {
            Log.d("applyAllDecisionTreeButton action")
            Task.detached(priority: .userInitiated) {
                Log.d("doh")
                do {
                    //Log.d("doh index \(viewModel.currentIndex) frame \(viewModel.frames[0].frame) have_all_frames \(viewModel.have_all_frames)")
                    if let frame = await viewModel.currentFrame {
                        let frameView = await viewModel.currentFrameView
                        await frame.loadOutliersWithNeighbours()
                        _ = await frame.applyDecisionTreeToAllOutliers(overwrite: !viewModel.classifyOnlyUnclassified,
                                                                       minimumSize: viewModel.minimumClassificationSize)
                        try await viewModel.render(frame: frame) {
                            Task {
                                await viewModel.refresh(frame: frame)
                                await frameView.setOutlierGroups()
                            }
                        }
                    } else {
                        Log.w("FUCK")
                    }
                } catch {
                    await viewModel.report(error: localized("ui.decision_tree_render_failed", error))
                }
            }
        }
        let shortcutKey: KeyEquivalent = "d"
        return Button(action: action) {
            Text(localized("ui.decision_tree_all"))
        }
          .keyboardShortcut(shortcutKey, modifiers: [])
          .help(localized("ui.apply_the_outlier_group_decision_tree_to_all"))
    }
}

/// "Decision Tree, All Frames": the decision tree over every frame at once (the desktop client's, ported).
struct ApplyDecisionTreeToAllFramesButton: View {
    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel

    var body: some View {
        Button(action: { viewModel.applyDecisionTreeToAllFrames() }) {
            Text(localized("ui.decision_tree_all_frames"))
        }
          .help(localized("ui.decision_tree_all_frames_help"))
    }
}
