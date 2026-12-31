import XCTest
import SwiftUI
import Observation
import StarCore
// The app target is named `Star`, not `star` — the lowercase name belongs to the .xcodeproj
// and to this test target.  TEST_HOST points at Star.app, so this is what links.
@testable import Star


/// From `compact` on the pickers lose "with" and "frames", and at `menus` they are drop-down menus.  The desktop's
/// `BottomBarPickersTest` is the same.
@MainActor
final class BottomBarPickersTests: XCTestCase {

    @Observable @MainActor final class Level {
        var level = BottomBarLevel.full
    }

    private struct AtLevel: View {
        let level: Level

        var body: some View {
            HStack { BottomLeftView() }
              .fixedSize()
              .environment(\.bottomBarLevel, level.level)
        }
    }

    private final class Frames: @unchecked Sendable {
        var parts: [BottomBarPart: CGRect] = [:]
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

        /// What the accessibility tree says, by identifier, and every word in it.  Skips the test where there is no tree.
        @MainActor func tree() throws -> (ids: [String: [String]], words: Set<String>) {
            let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
            NSApp.accessibilitySetValue(true, forAttribute: enhanced)
            defer { NSApp.accessibilitySetValue(false, forAttribute: enhanced) }
            settle()
            var ids: [String: [String]] = [:]
            var all = Set<String>()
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
                all.formUnion(words)
                if let id = string("accessibilityIdentifier"), !id.isEmpty { ids[id, default: []] += words }
                let children = NSSelectorFromString("accessibilityChildren")
                if object.responds(to: children),
                   let list = object.perform(children)?.takeUnretainedValue() as? [Any]
                {
                    list.forEach(walk)
                }
            }
            walk(host)
            try XCTSkipIf(all.isEmpty && ids.isEmpty, "no accessibility tree in this session")
            return (ids, all)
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
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("bottom-pickers-\(UUID().uuidString)")
        let manager = ConfigManager(configFilename: directory.appendingPathComponent("config.json").path, config: config)
        let model = ImageSequenceViewModel(viewModel: nil, configManager: manager, trashLevel: 0.5, smallTrashMax: 0)
        model.set(numberOfFrames: 100)
        model.interactionMode = mode
        model.isProcessingFrames = running
        return model
    }

    func testWithAndFramesShowOnlyAtFull() throws {
        let level = Level()
        let hosted = Hosted(AtLevel(level: level), model())
        defer { hosted.close() }
        for next in BottomBarLevel.allCases {
            level.level = next
            hosted.settle()
            let words = try hosted.tree().words
            XCTAssertEqual(words.contains("with"), next == .full, "\(next) \(words)")
            XCTAssertEqual(words.contains("frames"), next == .full, "\(next) \(words)")
        }
    }

    func testTheMenusShowTheCurrentChoiceAndChooseAsThePickersDo() throws {
        let model = model()
        model.currentFrameView.existingImages = [.original, .final]
        let level = Level()
        level.level = .menus
        let hosted = Hosted(AtLevel(level: level), model)
        defer { hosted.close() }

        var tree = try hosted.tree()
        XCTAssertEqual(Set(tree.ids["mode.menu"] ?? []), ["Edit"])
        XCTAssertEqual(Set(tree.ids["view.menu"] ?? []), ["Original"])
        XCTAssertNil(tree.ids["mode.edit"], "the picker is not there")

        var modes = BottomLeftView.modeChoices(model)
        XCTAssertEqual(modes.map(\.id), ["mode.edit", "mode.scrub", "mode.grid"])
        XCTAssertEqual(modes.map(\.title), InteractionMode.allCases.map(\.localizedName))
        XCTAssertEqual(modes.map(\.isCurrent), [true, false, false])
        modes[1].select()
        XCTAssertEqual(model.interactionMode, .scrub)
        modes = BottomLeftView.modeChoices(model)
        XCTAssertEqual(modes.map(\.isCurrent), [false, true, false])

        let views = BottomLeftView.viewChoices(model)
        XCTAssertEqual(views.map(\.id), ["view.original", "view.final"])
        XCTAssertEqual(views.map(\.title), ["Original", "Processed"])
        XCTAssertEqual(views.map(\.isCurrent), [true, false])
        views[1].select()
        XCTAssertEqual(model.frameViewMode, .final)

        hosted.settle()
        tree = try hosted.tree()
        XCTAssertEqual(Set(tree.ids["mode.menu"] ?? []), ["Scrub"])
        XCTAssertEqual(Set(tree.ids["view.menu"] ?? []), ["Processed"])

        // a mode the picker does not list keeps its own name
        model.frameViewMode = .subtraction
        hosted.settle()
        XCTAssertEqual(Set(try hosted.tree().ids["view.menu"] ?? []), [FrameViewMode.subtraction.longName])
        XCTAssertEqual(BottomLeftView.viewChoices(model).map(\.isCurrent), [false, false])
    }

