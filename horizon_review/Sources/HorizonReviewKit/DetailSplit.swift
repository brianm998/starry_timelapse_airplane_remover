// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// The height the owner wants for the bottom of a `DetailSplit`. It lives in `UserDefaults`, not in the view, so that
/// it is kept when the detail is rebuilt for another submission and when the app is started again. What is shown is
/// clamped to the room there is; only the owner's own moves change what is kept.
struct InfoHeight: DynamicProperty {
  static let key = "detailInfoHeight"
  static let standard: Double = 180
  /// Anything shorter shows nothing of use, so it is put away.
  static let smallest: Double = 40
  /// What the viewer needs for its controls, its thumbnail strip and a picture above it.
  static let topMinimum: Double = 320
  /// How far one accessibility adjustment moves the edge.
  static let step: Double = smallest

  @AppStorage private var wanted: Double

  /// Without a store it uses the environment's default one.
  init(store: UserDefaults? = nil) {
    _wanted = AppStorage(wrappedValue: Self.standard, Self.key, store: store)
  }

  /// The height to show of `wanted`, with `available` points for the top and the bottom together. The top's minimum
  /// comes first: when both do not fit, the bottom shrinks.
  static func infoHeight(wanted: Double, available: Double, topMinimum: Double = topMinimum) -> Double {
    let height = min(max(wanted, 0), max(available - topMinimum, 0))
    return height < smallest ? 0 : height
  }

  func shown(available: Double, topMinimum: Double = topMinimum) -> Double {
    Self.infoHeight(wanted: wanted, available: available, topMinimum: topMinimum)
  }

  /// The edge was dragged `translation` points down from where the bottom was `start` high.
  func drag(from start: Double, by translation: Double, available: Double, topMinimum: Double = topMinimum) {
    let height = Self.infoHeight(wanted: start - translation, available: available, topMinimum: topMinimum)
    // a move that shows no change must not replace a height that a small window only clamps
    if height != shown(available: available, topMinimum: topMinimum) { wanted = height }
  }

  func reset() {
    wanted = Self.standard
  }
}

/// `top` above `bottom`, with an edge between them to drag. The bottom has the height the owner chose and the top
/// gets the rest.
struct DetailSplit<Top: View, Bottom: View>: View {
  private static var handle: Double { 8 }

  private let height: InfoHeight
  private let top: Top
  private let bottom: Bottom
  /// The bottom's height when the mouse went down.
  @State private var start: Double?

  init(store: UserDefaults? = nil, @ViewBuilder top: () -> Top, @ViewBuilder bottom: () -> Bottom) {
    height = InfoHeight(store: store)
    self.top = top()
    self.bottom = bottom()
  }

  var body: some View {
    GeometryReader { space in
      let available = max(space.size.height - Self.handle, 0)
      let shown = height.shown(available: available)
      VStack(spacing: 0) {
        top
          .frame(height: available - shown, alignment: .top)
          .clipped()
        edge(shown: shown, available: available)
        bottom
          .frame(height: shown)
          .clipped()
      }
    }
  }

  private func edge(shown: Double, available: Double) -> some View {
    ZStack {
      Divider()
      Capsule()
        .fill(Color.secondary.opacity(0.6))
        .frame(width: 36, height: 4)
    }
    .frame(height: Self.handle)
    .frame(maxWidth: .infinity)
    .contentShape(Rectangle())
    .pointerStyle(.rowResize)
    // measured in a space that stays put: the edge itself moves with the drag
    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
      .onChanged { drag in
        let from = start ?? shown
        start = from
        height.drag(from: from, by: drag.translation.height, available: available)
      }
      .onEnded { _ in start = nil })
    .onTapGesture(count: 2) { height.reset() }
    .accessibilityElement()
    .accessibilityLabel("Information height")
    .accessibilityValue("\(Int(shown)) points")
    .accessibilityAdjustableAction { direction in
      let by = direction == .increment ? InfoHeight.step : -InfoHeight.step
      height.drag(from: shown, by: -by, available: available)
    }
  }
}
