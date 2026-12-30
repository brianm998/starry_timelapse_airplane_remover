import Foundation
import SwiftUI

// a button with a system name

struct SystemButton: View {
    let shortcutEnabled: Bool

    let name: String
    let shortcutKey: KeyEquivalent
    let modifiers: EventModifiers
    let color: Color
    let size: CGFloat
    let toolTip: String
    let action: () -> Void

    init(named name: String,
         shortcutKey: KeyEquivalent,
         modifiers: EventModifiers = [],
         color: Color,
         size: CGFloat = 30,
         shortcutEnabled: Bool = true,
         toolTip: String,
         action: @escaping () -> Void)
    {
        self.name = name
        self.shortcutKey = shortcutKey
        self.modifiers = modifiers
        self.color = color
        self.size = size
        self.shortcutEnabled = shortcutEnabled
        self.toolTip = toolTip
        self.action = action
    }
    var body: some View {
        //Log.d("button \(name) using modifiers \(modifiers)")
        return ZStack {
            ShortcutButton(shortcutKey: shortcutKey,
                           modifiers: modifiers,
                           shortcutEnabled: shortcutEnabled,
                           action: action)
            
            Button(action: action) {
                buttonImage(name, size: size)
            }
              .buttonStyle(PlainButtonStyle())                            
              .help(toolTip)
              .foregroundColor(color)
        }
    }
}

/// An invisible button which holds a keyboard shortcut: beside the visible button in a `SystemButton`, or on its own for
/// a button there is no room for.
struct ShortcutButton: View {
    @Environment(\.hotkeysEnabled) private var hotkeysEnabled
    let shortcutKey: KeyEquivalent
    var modifiers: EventModifiers = []
    var shortcutEnabled = true
    let action: () -> Void

    var body: some View {
        Button("", action: action)
          .opacity(0)
          .keyboardShortcut(shortcutKey, modifiers: modifiers)
          .disabled(!(hotkeysEnabled && shortcutEnabled))
    }
}

/// Cleared while a dialog is up, so the keys of the buttons underneath stop answering.
private struct HotkeysEnabledKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    var hotkeysEnabled: Bool {
        get { self[HotkeysEnabledKey.self] }
        set { self[HotkeysEnabledKey.self] = newValue }
    }
}

public func buttonImage(_ name: String, size: CGFloat) -> some View {
    return Image(systemName: name)
      .resizable()
      .aspectRatio(contentMode: .fit)
      .frame(maxWidth: size,
             maxHeight: size,
             alignment: .center)
}
