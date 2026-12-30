import XCTest
import SwiftUI
import StarCore
// The app target is named `Star`, not `star` — the lowercase name belongs to the .xcodeproj
// and to this test target.  TEST_HOST points at Star.app, so this is what links.
@testable import Star


/// The bar's status read-outs fit its one row at every level: short outlier count columns or coloured numbers, "frame is
/// ..." or a dot, one saving and loading indicator, and a run's Stop.  The desktop's `BottomBarStatusTest` is the same.
@MainActor
final class BottomBarStatusTests: XCTestCase {
    private static let counts: [BottomBarPart] = [.remove, .keep, .undecided, .trash]

    private final class Frames: @unchecked Sendable {
        var parts: [BottomBarPart: CGRect] = [:]
    }

    private final class Hosted {
        let window: OffDisplayWindow
        let host: NSHostingView<AnyView>
        let frames = Frames()

        @MainActor init(_ model: ImageSequenceViewModel, width: CGFloat) {
            let frames = self.frames
            let bar = BottomControls()
              .onPreferenceChange(BottomBarFrames.self) { value in frames.parts = value }
              .environment(model)
              .environment(ViewModel())
              .environment(StarCore.frameGraphViewModel)
            self.host = NSHostingView(rootView: AnyView(bar))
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

        func part(_ part: BottomBarPart) throws -> CGRect { try XCTUnwrap(frames.parts[part], "no \(part)") }

        /// What each tagged element of the accessibility tree says, by its identifier.  SwiftUI builds the tree only for
        /// an assistive client, so the app is told there is one while it is read.
        @MainActor func spoken() -> [String: [String]] {
            let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
            NSApp.accessibilitySetValue(true, forAttribute: enhanced)
            defer { NSApp.accessibilitySetValue(false, forAttribute: enhanced) }
            settle()
            var found: [String: [String]] = [:]
            var seen = 0
            func walk(_ element: Any) {
                seen += 1
                guard seen < 5000, let object = element as? NSObject else { return }
                func string(_ name: String) -> String? {
                    let selector = NSSelectorFromString(name)
                    guard object.responds(to: selector) else { return nil }
                    return object.perform(selector)?.takeUnretainedValue() as? String
                }
                if let id = string("accessibilityIdentifier"), !id.isEmpty {
                    found[id, default: []] += ["accessibilityLabel", "accessibilityValue", "accessibilityTitle"]
                      .compactMap(string).filter { !$0.isEmpty }
                }
                let children = NSSelectorFromString("accessibilityChildren")
                if object.responds(to: children),
                   let list = object.perform(children)?.takeUnretainedValue() as? [Any]
                {
                    list.forEach(walk)
                }
            }
            walk(host)
            return found
        }
    }

    override func tearDown() {
        StarLocalization.shared.languageOverride = nil
    }

    /// A sequence with everything the status area can show at once: all four counts, saving, loading and, unless told
    /// otherwise, a run.
    private func model(_ mode: InteractionMode = .edit, running: Bool = true) throws -> ImageSequenceViewModel {
        var config = Config()
        config.useGPUForMerge = false
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("bottom-status-\(UUID().uuidString)")
        let manager = ConfigManager(configFilename: directory.appendingPathComponent("config.json").path, config: config)
        let model = ImageSequenceViewModel(viewModel: nil, configManager: manager, trashLevel: 0.5, smallTrashMax: 0)
        model.set(numberOfFrames: 100)
        model.interactionMode = mode
        model.isProcessingFrames = running
        let frame = model.currentFrameView
        frame.frameState = .readyForInterFrameProcessing
        frame.frameObserver.cleanMethod = .selective
        frame.outlierViews = []
        frame.loadingOutlierViews = true
        frame.loadingTrashViews = true
        frame.frameObserver.numberOfPositiveOutliers = 9999
        frame.frameObserver.numberOfNegativeOutliers = 9999
        frame.frameObserver.numberOfUndecidedOutliers = 9999
        frame.frameObserver.numberOfTrashOutliers = 9999
        model.frameSaveQueue.purgatoryCount = 3000
        model.frameSaveQueue.pendingSavingCount = 3000
        model.frameSaveQueue.savingCount = 3000
        XCTAssertTrue(frame.cleanMethod.usesOutliers)
        return model
    }

    private func width(_ model: ImageSequenceViewModel, _ level: BottomBarLevel) -> CGFloat {
        BottomBarContent(model).width(level).rounded(.up)
    }