    func testProcessedIsOffWhenTheFrameHasNoProcessedImage() {
        let model = model()
        model.currentFrameView.existingImages = [.original]
        XCTAssertEqual(BottomLeftView.viewChoices(model).map(\.isEnabled), [true, false])
        model.currentFrameView.existingImages = [.original, .final]
        XCTAssertEqual(BottomLeftView.viewChoices(model).map(\.isEnabled), [true, true])
    }

    func testTheLeftSideIsNoWiderThanTheLevelSaysInEveryLanguage() {
        let languages = StarLocalization.shared.languages.map(\.code)
        XCTAssertEqual(languages.count, 22)
        for language in languages {
            StarLocalization.shared.languageOverride = language
            for view in [FrameViewMode.original, .final, .subtraction] {
                for mode in InteractionMode.allCases {
                    let model = model(mode)
                    model.frameViewMode = view
                    let level = Level()
                    let hosted = Hosted(AtLevel(level: level), model, width: 1200)
                    defer { hosted.close() }
                    for next in BottomBarLevel.allCases {
                        level.level = next
                        hosted.settle()
                        let needed = BottomBarContent(model).leftWidth(next).rounded(.up)
                        XCTAssertLessThanOrEqual(hosted.host.fittingSize.width, needed + 0.5,
                                                 "\(language) \(mode) \(view) \(next)")
                    }
                }
            }
        }
    }

    private func scrollView(in view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }

    func testTheIdleEnglishBarFitsIn700AndScrollsIn500() async throws {
        let (complete, _, directory) = try await threeFrameModel()
        defer { try? FileManager.default.removeItem(at: directory) }
        complete.frameStateMap = [.complete: Set(complete.frames.compactMap(\.frame))]
        complete.interactionMode = .edit

        for (name, model) in [("fresh", model()), ("complete", complete)] {
            let wide = Hosted(BottomControls(), model, width: 700)
            defer { wide.close() }
            let document = try XCTUnwrap(scrollView(in: wide.host)?.documentView)
            XCTAssertLessThanOrEqual(document.frame.width, 700.5, "\(name) scrolls at 700")

            let narrow = Hosted(BottomControls(), model, width: 500)
            defer { narrow.close() }
            let scroll = try XCTUnwrap(scrollView(in: narrow.host))
            let content = try XCTUnwrap(scroll.documentView)
            let bar = try XCTUnwrap(narrow.frames.parts[.bar])
            XCTAssertEqual(try XCTUnwrap(narrow.frames.parts[.left]).minX, bar.minX, accuracy: 1, name)
            scroll.contentView.scroll(to: NSPoint(x: max(0, content.frame.width - scroll.contentView.bounds.width), y: 0))
            scroll.reflectScrolledClipView(scroll.contentView)
            narrow.settle()
            XCTAssertLessThanOrEqual(try XCTUnwrap(narrow.frames.parts[.right]).maxX,
                                     try XCTUnwrap(narrow.frames.parts[.bar]).maxX + 1, name)
        }
    }

    /// Prints the least width each language's edit bar needs without scrolling, idle and during a run.
    func testPrintTheLeastWidthsPerLanguage() {
        let idle = model()
        let running = model(running: true)
        defer { running.isProcessingFrames = false }
        for language in StarLocalization.shared.languages.map(\.code) {
            StarLocalization.shared.languageOverride = language
            let widths = [idle, running].map { Int(BottomBarContent($0).width(.menus).rounded(.up)) }
            print("BOTTOMBAR-MIN \(language) idle \(widths[0]) running \(widths[1])")
        }
    }
}
