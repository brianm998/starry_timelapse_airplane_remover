import SwiftUI
import StarCore

// controls below the selected frame and above the filmstrip and scrub slider

/// One row, `BottomBarRow.height` high at any window width, which scrolls sideways when its parts cannot fit (see
/// `BottomBarLayout.swift`).
struct BottomControls: View {
    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel

    var body: some View {
        let content = BottomBarContent(viewModel)
        // The `GeometryReader` keeps the bar from setting the window's minimum width.
        GeometryReader { geometry in
            let level = BottomBarLevel.level(available: geometry.size.width) { content.width($0) }
            ScrollView(.horizontal, showsIndicators: false) {
                BottomBarRow(minWidth: geometry.size.width) {
                    // Each part is in a container, so it stays one part when it has nothing to show (while playing).
                    HStack { BottomLeftView() }
                      .bottomBarPart(.left)

                    // the video playback buttons in the middle
                    VideoPlaybackButtons()
                      .frame(height: BottomBarRow.height, alignment: .center)
                      .fixedSize()
                      .bottomBarPart(.transport)

                    HStack { BottomRightView() }
                      .bottomBarPart(.right)
                }
                  .environment(\.bottomBarLevel, level)
            }
        }
          .frame(height: BottomBarRow.height)
          .bottomBarPart(.bar)
          // The sheets hang outside the scroll view, so no change of the bar's layout touches them.
          .background {
              if viewModel.interactionMode == .edit {
                  Color.clear
                    .frame(width: 0, height: 0)
                    .modifier(BottomBarSheets())
              }
          }
    }
}

// XXX move these
extension View {
    func readSize(onChange: @escaping (CGSize) -> Void) -> some View {
        background(
          GeometryReader { geometryProxy in
              Color.clear
                .preference(key: SizePreferenceKey.self, value: geometryProxy.size)
          }
        )
          .onPreferenceChange(SizePreferenceKey.self, perform: onChange)
    }
}

struct SizePreferenceKey: PreferenceKey {
  static let defaultValue: CGSize = .zero
  static func reduce(value: inout CGSize, nextValue: () -> CGSize) {}
}
