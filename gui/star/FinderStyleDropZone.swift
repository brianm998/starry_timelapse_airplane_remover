import SwiftUI

import StarCore

/// Whether a file drag is in the start window, which makes the drop zone grow to cover it.  Entering sets it; leaving or
/// dropping clears it (the desktop's `DropExpansion`).
struct DropExpansion: Equatable {
    private(set) var expanded = false
    /// What `onDrop(isTargeted:)` reports: true when a drag enters the window, false when it leaves.
    mutating func targetChanged(_ targeted: Bool) { expanded = targeted }
    mutating func dropped() { expanded = false }
}

/// Where the zone sits, in the start view's "startWindow" coordinate space, so the grown rectangle can start from it.
struct DropZoneFrameKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

struct FinderStyleDropZone: View {
    /// A file drag is in the window (not just over the zone): the window-level target sets it.
    var isTargeted = false
    /// A click on the zone, which the desktop client's zone has too: it opens the image sequence chooser.
    var onTap: () -> Void = {}

    /// The picture in the zone: the catching robot while a file is dragged over it, the drop target otherwise.
    static func art(isTargeted: Bool) -> StarArt {
        isTargeted ? .dropHover : .drop
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [5]))
                .foregroundColor(isTargeted ? Color.accentColor : .white/*Color.secondary*/)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(isTargeted ? Color.accentColor.opacity(0.15) : Color.clear)
                )
                .shadow(color: isTargeted ? Color.accentColor.opacity(0.7) : Color.clear,
                        radius: isTargeted ? 8 : 0)
                .animation(.easeInOut(duration: 0.15), value: isTargeted)
                // While a drag is in the window the growing rectangle drawn by InitialView is the border.
                .opacity(isTargeted ? 0 : 1)

            VStack(spacing: 6) {
                // Both pictures sit in the same 96 pt box, so the zone keeps its size when one replaces the other.
                ArtImage(FinderStyleDropZone.art(isTargeted: isTargeted))
                    .frame(width: 96, height: 96)
                Text(localized("ui.drop_a_video_an_image_sequence_or_an"))
                  .foregroundColor(.white)
                    .font(.headline)
            }
        }
        .frame(minWidth: 280, minHeight: 150)
        .background(GeometryReader { geo in
            Color.clear.preference(key: DropZoneFrameKey.self, value: geo.frame(in: .named("startWindow")))
        })
        .padding()
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .help(localized("ui.load_an_image_sequence_yet_to_be_processed"))
        .accessibilityIdentifier("startup.dropzone")
    }

}
