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
    /// The view mode when it is one the view picker does not list: the closed view menu says its name.
    var unlistedView: FrameViewMode?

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
        self.unlistedView = BottomLeftView.viewPickerModes.contains(viewModel.frameViewMode) ? nil : viewModel.frameViewMode
    }

    /// Stands in for any count the bar shows.
    static let worstNumber = 9999
    /// The transport as it is drawn when nothing is playing, so that pressing play does not change the level (measured;
    /// its buttons are symbols, the same in every language).  The widest of the display scales: a 1x display rounds the
    /// symbols up to whole points, a 2x one draws the row 2 pt narrower.
    static func transportWidth(_ level: BottomBarLevel) -> CGFloat {
        if level < .noEnds { return 313 }
        if level < .noSkips { return 237 }
        return 161
    }
    /// Between the items of the right side.
    static let spacing: CGFloat = 8
    private static let optionPadding: CGFloat = 8
    private static let buttonPadding: CGFloat = 24

    /// The widest of the icons the buttons show when tight.
    @MainActor static var buttonIconWidth: CGFloat {
        let configuration = NSImage.SymbolConfiguration(textStyle: .body)
        let symbols = [ProcessingButtonsView.processSymbol, ProcessingButtonsView.statusSymbol,
                       ProcessingButtonsView.renderSymbol]
        return symbols.compactMap {
            NSImage(systemSymbolName: $0, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)?.size.width
        }.max()?.rounded(.up) ?? 0
    }

    /// The font of the bar's stacked counts.
    static let countFontSize: CGFloat = 8
    static let countsColumnSpacing: CGFloat = 4
    /// The font of the saving and loading indicator, and the room for its icon.
    static let indicatorFontSize: CGFloat = 10
    private static let indicatorIconWidth: CGFloat = 16
    /// The dot that stands for "frame is ..." when tight.
    static let dotSize: CGFloat = 10

    /// The width the whole row needs at `level`.
    @MainActor func width(_ level: BottomBarLevel) -> CGFloat {
        leftWidth(level) + Self.transportWidth(level) + rightWidth(level) + BottomBarRow.gap * 2
    }

    /// The saving and loading indicator's reserved room.
    @MainActor var savingSlotWidth: CGFloat {
        Self.indicatorIconWidth + 2 + text(["\(Self.worstNumber)"], NSFont.systemFont(ofSize: Self.indicatorFontSize))
    }

    /// The fixed room of "frame is ..." at `full`: a run goes through every state, otherwise a frame is complete or not.
    @MainActor var stateSlotWidth: CGFloat {
        let states = isRunning ? FrameProcessingState.allCases : [.complete, .unprocessed]
        return text(states.map { localized("ui.frame_is_state", $0.message) })
    }

    /// The room of the two columns of outlier counts.
    @MainActor func countsSlotWidth(_ level: BottomBarLevel) -> CGFloat {
        let n = Self.worstNumber
        let font = NSFont.systemFont(ofSize: Self.countFontSize)
        func column(_ keys: [String]) -> CGFloat {
            text(level == .full ? keys.map { localized($0, n) } : ["\(n)"], font)
        }
        return column(["ui.n_will_remove", "ui.n_will_keep"]) + Self.countsColumnSpacing
          + column(["ui.n_undecided", "ui.n_in_trash"])
    }

    @MainActor private func text(_ texts: [String], _ font: NSFont = NSFont.preferredFont(forTextStyle: .body)) -> CGFloat {
        TextFit.widestWord(texts, font: font, wholeText: true)
    }

    @MainActor private func sum(_ widths: [CGFloat]) -> CGFloat {
        widths.reduce(0, +) + Self.spacing * CGFloat(max(0, widths.count - 1))
    }

    @MainActor func leftWidth(_ level: BottomBarLevel) -> CGFloat {
        let modeNames = InteractionMode.allCases.map(\.localizedName)
        let viewNames = BottomLeftView.viewPickerModes.map(BottomLeftView.viewLabel)
        if level == .menus {
            let unlisted = unlistedView.map { [$0.longName] } ?? []
            return sum([BottomBarMenu.width(modeNames), 6, BottomBarMenu.width(viewNames + unlisted)])
        }
        let modes = sum(modeNames.map { text([$0]) + Self.optionPadding })
        let views = sum(viewNames.map { text([$0]) + Self.optionPadding })
        guard level == .full else { return sum([modes, 6, views]) }
        return sum([modes, 6, text([localized("ui.with")]), views, text([localized("ui.frames")])])
    }

    @MainActor private func rightWidth(_ level: BottomBarLevel) -> CGFloat {
        let n = Self.worstNumber
        var pieces: [CGFloat] = []
        let stop = text([localized("ui.stop"), localized("ui.resume")]) + 16
        let spinner: CGFloat = 32
        let frameNumber = text([level == .full ? localized("ui.frame_n_lower", "\(n)") : "\(n)"])
        func run(_ key: String) -> [CGFloat] {
            [spinner, text([level == .full ? localized(key, n) : "\(n)"]), stop]
        }
        guard mode == .edit else {
            if isRunning { pieces += run("ui.processing_n_more_frames") }
            return sum(pieces + [frameNumber])
        }
        pieces.append(savingSlotWidth)
        if isRunning { pieces += run("ui.n_frames_processing") }
        pieces.append(level == .full ? stateSlotWidth : Self.dotSize)
        pieces.append(countsSlotWidth(level))
        pieces.append(5) // the space before the buttons
        func button(_ keys: [String]) -> CGFloat {
            (level == .full ? text(keys.map { localized($0) }) : Self.buttonIconWidth) + Self.buttonPadding
        }
        if buttons.showsProcess { pieces.append(button(["ui.process_frames", "ui.show_progress"])) }
        if buttons.showsRender { pieces.append(button(["ui.render_video"])) }
        pieces.append(frameNumber)
        pieces.append(text(["⚙"], NSFont.systemFont(ofSize: BottomRightView.gearSize)))
        pieces.append(14) // the filmstrip chevron
        return sum(pieces)
    }
}

/// The parts of the bar that report where they are, for the layout tests.
enum BottomBarPart: Hashable {
    case bar, left, transport, right, frameNumber
    case saving, stop, state, remove, keep, undecided, trash
    case process, render
}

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
