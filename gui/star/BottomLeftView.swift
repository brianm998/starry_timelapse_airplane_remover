import SwiftUI
import StarCore
import logging

// controls on the bottom left of the screen,
// below the image frame and above the filmstrip and scrub bar

struct BottomLeftView: View {
    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel
    @Environment(\.bottomBarLevel) private var level

    let pickerWidth: CGFloat = 160

    /// The view picker's labels, from the catalogue (the desktop client's pickers read the same two keys).
    static func viewLabel(_ mode: FrameViewMode) -> String {
        localized(mode == .final ? "ui.view_processed" : "ui.view_original")
    }

    /// The two images the view picker chooses between.
    static let viewPickerModes: [FrameViewMode] = [.original, .final]

    /// What the closed view menu says.  Grid's "Show" can set a mode the picker does not list, which keeps its own name.
    static func currentViewName(_ mode: FrameViewMode) -> String {
        viewPickerModes.contains(mode) ? viewLabel(mode) : mode.longName
    }

    static func modeIdentifier(_ mode: InteractionMode) -> String {
        switch mode {
        case .edit: return "mode.edit"
        case .scrub: return "mode.scrub"
        case .grid: return "mode.grid"
        }
    }

    /// The mode menu's options, in the picker's order.
    static func modeChoices(_ viewModel: ImageSequenceViewModel) -> [BottomBarChoice] {
        InteractionMode.allCases.map { mode in
            BottomBarChoice(id: modeIdentifier(mode), title: mode.localizedName,
                            isCurrent: viewModel.interactionMode == mode, isEnabled: true,
                            select: { viewModel.interactionMode = mode })
        }
    }

    /// The view menu's options, in the picker's order; one the frame has no image of is off.
    static func viewChoices(_ viewModel: ImageSequenceViewModel) -> [BottomBarChoice] {
        viewPickerModes.map { mode in
            BottomBarChoice(id: mode == .final ? "view.final" : "view.original", title: viewLabel(mode),
                            isCurrent: viewModel.frameViewMode == mode,
                            isEnabled: viewModel.currentFrameView.hasImage(type: mode),
                            select: { viewModel.frameViewMode = mode })
        }
    }

    var body: some View {
        @Bindable var viewModel = viewModel

        return HStack {
            if viewModel.videoPlaying {
                Group { }
            } else {
                HStack {
                    if level < .menus {
                        pickers
                    } else {
                        menus
                    }
                }
            }
        }
    }

    @ViewBuilder private var menus: some View {
        BottomBarMenu(identifier: "mode.menu", current: viewModel.interactionMode.localizedName,
                      options: InteractionMode.allCases.map(\.localizedName),
                      choices: Self.modeChoices(viewModel))
          .disabled(viewModel.videoPlaying || viewModel.modeSwitchingDisabled)
          .help(localized("ui.interaction_mode_help"))
        Spacer().frame(maxWidth: 6, maxHeight: 10)
        BottomBarMenu(identifier: "view.menu", current: Self.currentViewName(viewModel.frameViewMode),
                      options: Self.viewPickerModes.map(Self.viewLabel),
                      choices: Self.viewChoices(viewModel))
    }

    @ViewBuilder private var pickers: some View {
        @Bindable var viewModel = viewModel
        let foobar = 134.0/255.0 // XXX make a custom color from these
        let foobar2 = 138.0/255.0

        StarPicker(selection: $viewModel.interactionMode, identifier: Self.modeIdentifier) { value, isEnabled in
            Text(value.localizedName)
              .foregroundColor(isEnabled ? .black : .yellow)
            //                                  .onTapGesture { _ in
            //                                      viewModel.frameViewMode = value
            //                                  }
        }
        //.frame(width: pickerWidth)
        //                              .background(Color(red: foobar, green: foobar, blue: foobar2))
        //                              .cornerRadius(5)
          .disabled(viewModel.videoPlaying || viewModel.modeSwitchingDisabled)
          .help(localized("ui.interaction_mode_help"))
        Spacer().frame(maxWidth: 6, maxHeight: 10)
        if level == .full {
            Text(localized("ui.with"))
              .foregroundColor(.white)
        }

        LimitedSelectionPicker(selection: $viewModel.frameViewMode) { value, isEnabled in
            if value == .original || value == .final {
                let name = value == .final ? "view.final" : "view.original"
                if viewModel.currentFrameView.hasImage(type: value) {
                    Text(Self.viewLabel(value))
                      .foregroundColor(isEnabled ? .black : .yellow)
                      .padding(4)
                      .onTapGesture { _ in
                          viewModel.frameViewMode = value
                      }
                      .optionIdentity(name, selected: viewModel.frameViewMode == value)
                } else {
                    Text(Self.viewLabel(value))
                      .foregroundColor(/*isEnabled ? .white : */ .gray)
                      .padding(4)
                      .optionIdentity(name, selected: viewModel.frameViewMode == value)
                }
            } else {
                Group { }
            }
        }
        .background(Color(red: foobar, green: foobar, blue: foobar2))
        .cornerRadius(5)

        if level == .full {
            Text(localized("ui.frames"))
              .foregroundColor(.white)
        }
    }
}

/// One option of a tight bar's drop-down menus.
struct BottomBarChoice: Identifiable {
    /// The option's id in `gherkin/ui/ids.json`, the same as the picker's.
    let id: String
    let title: String
    let isCurrent: Bool
    let isEnabled: Bool
    let select: @MainActor () -> Void
}

/// A picker as a drop-down menu: closed, a white pill like the picker's with the current choice and a small arrow, as
/// wide as its widest option.  The desktop's `BottomBarMenu` is the same.
struct BottomBarMenu: View {
    static let arrowWidth: CGFloat = 10
    static let arrowSpacing: CGFloat = 4
    static let padding: CGFloat = 4

    let identifier: String
    let current: String
    let options: [String]
    let choices: [BottomBarChoice]

    /// The room of the widest of `titles` in the menu's font.
    static func titleWidth(_ titles: [String]) -> CGFloat {
        TextFit.widestWord(titles, font: NSFont.preferredFont(forTextStyle: .body), wholeText: true)
    }

    /// How wide the closed menu is when the widest it may say is one of `titles`.
    static func width(_ titles: [String]) -> CGFloat {
        titleWidth(titles) + arrowSpacing + arrowWidth + padding * 2
    }

    var body: some View {
        Menu {
            ForEach(choices) { choice in
                Toggle(isOn: Binding(get: { choice.isCurrent }, set: { _ in choice.select() })) {
                    Text(choice.title)
                }
                  .accessibilityIdentifier(choice.id)
                  .disabled(!choice.isEnabled)
            }
        } label: {
            HStack(spacing: Self.arrowSpacing) {
                Text(current)
                  .frame(minWidth: Self.titleWidth(options), alignment: .leading)
                Image(systemName: "chevron.down")
                  .font(.system(size: 8))
                  .frame(width: Self.arrowWidth)
            }
              .foregroundColor(.black)
              .padding(Self.padding)
              .background(.white)
              .cornerRadius(5)
        }
          .menuStyle(.button)
          .buttonStyle(.plain)
          .menuIndicator(.hidden)
          .fixedSize()
          .accessibilityIdentifier(identifier)
          .accessibilityLabel(current)
    }
}
