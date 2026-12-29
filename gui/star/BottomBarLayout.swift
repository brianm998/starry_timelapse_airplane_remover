import SwiftUI
import StarCore

// The bar under the frame (mode and view pickers, transport, status and buttons) is always one row `BottomBarRow.height`
// points high.  It never stacks: its items get shorter level by level, and what still does not fit scrolls sideways.
// The desktop's `BottomBarLayout.kt` is the same.

/// How short the bar's items are.  Each level keeps what the one before it shortened.
enum BottomBarLevel: Int, CaseIterable, Comparable {
    /// Everything in words.
    case full
    /// Status text as numbers and a dot, buttons as icons, "with" / "frames" dropped.
    case compact
    /// Also without the first / last frame buttons.
    case noEnds
    /// Also without the fast-skip pair.
    case noSkips
    /// The pickers are drop-down menus too.
    case menus

    static func < (lhs: BottomBarLevel, rhs: BottomBarLevel) -> Bool { lhs.rawValue < rhs.rawValue }

    /// The first level whose needed width fits, `menus` when none does (the bar then scrolls).
    static func level(available: CGFloat, needed: (BottomBarLevel) -> CGFloat) -> BottomBarLevel {
        allCases.first { needed($0) <= available } ?? .menus
    }
}

private struct BottomBarLevelKey: EnvironmentKey { static let defaultValue = BottomBarLevel.full }
extension EnvironmentValues {
    var bottomBarLevel: BottomBarLevel {
        get { self[BottomBarLevelKey.self] }
        set { self[BottomBarLevelKey.self] = newValue }
    }
}

/// What the bar's width depends on, and nothing else: not the current frame's counts, its state or playback, or the bar
/// would change level while scrubbing or playing.  Those texts are measured at their worst case.
struct BottomBarContent: Equatable {
    var mode: InteractionMode
    var isRunning: Bool
    var buttons: ProcessingButtonsLayout

    @MainActor init(_ viewModel: ImageSequenceViewModel) {
        self.mode = viewModel.interactionMode
        self.isRunning = viewModel.isProcessingFrames
        self.buttons = ProcessingButtonsLayout.current(
          isProcessingFrames: viewModel.isProcessingFrames,
          isRenderingVideo: viewModel.isRenderingVideo,
          completeCount: viewModel.frameStateMap[.complete]?.count ?? 0,
          frameCount: viewModel.frames.count,
          pendingHorizonRefinement: viewModel.hasPendingHorizonRefinement
        )
    }

    /// Stands in for any count the bar shows.
    static let worstNumber = 9999
    /// The transport as it is drawn when nothing is playing (measured; its buttons are symbols, the same in every language).
    static let transportWidth: CGFloat = 312
    private static let spacing: CGFloat = 8
    private static let optionPadding: CGFloat = 8
    private static let buttonPadding: CGFloat = 24

    /// The font of the bar's stacked counts, small enough for four lines in the row.
    static let countFontSize: CGFloat = 8

    /// The width the whole row needs at `level`.  Every level is the same width until the items differ between them.
    @MainActor func width(_ level: BottomBarLevel) -> CGFloat {
        leftWidth() + Self.transportWidth + rightWidth() + BottomBarRow.gap * 2
    }

    @MainActor private func text(_ texts: [String], _ font: NSFont = NSFont.preferredFont(forTextStyle: .body)) -> CGFloat {
        TextFit.widestWord(texts, font: font, wholeText: true)
    }

    @MainActor private func sum(_ widths: [CGFloat]) -> CGFloat {
        widths.reduce(0, +) + Self.spacing * CGFloat(max(0, widths.count - 1))
    }

    @MainActor private func leftWidth() -> CGFloat {
        let modes = InteractionMode.allCases.map { text([$0.localizedName]) + Self.optionPadding }
        let views = [FrameViewMode.original, .final].map { text([BottomLeftView.viewLabel($0)]) + Self.optionPadding }
        return sum([sum(modes), 6, text([localized("ui.with")]), sum(views), text([localized("ui.frames")])])
    }

