import XCTest
import SwiftUI
import StarCore
// The app target is named `Star`, not `star` — the lowercase name belongs to the .xcodeproj
// and to this test target.  TEST_HOST points at Star.app, so this is what links.
@testable import Star


/// A tight bar's transport leaves out first / last frame and then the fast-skip pair, and keeps every key.  The
/// desktop's `BottomBarTransportTest` is the same.
@MainActor
final class BottomBarTransportTests: XCTestCase {

    private struct Transport: View {
        let level: BottomBarLevel
        var hotkeys = true

        var body: some View {
            VideoPlaybackButtons()
              .frame(height: BottomBarRow.height, alignment: .center)
              .fixedSize()
              .environment(\.bottomBarLevel, level)
              .environment(\.hotkeysEnabled, hotkeys)
        }
    }

    private final class Hosted {
        let window: OffDisplayWindow
        let host: NSHostingView<AnyView>

        @MainActor init(_ view: some View, _ model: ImageSequenceViewModel) {
            self.host = NSHostingView(rootView: AnyView(view.environment(model)))
            self.window = OffDisplayWindow(contentRect: OffDisplayWindow.farAway, styleMask: [.titled, .closable],
                                           backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.setContentSize(NSSize(width: 600, height: BottomBarRow.height))
            window.orderFront(nil)
            settle()
        }

        @MainActor func settle() {
            host.layoutSubtreeIfNeeded()
            RunLoop.current.runOneTurn()
            host.layoutSubtreeIfNeeded()
        }

        @MainActor func close() {
            OffDisplayWindow.assertNothingShowsOnADisplay()
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }

        /// Presses a key with no modifiers, as far as the window's shortcuts go.
        @MainActor @discardableResult func press(_ character: String, _ keyCode: UInt16) -> Bool {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, characters: character,
                                         charactersIgnoringModifiers: character, isARepeat: false, keyCode: keyCode)!
            let handled = window.performKeyEquivalent(with: event)
            settle()
            return handled
        }

        /// The help texts in the accessibility tree, one per visible button.  Skips the test where there is no tree.
        @MainActor func help() throws -> [String] {
            let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
            NSApp.accessibilitySetValue(true, forAttribute: enhanced)
            defer { NSApp.accessibilitySetValue(false, forAttribute: enhanced) }
            settle()
            var found: [String] = []
            var seen = 0
            func walk(_ element: Any) {
                seen += 1
                guard seen < 5000, let object = element as? NSObject else { return }
                let help = NSSelectorFromString("accessibilityHelp")
                if object.responds(to: help),
                   let text = object.perform(help)?.takeUnretainedValue() as? String, !text.isEmpty
                {
                    found.append(text)
                }
                let children = NSSelectorFromString("accessibilityChildren")
                if object.responds(to: children),
                   let list = object.perform(children)?.takeUnretainedValue() as? [Any]
                {
                    list.forEach(walk)
                }
            }
            walk(host)
            try XCTSkipIf(found.isEmpty, "no accessibility tree in this session")
            return found
        }
    }

    override func setUp() {
        StarLocalization.shared.languageOverride = "en"
    }

    override func tearDown() {
        StarLocalization.shared.languageOverride = nil
    }

    private func model() -> ImageSequenceViewModel {
        var config = Config()
        config.useGPUForMerge = false
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("bottom-transport-\(UUID().uuidString)")
        let manager = ConfigManager(configFilename: directory.appendingPathComponent("config.json").path, config: config)
        let model = ImageSequenceViewModel(viewModel: nil, configManager: manager, trashLevel: 0.5, smallTrashMax: 0)
        model.set(numberOfFrames: 100)
        model.currentIndex = 50
        return model
    }

    private func buttons(at level: BottomBarLevel) -> [String] {
        let skip = 20
        var keys = ["ui.transport_previous_frame", "ui.transport_play_reverse", "ui.transport_play",
                    "ui.transport_next_frame"].map { localized($0) }
        if level < .noSkips {
            keys += [localized("ui.transport_back_frames", skip), localized("ui.transport_forward_frames", skip)]
        }
        if level < .noEnds {
            keys += [localized("ui.transport_first_frame"), localized("ui.transport_last_frame")]
        }
        return keys
    }

    func testFirstAndLastGoThenTheFastSkipPair() throws {
        let counts: [BottomBarLevel: Int] = [.full: 8, .compact: 8, .noEnds: 6, .noSkips: 4, .menus: 4]
        for level in BottomBarLevel.allCases {
            let hosted = Hosted(Transport(level: level), model())
            defer { hosted.close() }
            let help = try hosted.help()
            XCTAssertEqual(help.count, counts[level], "\(level) \(help)")
            XCTAssertEqual(help.sorted(), buttons(at: level).sorted(), "\(level)")
        }
    }

    private let keys: [(character: String, code: UInt16, goesTo: Int)] =
      [("b", 11, 0), ("f", 3, 99), ("z", 6, 30), ("x", 7, 70)]

    func testEveryKeyAnswersAtEveryLevel() {
        for level in BottomBarLevel.allCases {
            let model = model()
            let hosted = Hosted(Transport(level: level), model)
            defer { hosted.close() }
            for key in keys {
                model.currentIndex = 50
                hosted.settle()
                XCTAssertTrue(hosted.press(key.character, key.code), "\(key.character) at \(level)")
                XCTAssertEqual(model.currentIndex, key.goesTo, "\(key.character) at \(level)")
            }
        }
    }

    func testNoKeyAnswersUnderAModal() {
        for level in BottomBarLevel.allCases {
            let model = model()
            let hosted = Hosted(Transport(level: level, hotkeys: false), model)
            defer { hosted.close() }
            for key in keys {
                hosted.press(key.character, key.code)
                XCTAssertEqual(model.currentIndex, 50, "\(key.character) at \(level)")
            }
        }
    }

    func testTheTransportIsNoWiderThanTheLevelFunctionSays() {
        for level in BottomBarLevel.allCases {
            let hosted = Hosted(Transport(level: level), model())
            defer { hosted.close() }
            let width = hosted.host.fittingSize.width
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            hosted.host.layoutSubtreeIfNeeded()
            let measured = "DIAG4893 \(level) short \(width) long \(hosted.host.fittingSize.width) "
              + "windowScale \(hosted.window.backingScaleFactor) mainScale \(NSScreen.main?.backingScaleFactor ?? 0) "
              + "screens \(NSScreen.screens.map(\.backingScaleFactor))"
            print(measured)
            XCTFail(measured)
            XCTAssertLessThanOrEqual(width, BottomBarContent.transportWidth(level), "\(level)")
            // and it is that width, not a generous guess
            XCTAssertEqual(width, BottomBarContent.transportWidth(level), accuracy: 2, "\(level)")
        }
    }
}
