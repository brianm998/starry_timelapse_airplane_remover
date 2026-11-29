import XCTest
import SwiftUI
import StarCore
// The app target is named `Star`, not `star` — the lowercase name belongs to the .xcodeproj
// and to this test target.  TEST_HOST points at Star.app, so this is what links.
@testable import Star


/// "Help improve horizon detection": how it is kept in `~/.star.userprefs.json` and what offering the submission prompt does, against
/// `gherkin/ui/vectors/horizonSubmission.json` (the desktop's `HorizonSubmissionPreferenceTest` runs the same file).
///
/// Nothing here sets a property of a `UserPreferences`, whose setters write the real file: values are decoded, saves go to a temporary
/// file, and the gate is driven over preferences held in memory.
@MainActor
final class HorizonSubmissionPreferenceTests: XCTestCase {

    private final class Prefs {
        var value: HorizonSubmissionPreference
        var writes = 0
        init(_ value: HorizonSubmissionPreference = .unset) { self.value = value }
    }

    private final class Count { var runs = 0 }

    private func question(_ prefs: Prefs) -> HorizonSubmissionQuestion {
        HorizonSubmissionQuestion(read: { prefs.value }, write: { prefs.value = $0; prefs.writes += 1 })
    }

    private func vector() throws -> [String: Any] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("gherkin/ui/vectors/horizonSubmission.json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func decode(_ object: [String: Any]) throws -> UserPreferences {
        var object = object
        object["recentlyOpenedSequencelist"] = [String: Any]()
        return try JSONDecoder().decode(UserPreferences.self, from: JSONSerialization.data(withJSONObject: object))
    }

    // MARK: - the file

    func testAStoredValueIsReadAsTheVectorSays() throws {
        let doc = try vector()
        let key = try XCTUnwrap(doc["key"] as? String)
        for entry in try XCTUnwrap(doc["read"] as? [[String: Any]]) {
            let stored = entry["stored"] as? String
            let prefs = try decode(stored.map { [key: $0] } ?? [:])
            XCTAssertEqual(prefs.horizonSubmission.rawValue, entry["state"] as? String, "stored \(stored ?? "nothing")")
        }
        XCTAssertEqual(try decode([key: NSNull()]).horizonSubmission, .unset)
        XCTAssertEqual(HorizonSubmissionPreference.privacyURL, doc["privacyURL"] as? String)
    }

    func testAskAndNeverRoundTripUnderTheSharedKeyAndUnsetIsOmitted() throws {
        let key = try XCTUnwrap(try vector()["key"] as? String)
        for choice in [HorizonSubmissionPreference.ask, .never] {
            let prefs = try decode([key: try XCTUnwrap(choice.stored)])
            let object = try XCTUnwrap(UserPreferences.jsonObject(of: prefs))
            XCTAssertEqual(object[key] as? String, choice.rawValue)
            XCTAssertEqual(try decode(object).horizonSubmission, choice)
        }
        XCTAssertNil(HorizonSubmissionPreference.unset.stored)
        XCTAssertNil(try XCTUnwrap(UserPreferences.jsonObject(of: try decode([:])))[key])
    }

    func testSavingTheChoiceKeepsTheOtherKeysInTheFile() throws {
        let key = try XCTUnwrap(try vector()["key"] as? String)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("star-horizon-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(#"{"language":"de","aKeyOnlyTheKotlinClientHas":true}"#.utf8).write(to: file)
        func onDisk() throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        }

        var previous = try XCTUnwrap(UserPreferences.jsonObject(of: try decode([:])))
        for next in [HorizonSubmissionPreference.ask, .never, .unset] {
            let current = try XCTUnwrap(UserPreferences.jsonObject(of: try decode(next.stored.map { [key: $0] } ?? [:])))
            XCTAssertEqual(try UserPreferences.writeMerged(current: current, previous: previous, to: file.path), .written)
            XCTAssertEqual(try onDisk()[key] as? String, next.stored)
            XCTAssertEqual(try onDisk()["language"] as? String, "de")
            XCTAssertEqual(try onDisk()["aKeyOnlyTheKotlinClientHas"] as? Bool, true)
            previous = current
        }
    }

    // MARK: - the gate

    func testOfferingThePromptDoesWhatTheVectorSays() throws {
        for entry in try XCTUnwrap(try vector()["gate"] as? [[String: Any]]) {
            let state = try XCTUnwrap(entry["state"] as? String)
            let subject = question(Prefs(try XCTUnwrap(HorizonSubmissionPreference(rawValue: state))))
            let count = Count()
            subject.offer { count.runs += 1 }
            let did = subject.isShowing ? "question" : count.runs == 1 ? "prompt" : "nothing"
            XCTAssertEqual(did, entry["offer"] as? String, state)
        }
    }

    func testAskEachTimeIsStoredAndRunsTheHeldPromptOnceWithNoSecondQuestion() {
        let prefs = Prefs()
        let subject = question(prefs)
        let first = Count(), second = Count()
        subject.offer { first.runs += 1 }
        subject.offer { second.runs += 1 }
        XCTAssertEqual(first.runs + second.runs, 0, "held until the question is answered")
        subject.answer(ask: true)
        XCTAssertEqual([first.runs, second.runs], [0, 1], "the newer prompt replaces the held one")
        XCTAssertFalse(subject.isShowing)
        XCTAssertEqual(prefs.value, .ask)
        subject.answer(ask: true)
        XCTAssertEqual([second.runs, prefs.writes], [1, 1])
        subject.offer { first.runs += 1 }
        XCTAssertFalse(subject.isShowing)
        XCTAssertEqual(first.runs, 1)
    }

    func testNeverIsStoredAndNothingRunsThenOrLater() {
        let prefs = Prefs()
        let subject = question(prefs)
        let count = Count()
        subject.offer { count.runs += 1 }
        subject.answer(ask: false)
        XCTAssertEqual(prefs.value, .never)
        subject.offer { count.runs += 1 }
        XCTAssertFalse(subject.isShowing)
        XCTAssertEqual(count.runs, 0)
    }

    func testAnAnswerWithNoQuestionUpChangesNothing() {
        let prefs = Prefs()
        question(prefs).answer(ask: true)
        XCTAssertEqual(prefs.writes, 0)
    }

    // MARK: - the question's keys

    /// Return and Esc, sent to the view in a window that is never put on screen.
    func testReturnAndEscapeAnswerNever() throws {
        for (characters, code) in [("\r", UInt16(36)), ("\u{1b}", UInt16(53))] {
            var answers: [Bool] = []
            let host = NSHostingView(rootView: HorizonSubmissionQuestionView { answers.append($0) })
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            _ = window.performKeyEquivalent(with: event)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            XCTAssertEqual(answers, [false], "key code \(code)")
            XCTAssertFalse(window.isVisible)
        }
    }

    // MARK: - the catalogue

    func testEveryStringIsInEveryLanguage() {
        defer { StarLocalization.shared.languageOverride = nil }
        let keys = ["ui.help_improve_horizon_detection"]
            + ["question", "explanation", "ask", "never", "change_later", "privacy"].map { "ui.horizon_submission.\($0)" }
        StarLocalization.shared.languageOverride = "en"
        let english = keys.map { localized($0) }
        for language in StarLocalization.shared.languages {
            StarLocalization.shared.languageOverride = language.code
            for (key, plain) in zip(keys, english) {
                XCTAssertNotEqual(localized(key), key, "\(language.code): \(key) is missing")
                if language.code != "en" { XCTAssertNotEqual(localized(key), plain, "\(language.code): \(key) is English") }
            }
        }
    }
}
