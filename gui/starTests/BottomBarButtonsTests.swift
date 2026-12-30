import XCTest
import SwiftUI
import Observation
import StarCore
// The app target is named `Star`, not `star` — the lowercase name belongs to the .xcodeproj
// and to this test target.  TEST_HOST points at Star.app, so this is what links.
@testable import Star


/// From `compact` on the bar's buttons are icons and the frame number is its digits, saying the same words and doing the
/// same things.  The desktop's `BottomBarButtonsTest` is the same.
@MainActor
final class BottomBarButtonsTests: XCTestCase {

    @Observable @MainActor final class Level {
        var level = BottomBarLevel.full
    }

    /// A piece of the bar on its own, at whatever level the test says.
    private struct AtLevel<Content: View>: View {
        let level: Level
        let content: Content

        var body: some View {
            content
              .fixedSize()
              .environment(\.bottomBarLevel, level.level)
        }
    }

    private final class Frames: @unchecked Sendable {
        var parts: [BottomBarPart: CGRect] = [:]
    }

    private struct Element {
        let object: NSObject
        var words: [String]
        var enabled: Bool { (object.value(forKey: "accessibilityEnabled") as? Bool) ?? false }
        func press() { _ = object.perform(NSSelectorFromString("accessibilityPerformPress")) }
    }

    private final class Hosted {
        let window: OffDisplayWindow
        let host: NSHostingView<AnyView>
        let frames = Frames()