    @MainActor private func rightWidth() -> CGFloat {
        let n = Self.worstNumber
        var pieces: [CGFloat] = []
        let stop = text([localized("ui.stop"), localized("ui.resume")]) + 16
        let spinner: CGFloat = 32
        let frameNumber = text([localized("ui.frame_n_lower", "\(n)")])
        guard mode == .edit else {
            if isRunning { pieces += [spinner, text([localized("ui.processing_n_more_frames", n)]), stop] }
            return sum(pieces + [frameNumber])
        }
        let counts = NSFont.systemFont(ofSize: Self.countFontSize)
        pieces.append(text([localized("ui.n_frames_in_purgatory", n), localized("ui.n_frames_waiting_to_save", n),
                            localized("ui.saving_n_frames", n)], counts))
        if isRunning { pieces += [spinner, text([localized("ui.n_frames_processing", n)]), stop] }
        pieces.append(text(FrameProcessingState.allCases.map { localized("ui.frame_is_state", $0.message) }) + 20)
        pieces.append(text([localized("ui.loading_outlier_views"), localized("ui.loading_outlier_trash_views")]))
        pieces.append(text([localized("ui.n_will_remove", n), localized("ui.n_will_keep", n),
                            localized("ui.n_undecided", n), localized("ui.n_in_trash", n)], counts))
        if buttons.showsProcess {
            pieces.append(text([localized("ui.process_frames"), localized("ui.show_progress")]) + Self.buttonPadding)
        }
        if buttons.showsRender { pieces.append(text([localized("ui.render_video")]) + Self.buttonPadding) }
        pieces.append(frameNumber)
        pieces.append(text(["⚙"], NSFont.systemFont(ofSize: BottomRightView.gearSize)))
        pieces.append(14) // the filmstrip chevron
        return sum(pieces)
    }
}

/// The parts of the bar that report where they are, for the layout tests.
enum BottomBarPart: Hashable { case bar, left, transport, right, frameNumber }

struct BottomBarFrames: PreferenceKey {
    static let defaultValue: [BottomBarPart: CGRect] = [:]
    static func reduce(value: inout [BottomBarPart: CGRect], nextValue: () -> [BottomBarPart: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension View {
    func bottomBarPart(_ part: BottomBarPart) -> some View {
        background(
          GeometryReader { proxy in
              Color.clear.preference(key: BottomBarFrames.self, value: [part: proxy.frame(in: .global)])
          }
        )
    }
}

/// The three parts of the bar in one row: the left one leading, the right one trailing, and the transport centred on the
/// whole width while neither side reaches it, otherwise moved just far enough not to overlap.  One view tree at every
/// width, so nothing in it is recreated as the window is resized.
struct BottomBarRow: Layout {
    static let height: CGFloat = 40
    /// The least space between the transport and a side that has something in it.
    static let gap: CGFloat = 8

    /// The width there is to fill; the row is wider than this only when its parts are.
    var minWidth: CGFloat

    struct Placement: Equatable {
        var width: CGFloat
        var transportX: CGFloat
        var rightX: CGFloat
    }

    static func placement(minWidth: CGFloat, left: CGFloat, transport: CGFloat, right: CGFloat) -> Placement {
        let leftEdge = left > 0 ? left + gap : 0
        let rightEdge = right > 0 ? right + gap : 0
        let width = max(minWidth, leftEdge + transport + rightEdge)
        let centred = (width - transport) / 2
        let transportX = min(max(centred, leftEdge), width - rightEdge - transport)
        return Placement(width: width, transportX: transportX, rightX: width - right)
    }

    private func sizes(_ subviews: Subviews) -> [CGSize] { subviews.map { $0.sizeThatFits(.unspecified) } }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let s = sizes(subviews)
        guard s.count == 3 else { return .zero }
        let placed = Self.placement(minWidth: minWidth, left: s[0].width, transport: s[1].width, right: s[2].width)
        return CGSize(width: placed.width, height: Self.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let s = sizes(subviews)
        guard s.count == 3 else { return }
        let placed = Self.placement(minWidth: minWidth, left: s[0].width, transport: s[1].width, right: s[2].width)
        for (i, x) in [0, placed.transportX, placed.rightX].enumerated() {
            subviews[i].place(at: CGPoint(x: bounds.minX + x, y: bounds.midY), anchor: .leading,
                              proposal: ProposedViewSize(width: s[i].width, height: nil))
        }
    }
}
