import XCTest
import SwiftUI
import StarCore
// The app target is named `Star`, not `star` — the lowercase name belongs to the .xcodeproj
// and to this test target.  TEST_HOST points at Star.app, so this is what links.
@testable import Star


/// The offer to send a corrected horizon: the trigger and gate against `gherkin/ui/vectors/horizonSubmission.json` (the desktop's
/// `HorizonSubmissionPromptTest` runs the same file), the dialog, going back to painting, the background upload and its indicator.
///
/// The packager and the uploader are stood in for: nothing here reads the user's upload queue or touches the network.
@MainActor
final class HorizonSubmissionPromptTests: XCTestCase {

    // MARK: - stubs

    /// A packager and uploader that answer when told to.
    private final class StubBackend: HorizonSubmissionBackend, @unchecked Sendable {
        private let lock = NSLock()
        private var _estimates: [HorizonSubmissionOptions] = []
        private var _starts: [HorizonSubmissionOptions] = []
        private var held: [CheckedContinuation<Void, Never>] = []
        private var streams: [String: AsyncStream<HorizonUploadStatus>.Continuation] = [:]
        /// Packaging does not end until `finishPackaging`.
        var holdPackaging = false
        var startError: Error? = nil
        var estimateError: Error? = nil
        /// The painted frames the estimate lists, as the packager finds them on disk.
        var painted = [0]

        var estimates: [HorizonSubmissionOptions] { lock.withLock { _estimates } }
        var starts: [HorizonSubmissionOptions] { lock.withLock { _starts } }

        func estimate(_ options: HorizonSubmissionOptions) async throws -> HorizonSubmissionEstimate {
            lock.withLock { _estimates.append(options) }
            if let estimateError { throw estimateError }
            return HorizonSubmissionEstimate(bytes: 1_000_000 * (1 + options.extraFrames), frames: 1 + options.extraFrames,
                                             paintedFrames: painted)
        }

        func start(_ options: HorizonSubmissionOptions) async throws -> String {
            if holdPackaging {
                // recorded with the continuation in place, so whoever sees the call can end it
                await withCheckedContinuation { continuation in
                    lock.withLock { held.append(continuation); _starts.append(options) }
                }
            } else {
                lock.withLock { _starts.append(options) }
            }
            if let startError { throw startError }
            return "upload-1"
        }

        func finishPackaging() {
            let waiting = lock.withLock { let w = held; held = []; return w }
            waiting.forEach { $0.resume() }
        }

        func updates(_ uploadID: String) async -> AsyncStream<HorizonUploadStatus>? {
            let (stream, continuation) = AsyncStream<HorizonUploadStatus>.makeStream()
            lock.withLock { streams[uploadID] = continuation }
            return stream
        }

        func isFollowed(_ id: String) -> Bool { lock.withLock { streams[id] != nil } }
        func send(_ status: HorizonUploadStatus, to id: String) { _ = lock.withLock { streams[id] }?.yield(status) }
        func end(_ id: String) { lock.withLock { streams[id] }?.finish() }
    }

    private struct StubQueue: HorizonUploadResuming {
        let backend: StubBackend
        let unfinished: [String]
        func resume() async -> [String] { unfinished }
        func updates(_ uploadID: String) async -> AsyncStream<HorizonUploadStatus>? { await backend.updates(uploadID) }
    }

    private final class Prefs { var value: HorizonSubmissionPreference; init(_ v: HorizonSubmissionPreference) { value = v } }

    private func question(_ prefs: Prefs) -> HorizonSubmissionQuestion {
        HorizonSubmissionQuestion(read: { prefs.value }, write: { prefs.value = $0 })
    }