        @MainActor init(_ view: some View, _ model: ImageSequenceViewModel, width: CGFloat = 600) {
            let frames = self.frames
            let content = view
              .onPreferenceChange(BottomBarFrames.self) { value in frames.parts = value }
              .environment(model)
              .environment(ViewModel())
              .environment(StarCore.frameGraphViewModel)
            self.host = NSHostingView(rootView: AnyView(content))
            self.window = OffDisplayWindow(contentRect: OffDisplayWindow.farAway, styleMask: [.titled, .closable],
                                           backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.setContentSize(NSSize(width: width, height: BottomBarRow.height))
            window.orderFront(nil)
            settle()
        }

        @MainActor func settle() {
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            host.layoutSubtreeIfNeeded()
        }

        @MainActor func close() {
            OffDisplayWindow.assertNothingShowsOnADisplay()
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }

        /// The accessibility tree's elements by identifier and by label.  SwiftUI builds the tree only for an assistive
        /// client, so the app is told there is one while it is read.  Skips the test where there is no tree at all.
        @MainActor func elements() throws -> [String: Element] {
            let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
            NSApp.accessibilitySetValue(true, forAttribute: enhanced)
            defer { NSApp.accessibilitySetValue(false, forAttribute: enhanced) }
            settle()
            var found: [String: Element] = [:]
            var seen = 0
            func walk(_ element: Any) {
                seen += 1
                guard seen < 5000, let object = element as? NSObject else { return }
                func string(_ name: String) -> String? {
                    let selector = NSSelectorFromString(name)
                    guard object.responds(to: selector) else { return nil }
                    return object.perform(selector)?.takeUnretainedValue() as? String
                }
                let words = ["accessibilityLabel", "accessibilityValue", "accessibilityTitle"]
                  .compactMap(string).filter { !$0.isEmpty }
                for key in [string("accessibilityIdentifier"), string("accessibilityLabel")].compactMap({ $0 })
                  where !key.isEmpty
                {
                    found[key] = Element(object: object, words: words)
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

        var textField: NSTextField? {
            func find(_ view: NSView) -> NSTextField? {
                if let field = view as? NSTextField, field.isEditable { return field }
                return view.subviews.lazy.compactMap { find($0) }.first
            }
            return find(host)
        }
    }

    override func setUp() {
        StarLocalization.shared.languageOverride = "en"
    }

    override func tearDown() {
        StarLocalization.shared.languageOverride = nil
    }

    private func model(_ mode: InteractionMode = .edit, running: Bool = false) -> ImageSequenceViewModel {
        var config = Config()
        config.useGPUForMerge = false
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("bottom-buttons-\(UUID().uuidString)")
        let manager = ConfigManager(configFilename: directory.appendingPathComponent("config.json").path, config: config)
        let model = ImageSequenceViewModel(viewModel: nil, configManager: manager, trashLevel: 0.5, smallTrashMax: 0)
        model.set(numberOfFrames: 2000)
        model.interactionMode = mode
        model.isProcessingFrames = running
        model.currentIndex = 1234
        return model
    }

    private func words(_ text: String) -> CGFloat {
        TextFit.widestWord([text], font: NSFont.preferredFont(forTextStyle: .body), wholeText: true)
    }

    private var tight: [BottomBarLevel] { BottomBarLevel.allCases.filter { $0 > .full } }

    /// The widest an icon button is drawn.
    private var iconButton: CGFloat { BottomBarContent.buttonIconWidth + 24 }

    func testTheProcessButtonIsAnIconWhenTight() throws {
        for running in [false, true] {
            let model = model(running: running)
            defer { model.isProcessingFrames = false }
            let level = Level()
            let hosted = Hosted(AtLevel(level: level, content: ProcessingButtonsView()), model)
            defer { hosted.close() }
            let title = running ? "Show Progress" : "Process frames"
            XCTAssertGreaterThan(try XCTUnwrap(hosted.frames.parts[.process]).width, words(title))
            for tight in tight {
                level.level = tight
                hosted.settle()
                XCTAssertLessThanOrEqual(try XCTUnwrap(hosted.frames.parts[.process]).width, iconButton, "\(tight)")
            }
        }
    }

    func testTheFrameNumberIsItsDigitsWhenTight() {
        let level = Level()
        let hosted = Hosted(AtLevel(level: level, content: EditableFrameNumberView()), model())
        defer { hosted.close() }
        XCTAssertEqual(hosted.host.fittingSize.width, words("frame 1234"), accuracy: 3)
        for tight in tight {
            level.level = tight
            hosted.settle()
            XCTAssertEqual(hosted.host.fittingSize.width, words("1234"), accuracy: 3, "\(tight)")
        }
    }

    func testTheIconButtonDoesWhatTheWordedOneDoesAndSaysItsWords() throws {
        for levelValue in BottomBarLevel.allCases {
            let level = Level()
            level.level = levelValue

            // nothing to do: there, and off
            let idle = model()
            let off = Hosted(AtLevel(level: level, content: ProcessingButtonsView()), idle)
            defer { off.close() }
            let disabled = try XCTUnwrap(off.elements()["process.frames"], "\(levelValue)")
            XCTAssertTrue(disabled.words.contains("Process frames"), "\(levelValue) \(disabled.words)")
            XCTAssertFalse(disabled.enabled, "\(levelValue)")

            // a run: Show Progress puts the modal back up
            let busy = model(running: true)
            defer { busy.isProcessingFrames = false }
            let running = Hosted(AtLevel(level: level, content: ProcessingButtonsView()), busy)
            defer { running.close() }
            let status = try XCTUnwrap(running.elements()["process.frames"])
            XCTAssertTrue(status.words.contains("Show Progress"), "\(levelValue) \(status.words)")
            XCTAssertTrue(status.enabled, "\(levelValue)")
            status.press()
            XCTAssertTrue(busy.processingModalShowing, "\(levelValue)")
            XCTAssertFalse(busy.shouldShowProcessingSettings, "\(levelValue)")
        }
    }

    func testProcessAndRenderOnRealFrames() async throws {
        for levelValue in BottomBarLevel.allCases {
            let (model, _, directory) = try await threeFrameModel()
            defer { try? FileManager.default.removeItem(at: directory) }
            let frames = Set(model.frames.compactMap(\.frame))
            XCTAssertEqual(frames.count, 3)
            let level = Level()
            level.level = levelValue

            model.frameStateMap = [.unprocessed: frames]
            let fresh = Hosted(AtLevel(level: level, content: ProcessingButtonsView()), model)
            defer { fresh.close() }
            let process = try XCTUnwrap(fresh.elements()["process.frames"], "\(levelValue)")
            XCTAssertTrue(process.enabled, "\(levelValue)")
            process.press()
            XCTAssertTrue(model.shouldShowProcessingSettings, "\(levelValue)")

            model.frameStateMap = [.complete: frames]
            let done = Hosted(AtLevel(level: level, content: ProcessingButtonsView()), model)
            defer { done.close() }
            let render = try XCTUnwrap(done.elements()["Render Video"], "\(levelValue)")
            XCTAssertNil(try done.elements()["process.frames"])
            XCTAssertTrue(render.enabled, "\(levelValue)")
            let width = try XCTUnwrap(done.frames.parts[.render]).width
            if levelValue == .full {
                XCTAssertGreaterThan(width, words("Render Video"))
            } else {
                XCTAssertLessThanOrEqual(width, iconButton, "\(levelValue)")
            }
            render.press()
            XCTAssertTrue(model.renderVideoSheetShowing, "\(levelValue)")

            model.isRenderingVideo = true
            done.settle()
            XCTAssertFalse(try XCTUnwrap(done.elements()["Render Video"]).enabled, "\(levelValue)")
            model.isRenderingVideo = false
        }
    }

    func testTheFrameNumberSaysFrameNAndAClickOpensTheEditorAtEveryLevel() throws {
        for levelValue in BottomBarLevel.allCases {
            let level = Level()
            level.level = levelValue
            let hosted = Hosted(AtLevel(level: level, content: EditableFrameNumberView()), model(),
                                width: 200)
            defer { hosted.close() }
            let spoken = try XCTUnwrap(hosted.elements()["frame.number"], "\(levelValue)")
            XCTAssertTrue(spoken.words.contains("frame 1234"), "\(levelValue) \(spoken.words)")
            XCTAssertNil(hosted.textField)
            // the press runs what a click runs
            spoken.press()
            hosted.settle()
            XCTAssertNotNil(hosted.textField, "no editor at \(levelValue)")
        }
    }

    func testAHalfTypedFrameNumberSurvivesAChangeOfLevel() throws {
        let level = Level()
        let hosted = Hosted(AtLevel(level: level, content: EditableFrameNumberView()), model(), width: 200)
        defer { hosted.close() }
        try XCTUnwrap(hosted.elements()["frame.number"]).press()
        hosted.settle()
        let field = try XCTUnwrap(hosted.textField)
        hosted.window.makeFirstResponder(field)
        try XCTUnwrap(field.currentEditor() as? NSTextView).insertText("4", replacementRange: NSRange(location: 0, length: 0))
        hosted.settle()
        for next in BottomBarLevel.allCases + BottomBarLevel.allCases.reversed() {
            level.level = next
            hosted.settle()
            XCTAssertTrue(hosted.textField === field, "another field at \(next)")
            XCTAssertEqual(field.stringValue, "4", "\(next)")
        }
    }

    func testTheRowIsNoWiderThanTheLevelSaysInEveryLanguage() async throws {
        let languages = StarLocalization.shared.languages.map(\.code)
        XCTAssertEqual(languages.count, 22)
        let (complete, _, directory) = try await threeFrameModel()
        defer { try? FileManager.default.removeItem(at: directory) }
        complete.frameStateMap = [.complete: Set(complete.frames.compactMap(\.frame))]
        complete.interactionMode = .edit

        let running = model(running: true)
        defer { running.isProcessingFrames = false }
        for (name, model) in [("fresh", model()), ("running", running), ("complete", complete)] {
            for language in languages {
                StarLocalization.shared.languageOverride = language
                for level in BottomBarLevel.allCases {
                    let needed = BottomBarContent(model).width(level).rounded(.up)
                    let hosted = Hosted(BottomControls(), model, width: needed)
                    defer { hosted.close() }
                    let parts = try [BottomBarPart.left, .transport, .right].map {
                        try XCTUnwrap(hosted.frames.parts[$0]).width
                    }
                    let row = parts.reduce(0, +) + BottomBarRow.gap * CGFloat(parts.filter { $0 > 0 }.count - 1)
                    XCTAssertLessThanOrEqual(row, needed + 0.5, "\(language) \(name) \(level): \(parts)")
                }
            }
        }
    }
}