    func testEverythingAtOnceFitsTheRowInTwoLines() throws {
        let model = try model()
        defer { model.isProcessingFrames = false }
        for width in [width(model, .full), width(model, .compact), 500] {
            let hosted = Hosted(model, width: width)
            defer { hosted.close() }
            let bar = try hosted.part(.bar)
            XCTAssertEqual(bar.height, BottomBarRow.height, accuracy: 0.5)
            for part in Self.counts + [.saving, .stop, .state] {
                let frame = try hosted.part(part)
                XCTAssertGreaterThanOrEqual(frame.minY, bar.minY - 0.5, "\(part) at \(width)")
                XCTAssertLessThanOrEqual(frame.maxY, bar.maxY + 0.5, "\(part) at \(width)")
            }
            // two columns of two
            let remove = try hosted.part(.remove), keep = try hosted.part(.keep)
            let undecided = try hosted.part(.undecided), trash = try hosted.part(.trash)
            XCTAssertLessThanOrEqual(remove.maxY, keep.minY + 0.5)
            XCTAssertLessThanOrEqual(undecided.maxY, trash.minY + 0.5)
            XCTAssertEqual(remove.minY, undecided.minY, accuracy: 0.5)
            XCTAssertEqual(keep.minY, trash.minY, accuracy: 0.5)
            XCTAssertLessThan(max(remove.maxX, keep.maxX), undecided.minX + 0.5)
        }
    }

    func testTheCountsAndStateReadTheirFullWordingAtEveryLevel() throws {
        StarLocalization.shared.languageOverride = "en"
        let model = try model()
        defer { model.isProcessingFrames = false }
        for level in [BottomBarLevel.full, .compact] {
            let hosted = Hosted(model, width: width(model, level))
            defer { hosted.close() }
            let spoken = hosted.spoken()
            // a job with no usable login session (ssh, node) builds no tree at all, whatever the bar does
            try XCTSkipIf(spoken.isEmpty, "no accessibility tree in this session")
            for (id, words) in [("status.remove", "9999 will remove"), ("status.keep", "9999 will keep"),
                                ("status.state", "frame is ready for inter frame processing")]
            {
                XCTAssertTrue(spoken[id]?.contains(words) == true, "\(level) \(id) says \(spoken[id] ?? [])")
            }
        }
    }

    func testStopIsThereAtEveryLevelInEveryMode() throws {
        for mode in InteractionMode.allCases {
            let model = try model(mode)
            defer { model.isProcessingFrames = false }
            for width in [width(model, .full), width(model, .compact), 500] {
                let hosted = Hosted(model, width: width)
                defer { hosted.close() }
                let stop = try hosted.part(.stop)
                XCTAssertGreaterThan(stop.width, 10, "\(mode) at \(width)")
                XCTAssertEqual(stop.midY, try hosted.part(.bar).midY, accuracy: 1, "\(mode) at \(width)")
            }
        }
    }

    func testTheStateKeepsItsSlot() throws {
        let model = try model(running: false)
        model.currentFrameView.frameState = .complete
        let hosted = Hosted(model, width: width(model, .full))
        defer { hosted.close() }
        let complete = try hosted.part(.state).width
        model.currentFrameView.frameState = .unprocessed
        hosted.settle()
        XCTAssertEqual(try hosted.part(.state).width, complete, accuracy: 0.5)
        model.currentFrameView.frameState = nil
        hosted.settle()
        XCTAssertEqual(try hosted.part(.state).width, complete, accuracy: 0.5)
    }

    func testTheRowIsNoWiderThanTheLevelSaysInEveryLanguage() throws {
        let languages = StarLocalization.shared.languages.map(\.code)
        XCTAssertEqual(languages.count, 22)
        for language in languages {
            StarLocalization.shared.languageOverride = language
            for mode in InteractionMode.allCases {
                let model = try model(mode)
                defer { model.isProcessingFrames = false }
                for level in [BottomBarLevel.full, .compact] {
                    let needed = width(model, level)
                    let hosted = Hosted(model, width: needed)
                    defer { hosted.close() }
                    let parts = try [BottomBarPart.left, .transport, .right].map { try hosted.part($0).width }
                    let row = parts.reduce(0, +) + BottomBarRow.gap * CGFloat(parts.filter { $0 > 0 }.count - 1)
                    XCTAssertLessThanOrEqual(row, needed + 0.5, "\(language) \(mode) \(level): \(parts)")
                }
            }
        }
    }
}
