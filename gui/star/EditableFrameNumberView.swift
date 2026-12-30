import SwiftUI
import StarCore

// a view that shows the current frame number being shown,
// and on tap, allows editing of what number to show.  When the bar is tight it is the digits alone.
struct EditableFrameNumberView: View {
    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel
    // One view at every level, so what is typed survives a resize.
    @Environment(\.bottomBarLevel) var level: BottomBarLevel

    @State private var editFrameNumberMode = false
    @State private var editFrameNumberModeString = ""

    @FocusState private var isFocused: Bool
    /// Lasts as long as the typing state above does, so a layout test can see that neither was thrown away.
    @State private var identity = UUID()
    
    var body: some View {
        field.preference(key: FrameNumberIdentity.self, value: identity)
    }

    private func startEditing() {
        editFrameNumberMode = true
        isFocused = true
    }

    @ViewBuilder private var field: some View {
        let frameNumberString = String(format: "%d", viewModel.currentIndex)
        if self.editFrameNumberMode {
            HStack {
                if level == .full {
                    Text(localized("ui.frame_2"))
                      .foregroundColor(.white)
                }
                TextField("\(frameNumberString)",
                          text: $editFrameNumberModeString)
                  .focused($isFocused)
                  .frame(maxWidth: 38)
                  .cursor(.arrow)
                  .onSubmit {
                      let filtered = editFrameNumberModeString.filter { "0123456789".contains($0) }
                      if let newIntValue = Int(filtered),
                         newIntValue >= 0,
                         newIntValue < self.viewModel.imageSequenceSize
                      {
                          self.viewModel.currentIndex = newIntValue
                          self.editFrameNumberMode = false
                          self.editFrameNumberModeString = ""
                      }
                  }
            }
        } else {
            let words = localized("ui.frame_n_lower", frameNumberString)
            Text(level == .full ? words : frameNumberString)
              .foregroundColor(.white)
              .help(level == .full ? "" : words)
              .accessibilityLabel(words)
              .accessibilityIdentifier("frame.number")
              .cursor(.iBeam)
              .onTapGesture(count: 1) { startEditing() }
              // the click, for VoiceOver (and for a test, which cannot click a window that is never key)
              .accessibilityAction { startEditing() }
        }
    }
}

/// Which `EditableFrameNumberView` is on screen: a new value means a new view, with nothing typed in it.
struct FrameNumberIdentity: PreferenceKey {
    static let defaultValue: UUID? = nil
    static func reduce(value: inout UUID?, nextValue: () -> UUID?) { value = value ?? nextValue() }
}