    private func wait(_ what: String = "", file: StaticString = #filePath, line: UInt = #line,
                      until condition: () -> Bool) async throws {
        for _ in 0..<3000 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), what, file: file, line: line)
    }

    private func vector() throws -> [String: Any] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("gherkin/ui/vectors/horizonSubmission.json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func save(_ frame: Int, corrected: Bool) -> HorizonSave {
        HorizonSave(frameIndex: frame, corrected: corrected, line: [10, 10], width: 2, height: 20)
    }

    private func offer(_ flow: HorizonSubmissionFlow, savedFrame: Int, stationary: Bool = true, startup: [Int]? = nil,
                       relay: Bool = true, question: HorizonSubmissionQuestion, backend: StubBackend,
                       uploads: HorizonSubmissionUploads? = nil,
                       line: @escaping @Sendable (Int, Int, Int) async -> [Int?]? = { _, _, _ in nil },
                       reopened: @escaping @MainActor @Sendable (HorizonSubmissionRequest, Int) -> Void = { _, _ in }) {
        let uploads = uploads ?? HorizonSubmissionUploads()
        flow.offer(savedFrameIndex: savedFrame, isStationary: stationary, startupIndices: startup, relayConfigured: relay,
                   question: question, backend: { backend }, preview: { _, _ in nil }, line: line,
                   send: { backend, options, count in uploads.submit(backend, options, horizonCount: count) }, reopen: reopened)
    }

    // MARK: - the trigger and the gate

    func testTheTriggerDoesWhatTheVectorSays() throws {
        let trigger = try XCTUnwrap(try vector()["trigger"] as? [String: Any])
        XCTAssertEqual(trigger["threshold"] as? Double, HorizonSubmissionPrompt.correctionThreshold)
        func line(_ value: Any?) throws -> [Int?] { try XCTUnwrap(value as? [Any]).map { ($0 as? NSNumber)?.intValue } }
        for entry in try XCTUnwrap(trigger["cases"] as? [[String: Any]]) {
            XCTAssertEqual(HorizonSubmissionPrompt.isCorrected(saved: try line(entry["saved"]),
                                                               automatic: try line(entry["automatic"]),
                                                               height: try XCTUnwrap(entry["height"] as? Int)),
                           entry["corrected"] as? Bool, "\(entry["name"] ?? "")")
        }
    }

    func testTheGateDoesWhatTheVectorSays() throws {
        for entry in try XCTUnwrap(try vector()["promptGate"] as? [[String: Any]]) {
            let state = try XCTUnwrap(HorizonSubmissionPreference(rawValue: try XCTUnwrap(entry["state"] as? String)))
            let subject = question(Prefs(state))
            let flow = HorizonSubmissionFlow()
            flow.record(save(3, corrected: false))
            offer(flow, savedFrame: 3, relay: try XCTUnwrap(entry["relay"] as? Bool), question: subject,
                  backend: StubBackend())
            let did = subject.isShowing ? "question" : flow.dialog != nil ? "prompt" : "nothing"
            XCTAssertEqual(did, entry["does"] as? String, "\(entry)")
            XCTAssertEqual(flow.saves.count, 0, "an offer takes the saves")
        }
    }

    func testAskEachTimeToTheQuestionBringsTheDialog() {
        let subject = question(Prefs(.unset))
        let flow = HorizonSubmissionFlow()
        flow.record(save(0, corrected: true))
        offer(flow, savedFrame: 0, question: subject, backend: StubBackend())
        XCTAssertNil(flow.dialog, "the one-time question comes first")
        subject.answer(ask: true)
        XCTAssertNotNil(flow.dialog)
    }

    func testAMovingSequenceOffersTheFirstCorrectedFrameAndAStationaryOneOnlyItsLastSave() {
        let subject = question(Prefs(.ask))
        let flow = HorizonSubmissionFlow()
        for (frame, corrected) in [(0, false), (5, true), (9, false)] { flow.record(save(frame, corrected: corrected)) }
        offer(flow, savedFrame: 9, stationary: false, startup: [0, 5, 9], question: subject, backend: StubBackend())
        XCTAssertEqual(flow.dialog?.request.preview.frameIndex, 5)
        XCTAssertEqual(flow.dialog?.request.savedFrameIndex, 9)
        XCTAssertEqual(flow.dialog?.isStationary, false)

        let stationary = HorizonSubmissionFlow()
        stationary.record(save(5, corrected: true))
        stationary.record(save(9, corrected: false))
        offer(stationary, savedFrame: 9, question: subject, backend: StubBackend())
        XCTAssertEqual(stationary.dialog?.request.preview.frameIndex, 9, "only the last save counts, corrected or not")
    }

    func testANewerSaveOfAFrameReplacesTheOlderAndClearForgets() {
        let flow = HorizonSubmissionFlow()
        flow.record(save(1, corrected: true))
        flow.record(save(1, corrected: false))
        XCTAssertEqual(flow.saves.map(\.corrected), [false])
        flow.clear()
        XCTAssertTrue(flow.saves.isEmpty)
    }

    func testTheFirstFitIsWhatRefinementBeganWith() {
        let state = HorizonPaintState(viewWidth: 40, viewHeight: 40)
        XCTAssertNil(state.firstFitHorizon)
        state.transitionToRefinement(horizon: [Int?](repeating: 20, count: 40))
        state.applyExpandedHorizonMask([Int?](repeating: 30, count: 40))
        XCTAssertEqual(state.firstFitHorizon, [Int?](repeating: 20, count: 40))
        state.startOver()
        XCTAssertNil(state.firstFitHorizon)
    }

    // MARK: - the dialog

    func testTheConstantsAndSizesAreTheVectors() throws {
        let doc = try vector()
        XCTAssertEqual(doc["tags"] as? [String], HorizonSubmissionPrompt.tags)
        XCTAssertEqual(doc["extraFrameChoices"] as? [Int], HorizonSubmissionPrompt.extraFrameChoices)
        XCTAssertEqual(doc["defaultExtraFrames"] as? Int, HorizonSubmissionPrompt.defaultExtraFrames)
        XCTAssertEqual(doc["licence"] as? String, HorizonSubmissionPrompt.licence)
        for count in HorizonSubmissionPrompt.extraFrameChoices {
            XCTAssertTrue(HorizonSubmissionOptions.extraFrameChoices.contains(count), "the packager takes \(count)")
        }
        for entry in try XCTUnwrap(doc["sizes"] as? [[String: Any]]) {
            XCTAssertEqual(HorizonSubmissionPrompt.sizeText(try XCTUnwrap(entry["bytes"] as? Int)), entry["text"] as? String)
        }
    }

    private func dialog(stationary: Bool = true, backend: StubBackend) throws -> HorizonSubmissionDialogModel {
        let flow = HorizonSubmissionFlow()
        flow.record(save(0, corrected: true))
        offer(flow, savedFrame: 0, stationary: stationary, question: question(Prefs(.ask)), backend: backend)
        return try XCTUnwrap(flow.dialog)
    }

    func testSendWithNoPrecisionAsksInsteadOfSending() async throws {
        let model = try dialog(backend: StubBackend())
        var sent: [HorizonSubmissionOptions] = []
        model.onSend = { sent.append($0) }
        XCTAssertNil(model.precision, "not chosen for the user")
        XCTAssertFalse(model.askingPrecision)
        model.send()
        XCTAssertTrue(model.askingPrecision)
        XCTAssertTrue(sent.isEmpty)
    }

    func testAnsweringExactSendsOnceWithWhatWasChosen() async throws {
        let model = try dialog(backend: StubBackend())
        var sent: [HorizonSubmissionOptions] = []
        model.onSend = { sent.append($0) }
        model.toggle(tag: "snow")
        model.extraFrames = 8
        model.send()
        model.answerPrecisionExact()
        XCTAssertFalse(model.askingPrecision)
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.precision, .exact)
        XCTAssertEqual(sent.first?.tags, ["snow"])
        XCTAssertEqual(sent.first?.extraFrames, 8)
    }

    func testAnsweringApproximateSelectsItWithoutSendingThenSendSends() async throws {
        let model = try dialog(backend: StubBackend())
        var sent: [HorizonSubmissionOptions] = []
        model.onSend = { sent.append($0) }
        model.send()
        model.answerPrecisionApproximate()
        XCTAssertFalse(model.askingPrecision)
        XCTAssertEqual(model.precision, .approximate)
        XCTAssertTrue(sent.isEmpty)
        model.send()
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.precision, .approximate)
    }

    func testCancellingTheQuestionLeavesEverythingAsItWas() async throws {
        let model = try dialog(backend: StubBackend())
        var sent: [HorizonSubmissionOptions] = []
        var notNow = 0
        model.onSend = { sent.append($0) }
        model.onNotNow = { notNow += 1 }
        model.send()
        model.cancelPrecisionQuestion()
        XCTAssertFalse(model.askingPrecision)
        XCTAssertNil(model.precision)
        XCTAssertTrue(sent.isEmpty)
        XCTAssertEqual(notNow, 0)
    }

    func testSendPassesExactlyWhatWasChosen() async throws {
        let backend = StubBackend()
        let model = try dialog(backend: backend)
        var sent: [HorizonSubmissionOptions] = []
        model.onSend = { sent.append($0) }

        model.precision = .approximate
        model.toggle(tag: "city_lights")
        model.toggle(tag: "trees_far")
        model.toggle(tag: "snow")
        model.toggle(tag: "snow")
        model.extraFrames = 24
        model.fullResolution = true
        model.send()
        let options = try XCTUnwrap(sent.first)
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(options.precision, .approximate)
        XCTAssertEqual(options.tags, ["trees_far", "city_lights"])
        XCTAssertEqual(options.extraFrames, 24)
        XCTAssertTrue(options.fullResolutionExtras)
        XCTAssertEqual(options.licence, "may be used to test and improve star; not published")
        XCTAssertEqual(options.notes, "")
        XCTAssertNil(options.sceneGroup)
    }

    func testTheEstimateIsAskedAgainWhenWhatItDependsOnChanges() async throws {
        let backend = StubBackend()
        let model = try dialog(backend: backend)
        XCTAssertEqual(model.estimate, .estimating)
        model.appear()
        try await wait { model.estimate == .ready(HorizonSubmissionEstimate(bytes: 2_000_000, frames: 2, paintedFrames: [0])) }
        model.extraFrames = 8
        XCTAssertEqual(model.estimate, .estimating)
        try await wait { model.estimate == .ready(HorizonSubmissionEstimate(bytes: 9_000_000, frames: 9, paintedFrames: [0])) }
        model.fullResolution = true
        try await wait { backend.estimates.count == 3 && model.estimate != .estimating }
        XCTAssertEqual(backend.estimates.map(\.extraFrames), [1, 8, 8])
        XCTAssertEqual(backend.estimates.map(\.fullResolutionExtras), [false, false, true])

        backend.estimateError = CocoaError(.fileNoSuchFile)
        model.extraFrames = 48
        try await wait { if case .failed = model.estimate { true } else { false } }
    }

    func testAMovingSequenceSendsNoExtras() throws {
        let model = try dialog(stationary: false, backend: StubBackend())
        model.extraFrames = 48
        model.fullResolution = true
        XCTAssertEqual(model.options.extraFrames, 0)
        XCTAssertFalse(model.options.fullResolutionExtras)
    }

    /// Laid out, never shown: the instruction and *Back to painting* take room only for an approximate horizon, the extra
    /// controls only for a stationary sequence.
    func testTheViewShowsTheInstructionWhenApproximateAndTheExtrasWhenStationary() throws {
        func height(_ model: HorizonSubmissionDialogModel) -> CGFloat {
            NSHostingView(rootView: HorizonSubmissionPromptView(model: model)).fittingSize.height
        }
        let stationary = try dialog(backend: StubBackend())
        let exact = height(stationary)
        stationary.precision = .approximate
        XCTAssertGreaterThan(height(stationary), exact)
        XCTAssertLessThan(height(try dialog(stationary: false, backend: StubBackend())), exact)
    }

    // MARK: - how many horizons are sent

    func testAMovingSequenceSaysHowManyHorizonsItSendsThoseOfEarlierSessionsIncluded() async throws {
        StarLocalization.shared.languageOverride = "en"
        defer { StarLocalization.shared.languageOverride = nil }
        let backend = StubBackend()
        backend.painted = Array(0..<13)
        let uploads = HorizonSubmissionUploads()
        let flow = HorizonSubmissionFlow()
        flow.record(save(0, corrected: true))
        flow.record(save(1, corrected: true))
        offer(flow, savedFrame: 1, stationary: false, question: question(Prefs(.ask)), backend: backend, uploads: uploads)
        let model = try XCTUnwrap(flow.dialog)
        XCTAssertEqual(model.horizonCount, 2, "the saves, until an estimate answers")
        model.appear()
        try await wait { model.horizonCount == 13 }

        XCTAssertEqual(HorizonSubmissionPromptView.title(13), "Send these 13 horizons?")
        XCTAssertEqual(HorizonSubmissionPromptView.setExplanation(13),
                       "The 13 selected frames are sent together as one submission.")
        XCTAssertEqual(HorizonSubmissionPromptView.sendTitle(13), "Send 13 horizons")
        XCTAssertTrue(HorizonSubmissionPromptView.precisionQuestion(13).hasPrefix("Are these horizons"))
        XCTAssertTrue(HorizonSubmissionPromptView.precisionNeededMessage(13).contains("these horizons"))

        backend.estimateError = CocoaError(.fileNoSuchFile)
        model.estimateSize()
        XCTAssertEqual(model.horizonCount, 13, "no flicker while asking again")
        try await wait { if case .failed = model.estimate { true } else { false } }
        XCTAssertEqual(model.horizonCount, 13, "nor when that fails")

        model.precision = .exact
        backend.holdPackaging = true
        model.send()
        let item = try XCTUnwrap(uploads.items.first)
        XCTAssertEqual(HorizonUploadIndicatorView.text(item.state, horizonCount: item.horizonCount),
                       "Preparing the submission of 13 horizons…")
        try await wait { backend.starts.count == 1 }
        backend.finishPackaging()
        try await wait { backend.isFollowed("upload-1") }
        XCTAssertEqual(HorizonUploadIndicatorView.text(.uploading(percent: 25), horizonCount: 13),
                       "Uploading the submission of 13 horizons: 25%")
        XCTAssertEqual(HorizonUploadIndicatorView.text(.done(id: "abc"), horizonCount: 13),
                       "Submission of 13 horizons sent. ID: abc")
    }

    func testOneHorizonReadsAsBefore() async throws {
        StarLocalization.shared.languageOverride = "en"
        defer { StarLocalization.shared.languageOverride = nil }
        // a stationary sequence has one mask however many frames were painted
        let stationary = StubBackend()
        stationary.painted = [0, 1, 2]
        let moving = StubBackend()
        for model in [try dialog(backend: stationary), try dialog(stationary: false, backend: moving)] {
            model.appear()
            try await wait { model.estimate != .estimating }
            XCTAssertEqual(model.horizonCount, 1)
        }
        XCTAssertEqual(HorizonSubmissionPromptView.title(1), "Send this horizon?")
        XCTAssertNil(HorizonSubmissionPromptView.setExplanation(1))
        XCTAssertEqual(HorizonSubmissionPromptView.sendTitle(1), "Send")
        XCTAssertEqual(HorizonSubmissionPromptView.precisionQuestion(1), localized("ui.horizon_submission.precision_question"))
        XCTAssertEqual(HorizonSubmissionPromptView.precisionNeededMessage(1),
                       localized("ui.horizon_submission.precision_needed.message"))
        XCTAssertEqual(HorizonUploadIndicatorView.text(.preparing), "Preparing the horizon submission…")
        XCTAssertEqual(HorizonUploadIndicatorView.text(.uploading(percent: 5)), "Uploading the horizon submission: 5%")
        XCTAssertEqual(HorizonUploadIndicatorView.text(.done(id: "abc")), "Horizon submission sent. ID: abc")
    }

    // MARK: - the strip

    /// Thirteen painted frames, two of them saved this session.
    private func strip(_ backend: StubBackend,
                       line: @escaping @Sendable (Int, Int, Int) async -> [Int?]? = { _, _, _ in nil },
                       reopened: @escaping @MainActor @Sendable (HorizonSubmissionRequest, Int) -> Void = { _, _ in })
      async throws -> (HorizonSubmissionFlow, HorizonSubmissionDialogModel)
    {
        backend.painted = Array(0..<13)
        let flow = HorizonSubmissionFlow()
        flow.record(save(4, corrected: true))
        flow.record(save(1, corrected: false))
        offer(flow, savedFrame: 1, stationary: false, question: question(Prefs(.ask)), backend: backend,
              line: line, reopened: reopened)
        let model = try XCTUnwrap(flow.dialog)
        XCTAssertEqual(model.frames, [1, 4], "the saves, until an estimate answers")
        XCTAssertFalse(model.canChoose)
        model.setIncluded(1, false)
        XCTAssertTrue(model.excluded.isEmpty, "nothing to choose yet")
        model.appear()
        try await wait { model.canChoose }
        return (flow, model)
    }

    func testEveryPaintedFrameIsListedAndIncluded() async throws {
        let (_, model) = try await strip(StubBackend())
        XCTAssertTrue(model.showsStrip)
        XCTAssertEqual(model.frames, Array(0..<13))
        XCTAssertEqual(model.included, Array(0..<13))
        XCTAssertEqual(model.shownFrame, 4, "the preview's")
        XCTAssertEqual(model.shownPosition, 5)
        XCTAssertNil(model.options.frames)
    }

    func testLeavingThreeOutSendsTheOtherTen() async throws {
        let backend = StubBackend()
        let (_, model) = try await strip(backend)
        for frame in [2, 4, 12] { model.setIncluded(frame, false) }
        let others = [0, 1, 3, 5, 6, 7, 8, 9, 10, 11]
        XCTAssertEqual(model.options.frames, others)
        XCTAssertEqual(model.horizonCount, 10)
        XCTAssertEqual(HorizonSubmissionPromptView.sendTitle(model.horizonCount),
                       localized("ui.horizon_submission.send_many", 10))
        // the calls are recorded in whatever order they run
        try await wait { backend.estimates.count == 4 && model.estimate != .estimating }
        XCTAssertTrue(backend.estimates.contains { $0.frames == others })
        backend.painted = others
        model.setIncluded(12, true)
        try await wait { backend.estimates.count == 5 && model.estimate != .estimating }
        XCTAssertEqual(model.frames, Array(0..<13), "a later estimate does not shrink the list")
        model.includeAll()
        XCTAssertNil(model.options.frames)
        XCTAssertEqual(model.horizonCount, 13)

        model.setIncluded(0, false)
        var sent: [HorizonSubmissionOptions] = []
        model.onSend = { sent.append($0) }
        model.precision = .exact
        model.send()
        XCTAssertEqual(sent.map(\.frames), [Array(1..<13)])
    }

    // MARK: - a frame's own details

    func testExactForAllAndApproximateOnTwoFramesSendsTwoDetails() async throws {
        let (_, model) = try await strip(StubBackend())
        model.choose(precision: .exact)
        model.toggle(tag: "snow")
        model.scope = .thisFrame
        model.choose(precision: .approximate)
        model.show(7)
        XCTAssertEqual(model.scope, .thisFrame, "moving keeps the choice")
        XCTAssertEqual(model.editedPrecision, .exact, "the set's, until the frame has its own")
        model.choose(precision: .approximate)
        XCTAssertEqual(model.options.precision, .exact)
        XCTAssertEqual(model.options.tags, ["snow"])
        let approximate = HorizonFrameDetails(precision: .approximate, tags: ["snow"])
        XCTAssertEqual(model.options.frameDetails, [4: approximate, 7: approximate])
    }

    func testChangingTheSetLeavesOverriddenFramesAloneUntilReset() async throws {
        let backend = StubBackend()
        let (_, model) = try await strip(backend)
        model.choose(precision: .exact)
        model.scope = .thisFrame
        model.choose(precision: .exact)          // equal to the set's, and still its own
        model.toggle(tag: "moon")
        let asked = backend.estimates.count
        model.scope = .allFrames
        XCTAssertEqual(model.editedTags, [], "the set's")
        model.choose(precision: .approximate)
        model.toggle(tag: "water")
        XCTAssertEqual(model.precision(of: 4), .exact)
        XCTAssertEqual(model.tags(of: 4), ["moon"])
        XCTAssertEqual(model.precision(of: 5), .approximate)
        XCTAssertEqual(model.options.frameDetails, [4: HorizonFrameDetails(precision: .exact, tags: ["moon"])])
        model.useSetDetails()
        XCTAssertNil(model.overrides[4])
        XCTAssertEqual(model.precision(of: 4), .approximate)
        XCTAssertEqual(model.tags(of: 4), ["water"])
        XCTAssertEqual(model.options.frameDetails, [:])
        XCTAssertEqual(backend.estimates.count, asked, "the size does not depend on these")
    }

    func testAPrecisionOnlyOverrideIsSentWithTheSetsTagsAndATagOnlyOneWithNoPrecision() async throws {
        let (_, model) = try await strip(StubBackend())
        model.toggle(tag: "city_lights")
        model.toggle(tag: "trees_far")
        model.scope = .thisFrame
        model.choose(precision: .approximate)
        model.show(2)
        model.toggle(tag: "city_lights")
        XCTAssertEqual(model.options.frameDetails,
                       [4: HorizonFrameDetails(precision: .approximate, tags: ["trees_far", "city_lights"]),
                        2: HorizonFrameDetails(precision: nil, tags: ["trees_far"])])
    }

    func testAnOverrideOnAnUntickedFrameIsNotSent() async throws {
        let (_, model) = try await strip(StubBackend())
        model.scope = .thisFrame
        model.choose(precision: .approximate)
        model.setIncluded(4, false)
        XCTAssertEqual(model.options.frameDetails, [:])
        model.send()
        XCTAssertTrue(model.askingPrecision, "the set's precision is still required")
    }

    /// One painted frame has no strip, so the controls are the set's whatever the choice says.
    func testWithoutTheStripTheControlsAreTheSets() throws {
        let model = try dialog(stationary: false, backend: StubBackend())
        model.scope = .thisFrame
        model.choose(precision: .exact)
        model.toggle(tag: "snow")
        XCTAssertTrue(model.overrides.isEmpty)
        XCTAssertEqual(model.options.precision, .exact)
        XCTAssertEqual(model.options.tags, ["snow"])
        XCTAssertEqual(model.options.frameDetails, [:])
    }

    func testAStripCellSaysAFramesOwnPrecision() {
        StarLocalization.shared.languageOverride = "en"
        defer { StarLocalization.shared.languageOverride = nil }
        XCTAssertEqual(HorizonSubmissionPromptView.overrideLabel(overridden: false, precision: .exact), "")
        XCTAssertEqual(HorizonSubmissionPromptView.overrideLabel(overridden: true, precision: .approximate), "● Approximate")
        XCTAssertEqual(HorizonSubmissionPromptView.overrideLabel(overridden: true, precision: nil), "●")
    }

    func testWithNothingIncludedNothingIsSentOrEstimated() async throws {
        let backend = StubBackend()
        let (_, model) = try await strip(backend)
        for frame in 0..<13 { model.setIncluded(frame, false) }
        XCTAssertEqual(model.horizonCount, 0)
        XCTAssertEqual(model.estimate, .noSelection)
        XCTAssertFalse(backend.estimates.contains { $0.frames?.isEmpty == true })
        var sent = 0
        model.onSend = { _ in sent += 1 }
        model.precision = .exact
        model.send()
        XCTAssertEqual(sent, 0)
        model.precision = nil
        model.send()
        XCTAssertFalse(model.askingPrecision)
    }

    func testShowingAFrameShowsItsOwnLineReadFromDiskWithoutASave() async throws {
        let (_, model) = try await strip(StubBackend(), line: { index, width, height in
            XCTAssertEqual([width, height], [2, 20])
            return [index, index]
        })
        XCTAssertEqual(model.shownLine?.line, [10, 10], "this session's save")
        model.show(7)
        XCTAssertEqual(model.shownFrame, 7)
        try await wait { model.shownLine?.line == [7, 7] }
        model.moveShown(by: 1)
        XCTAssertEqual(model.shownFrame, 8)
        try await wait { model.shownLine?.line == [8, 8] }
        model.moveShown(by: -7)
        XCTAssertEqual(model.shownLine?.line, [10, 10])
        model.moveShown(by: -2)
        XCTAssertEqual(model.shownFrame, 1, "no further than the first")
        model.loadCell(9)
        try await wait { model.lines[9]?.line == [9, 9] }
    }

    func testBackToPaintingOpensTheFrameShown() async throws {
        var opened: [Int] = []
        let backend = StubBackend()
        let (flow, model) = try await strip(backend, reopened: { _, frame in opened.append(frame) })
        model.show(11)
        model.backToPainting()
        XCTAssertEqual(opened, [11])
        XCTAssertEqual(flow.saves.map(\.frameIndex), [4, 1], "still to be offered")
        XCTAssertTrue(backend.starts.isEmpty)
    }

    func testOnlyAMovingSequenceWithSeveralPaintedFramesHasAStrip() async throws {
        let backend = StubBackend()
        backend.painted = [0, 1, 2]
        let stationary = try dialog(backend: backend)
        let single = try dialog(stationary: false, backend: StubBackend())
        for model in [stationary, single] {
            model.appear()
            try await wait { model.estimate != .estimating }
            XCTAssertFalse(model.showsStrip)
        }
        stationary.setIncluded(1, false)
        XCTAssertNil(stationary.options.frames)
    }

    /// Laid out, never shown.
    func testTheStripTakesRoomInTheView() async throws {
        func height(_ model: HorizonSubmissionDialogModel) -> CGFloat {
            NSHostingView(rootView: HorizonSubmissionPromptView(model: model)).fittingSize.height
        }
        let (_, model) = try await strip(StubBackend())
        let single = try dialog(stationary: false, backend: StubBackend())
        XCTAssertGreaterThan(height(model), height(single) + 90)
    }

    func testAResumedUploadShowsItsCount() async throws {
        let backend = StubBackend()
        let uploads = HorizonSubmissionUploads()
        await uploads.resume(StubQueue(backend: backend, unfinished: ["old"]))
        try await wait { backend.isFollowed("old") }
        backend.send(HorizonUploadStatus(state: .uploading, bytesSent: 1, bytesTotal: 4, horizonCount: 13), to: "old")
        try await wait { uploads.items.first?.horizonCount == 13 }
        backend.send(HorizonUploadStatus(state: .complete, submissionID: "s"), to: "old")
        try await wait { uploads.items.first?.state == .done(id: "s") }
        XCTAssertEqual(uploads.items.first?.horizonCount, 13, "a status that does not say keeps the count")
    }

    func testThePreviewDrawsTheSavedLineWhereThePictureIs() {
        let rect = HorizonSubmissionPreview.fitted(width: 200, height: 100, in: CGSize(width: 400, height: 400))
        XCTAssertEqual(rect, CGRect(x: 0, y: 100, width: 400, height: 200))
        let path = HorizonSubmissionPreview.path(line: [50, 50, nil, 25, 25], width: 5, height: 100, in: rect)
        XCTAssertEqual(path.boundingRect, CGRect(x: 0, y: 150, width: 320, height: 50))
    }

    // MARK: - the painter's side

    private func sequence(_ prefs: Prefs, backend: StubBackend, uploads: HorizonSubmissionUploads) -> ImageSequenceViewModel {
        var config = Config()
        config.useGPUForMerge = false
        let manager = ConfigManager(configFilename: NSTemporaryDirectory() + "horizon-prompt-\(UUID().uuidString).json",
                                    config: config)
        let model = ImageSequenceViewModel(viewModel: nil, configManager: manager, trashLevel: 0.5, smallTrashMax: 0)
        model.set(numberOfFrames: 6)
        model.horizonRelayConfigured = true
        model.horizonSubmissionQuestion = question(prefs)
        model.horizonUploads = uploads
        model.horizonSubmissionBackend = { backend }
        return model
    }

    /// What the painter does on its last save in the startup flow.
    private func finishStartupPainting(_ model: ImageSequenceViewModel) {
        model.currentIndex = 2
        model.startStaticHorizonStartupFlow()
        model.recordHorizonSave(frameIndex: 2, line: [15, 15], width: 2, height: 20, automatic: [10, 10])
        model.offerHorizonSubmission(savedFrameIndex: 2)
        model.continueToRemovalFromHorizonPainter()
    }

    func testAnUnchangedAutomaticHorizonIsOfferedToo() {
        let model = sequence(Prefs(.ask), backend: StubBackend(), uploads: HorizonSubmissionUploads())
        model.recordHorizonSave(frameIndex: 0, line: [10, 10], width: 2, height: 20, automatic: [10, 10])
        model.offerHorizonSubmission(savedFrameIndex: 0)
        XCTAssertNotNil(model.horizonSubmission.dialog, "a painting that agrees with detection is offered too")
    }

    func testTheNextStepIsInPlaceButNotPresentedWhileTheQuestionOrTheDialogIsUp() {
        let model = sequence(Prefs(.unset), backend: StubBackend(), uploads: HorizonSubmissionUploads())
        finishStartupPainting(model)
        XCTAssertEqual(model.startupState, .removal)
        XCTAssertTrue(model.shouldShowInitialInstructions)
        XCTAssertFalse(model.presentsInitialInstructions, "the question is up")
        model.horizonSubmissionQuestion?.answer(ask: true)
        XCTAssertFalse(model.presentsInitialInstructions, "the dialog is up")
        model.showHorizonRefinementPrompt = true
        XCTAssertFalse(model.presentsRefinementPrompt)
        model.horizonSubmission.dialog?.notNow()
        XCTAssertTrue(model.presentsInitialInstructions)
        XCTAssertTrue(model.presentsRefinementPrompt)
        model.isShowingHorizonPainter = true
        XCTAssertFalse(model.presentsRefinementPrompt, "not over the painter")
    }

    func testBackToPaintingFromTheStartupFlowSendsNothingAndReturnsToThePainter() throws {
        let backend = StubBackend()
        let uploads = HorizonSubmissionUploads()
        let model = sequence(Prefs(.ask), backend: backend, uploads: uploads)
        finishStartupPainting(model)
        let mask = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("reference-\(UUID().uuidString)")
        try Data("the saved mask".utf8).write(to: mask)
        defer { try? FileManager.default.removeItem(at: mask) }
        model.currentIndex = 4
        let dialog = try XCTUnwrap(model.horizonSubmission.dialog)
        dialog.precision = .approximate
        dialog.backToPainting()

        XCTAssertNil(model.horizonSubmission.dialog)
        XCTAssertTrue(model.isShowingHorizonPainter)
        XCTAssertEqual(model.horizonPainterMode, .startup)
        XCTAssertEqual(model.horizonPainterStartupFrameIndices, [2])
        XCTAssertEqual(model.horizonPainterStartupFramePosition, 0)
        XCTAssertEqual(model.currentIndex, 2)
        XCTAssertEqual(model.interactionMode, .edit)
        XCTAssertFalse(model.shouldShowInitialInstructions)
        XCTAssertTrue(backend.starts.isEmpty)
        XCTAssertTrue(uploads.items.isEmpty)
        XCTAssertEqual(try Data(contentsOf: mask), Data("the saved mask".utf8))
        XCTAssertEqual(model.horizonSubmission.saves.map(\.frameIndex), [2], "still to be offered")
    }

    func testBackToPaintingFromTheOrdinaryPainterReopensItOnTheSavedFrame() throws {
        let backend = StubBackend()
        let model = sequence(Prefs(.ask), backend: backend, uploads: HorizonSubmissionUploads())
        model.currentIndex = 3
        model.recordHorizonSave(frameIndex: 3, line: [15, 15], width: 2, height: 20, automatic: [10, 10])
        model.offerHorizonSubmission(savedFrameIndex: 3)
        model.isShowingHorizonPainter = false
        model.interactionMode = .scrub
        model.currentIndex = 0
        try XCTUnwrap(model.horizonSubmission.dialog).backToPainting()
        XCTAssertTrue(model.isShowingHorizonPainter)
        XCTAssertEqual(model.horizonPainterMode, .normal)
        XCTAssertEqual(model.currentIndex, 3)
        XCTAssertEqual(model.interactionMode, .edit)
        XCTAssertTrue(backend.starts.isEmpty)
    }

    func testBackToPaintingOpensTheFrameShownAndTheNextContinueOffersAgain() throws {
        let backend = StubBackend()
        let model = sequence(Prefs(.ask), backend: backend, uploads: HorizonSubmissionUploads())
        model.horizonPainterMode = .startup
        model.horizonPainterStartupFrameIndices = [1, 3, 5]
        model.horizonPainterStartupFramePosition = 2
        for frame in [1, 3, 5] {
            model.recordHorizonSave(frameIndex: frame, line: [15, 15], width: 2, height: 20, automatic: [10, 10])
        }
        model.offerHorizonSubmission(savedFrameIndex: 5)
        model.continueToRemovalFromHorizonPainter()
        let dialog = try XCTUnwrap(model.horizonSubmission.dialog)
        dialog.show(3)
        dialog.backToPainting()
        XCTAssertEqual(model.currentIndex, 3)
        XCTAssertEqual(model.horizonPainterStartupFramePosition, 2, "the last, so Continue ends the painting")
        XCTAssertTrue(backend.starts.isEmpty)
        model.recordHorizonSave(frameIndex: 3, line: [12, 12], width: 2, height: 20, automatic: [10, 10])
        model.offerHorizonSubmission(savedFrameIndex: 3)
        XCTAssertNotNil(model.horizonSubmission.dialog)
    }

    // MARK: - the background upload

    func testContinueDoesNotWaitAndTheUploadOutlivesTheSequence() async throws {
        let backend = StubBackend()
        backend.holdPackaging = true
        let uploads = HorizonSubmissionUploads()
        var model: ImageSequenceViewModel? = sequence(Prefs(.ask), backend: backend, uploads: uploads)
        finishStartupPainting(try XCTUnwrap(model))
        XCTAssertEqual(model?.startupState, .removal, "Continue went on before anything was chosen")
        let dialog = try XCTUnwrap(model?.horizonSubmission.dialog)
        dialog.precision = .exact
        dialog.send()
        XCTAssertNil(model?.horizonSubmission.dialog)
        XCTAssertEqual(uploads.items.map(\.state), [.preparing])
        XCTAssertEqual(uploads.packaging, 1)
        var ended = 0
        uploads.packagingEnded = { ended += 1 }
        model = nil
        try await wait { backend.starts.count == 1 }

        backend.finishPackaging()
        try await wait { backend.isFollowed("upload-1") }
        XCTAssertEqual([uploads.packaging, ended], [0, 1])
        backend.send(HorizonUploadStatus(state: .uploading, bytesSent: 25, bytesTotal: 100), to: "upload-1")
        try await wait { uploads.items.first?.state == .uploading(percent: 25) }
    }

    func testTheIndicatorFollowsAnUploadToItsId() async throws {
        let backend = StubBackend()
        let uploads = HorizonSubmissionUploads()
        uploads.submit(backend, HorizonSubmissionOptions(licence: "x", precision: .exact))
        try await wait { backend.isFollowed("upload-1") }
        let id = try XCTUnwrap(uploads.items.first?.id)
        for (status, state) in [
            (HorizonUploadStatus(state: .queued), HorizonSubmissionUploads.State.uploading(percent: 0)),
            (HorizonUploadStatus(state: .waiting), .waiting),
            (HorizonUploadStatus(state: .completing), .finishing),
        ] {
            backend.send(status, to: "upload-1")
            try await wait("\(state)") { uploads.items.first?.state == state }
            uploads.dismiss(id)
            XCTAssertEqual(uploads.items.count, 1, "only a finished one can be dismissed")
        }
        backend.send(HorizonUploadStatus(state: .complete, submissionID: "abc123"), to: "upload-1")
        backend.end("upload-1")
        try await wait { uploads.items.first?.state == .done(id: "abc123") }
        XCTAssertTrue(HorizonUploadIndicatorView.text(.done(id: "abc123")).contains("abc123"))
        var written: String?
        HorizonUploadIndicatorView.copy("abc123", write: { written = $0 })
        XCTAssertEqual(written, "abc123")
        uploads.dismiss(id)
        XCTAssertTrue(uploads.items.isEmpty)
    }

    func testFailuresAreShownAndACancelledOrStrandedUploadIsNot() async throws {
        XCTAssertEqual(HorizonSubmissionUploads.state(HorizonUploadStatus(state: .complete), uploadID: "u"), .done(id: "u"))
        XCTAssertEqual(HorizonSubmissionUploads.state(
                         HorizonUploadStatus(state: .failed, errorMessage: "offline", retryable: true), uploadID: "u"),
                       .failed(reason: "offline", retryable: true))
        XCTAssertNil(HorizonSubmissionUploads.state(HorizonUploadStatus(state: .cancelled), uploadID: "u"))

        let packaging = StubBackend()
        packaging.startError = CocoaError(.fileNoSuchFile)
        let uploads = HorizonSubmissionUploads()
        await uploads.submit(packaging, HorizonSubmissionOptions(licence: "x", precision: .exact)).value
        guard case .failed(_, false) = uploads.items.first?.state else { return XCTFail("\(uploads.items)") }
        XCTAssertEqual(uploads.packaging, 0)

        let stranded = StubBackend()
        let other = HorizonSubmissionUploads()
        other.submit(stranded, HorizonSubmissionOptions(licence: "x", precision: .exact))
        try await wait { stranded.isFollowed("upload-1") }
        stranded.end("upload-1")
        try await wait { other.items.isEmpty }
    }

    func testOnlyUnfinishedUploadsComeBackAndOnlyOnce() async throws {
        let backend = StubBackend()
        let uploads = HorizonSubmissionUploads()
        await uploads.resume(StubQueue(backend: backend, unfinished: ["old"]))
        await uploads.resume(StubQueue(backend: backend, unfinished: ["other"]))
        XCTAssertEqual(uploads.items.map(\.uploadID), ["old"])
        try await wait { backend.isFollowed("old") }
        backend.send(HorizonUploadStatus(state: .complete, submissionID: "s"), to: "old")
        try await wait { uploads.items.first?.state == .done(id: "s") }
    }

    // MARK: - the catalogue

    func testEveryStringIsInEveryLanguage() {
        defer { StarLocalization.shared.languageOverride = nil }
        let names = ["title", "precision_question", "precision_needed.title", "precision_needed.message", "exact", "approximate", "ground_instruction", "back_to_painting", "tags",
                     "extra_frames", "full_resolution", "estimating", "estimate", "estimate_failed", "licence", "send", "not_now",
                     "title_many", "set_explanation", "precision_question_many", "send_many", "precision_needed.message_many",
                     "frame_position", "include_all",
                     "scope.all", "scope.frame", "use_set"]
            + HorizonSubmissionPrompt.tags.map { "tag.\($0)" }
            + ["preparing", "uploading", "waiting", "finishing", "done", "failed", "retry_later", "copy",
               "preparing_many", "uploading_many", "done_many"].map { "upload.\($0)" }
        let keys = names.map { "ui.horizon_submission.\($0)" }
        StarLocalization.shared.languageOverride = "en"
        let english = keys.map { localized($0) }
        for language in StarLocalization.shared.languages {
            StarLocalization.shared.languageOverride = language.code
            for (key, plain) in zip(keys, english) {
                XCTAssertNotEqual(localized(key), key, "\(language.code): \(key) is missing")
                // French spells a few of the scene's words as English does
                if language.code != "en", !key.contains(".tag.") {
                    XCTAssertNotEqual(localized(key), plain, "\(language.code): \(key) is English")
                }
                for placeholder in ["{0}", "{1}"] where plain.contains(placeholder) {
                    XCTAssertTrue(localized(key).contains(placeholder), "\(language.code): \(key) lost \(placeholder)")
                }
            }
        }
    }
}
