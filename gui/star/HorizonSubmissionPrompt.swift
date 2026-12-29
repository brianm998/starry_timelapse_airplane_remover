import SwiftUI
import StarCore
import logging

// The offer to send a corrected horizon: when it is made, what the dialog holds and what Send passes on.  The desktop's
// `domain/HorizonSubmissionPrompt.kt` does the same, and both are checked against `gherkin/ui/vectors/horizonSubmission.json`.

enum HorizonSubmissionPrompt {
    /// The mean distance between the saved and the automatic line, as a fraction of the height, that must be exceeded.
    static let correctionThreshold = 0.01
    /// The scene tags, in the order they are shown and sent.
    static let tags = ["trees_near", "trees_far", "mountains", "snow", "moon", "clouds",
                       "lit_foreground", "dark_foreground", "water", "city_lights"]
    static let extraFrameChoices = [1, 8, 24, 48]
    static let defaultExtraFrames = 1
    /// The grant sent with a submission: English whatever language the dialog is in.
    static let licence = "may be used to test and improve star; not published"

    /// Whether `saved` differs materially from `automatic` (it picks the frame the dialog previews; it no longer gates the offer), both per column in a view `height` rows tall.  A column
    /// with no horizon counts as `height`.
    static func isCorrected(saved: [Int?], automatic: [Int?], height: Int) -> Bool {
        guard let deviation = meanDeviation(saved: saved, automatic: automatic, height: height) else { return false }
        return deviation > correctionThreshold
    }

    /// The mean per-column distance between `saved` and `automatic` as a fraction of `height`; nil when they cannot be compared.
    static func meanDeviation(saved: [Int?], automatic: [Int?], height: Int) -> Double? {
        guard height > 0, !saved.isEmpty, saved.count == automatic.count else { return nil }
        var total = 0
        for (a, b) in zip(saved, automatic) { total += abs((a ?? height) - (b ?? height)) }
        return Double(total) / Double(saved.count * height)
    }

    /// Whether a horizon is offered to the preference's gate (`HorizonSubmissionQuestion.offer`) at all: any explicit save is, whether or
    /// not it differs from the automatic line, because a painting that agrees with detection is a test case too.
    static func isOffered(relayConfigured: Bool, hasSave: Bool) -> Bool { relayConfigured && hasSave }

    static func sizeText(_ bytes: Int) -> String {
        if bytes >= 1_000_000_000 {
            let tenths = (bytes + 50_000_000) / 100_000_000
            return "\(tenths / 10).\(tenths % 10) GB"
        }
        if bytes >= 1_000_000 { return "\((bytes + 500_000) / 1_000_000) MB" }
        return "\(max(1, (bytes + 500) / 1000)) KB"
    }
}

/// What would be sent.
struct HorizonSubmissionEstimate: Sendable, Equatable {
    let bytes: Int
    let frames: Int
    /// The painted frames among them, those of earlier sessions included.
    let paintedFrames: [Int]
}

/// Where an upload stands, as the uploader says.
struct HorizonUploadStatus: Sendable, Equatable {
    var state: HorizonUploadState
    var bytesSent = 0
    var bytesTotal = 0
    var submissionID: String? = nil
    var errorMessage: String? = nil
    var retryable = false
    /// How many horizons the submission carries; 0 when not said.
    var horizonCount = 0
}

protocol HorizonUploadFollowing: Sendable {
    /// An upload as it is now and then each change; nil for an unknown upload.
    func updates(_ uploadID: String) async -> AsyncStream<HorizonUploadStatus>?
}

/// One sequence's packager and the uploader behind it; tests stand in for both.
protocol HorizonSubmissionBackend: HorizonUploadFollowing {
    func estimate(_ options: HorizonSubmissionOptions) async throws -> HorizonSubmissionEstimate
    /// Package the submission and queue its upload.  Returns the upload's id.
    func start(_ options: HorizonSubmissionOptions) async throws -> String
}

/// The uploads an earlier run left behind; tests stand in for the queue.
protocol HorizonUploadResuming: HorizonUploadFollowing {
    /// Carry on whatever is unfinished, and name it.
    func resume() async -> [String]
}

/// StarCore's uploader.
struct LiveHorizonUploadQueue: HorizonUploadResuming {
    var uploader: HorizonSubmissionUploader = .shared

    static func status(_ snapshot: HorizonUploadSnapshot) -> HorizonUploadStatus {
        HorizonUploadStatus(state: snapshot.state, bytesSent: snapshot.bytesSent, bytesTotal: snapshot.bytesTotal,
                            submissionID: snapshot.submissionID,
                            errorMessage: snapshot.errorMessage ?? snapshot.errorCode, retryable: snapshot.retryable,
                            horizonCount: snapshot.horizonCount)
    }

    func resume() async -> [String] {
        await uploader.resumePending()
        return await uploader.snapshots().filter { !$0.state.isTerminal }.map(\.uploadID)
    }

    func updates(_ uploadID: String) async -> AsyncStream<HorizonUploadStatus>? {
        guard let snapshots = await uploader.updates(uploadID) else { return nil }
        let (stream, continuation) = AsyncStream<HorizonUploadStatus>.makeStream()
        let task = Task {
            for await snapshot in snapshots { continuation.yield(Self.status(snapshot)) }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}

/// StarCore's packager and uploader, for the sequence these belong to.  It holds them, so a submission goes on
/// being packaged after the sequence is closed.
struct LiveHorizonSubmissionBackend: HorizonSubmissionBackend {
    let config: Config
    let imageSequence: ImageSequence
    var uploader: HorizonSubmissionUploader = .shared

    private var builder: HorizonSubmissionBuilder {
        HorizonSubmissionBuilder(config: config, imageSequence: imageSequence)
    }

    func estimate(_ options: HorizonSubmissionOptions) async throws -> HorizonSubmissionEstimate {
        let plan = try await builder.plan(options)
        return HorizonSubmissionEstimate(bytes: plan.estimatedBytes,
                                         frames: plan.maskedFrames.count + plan.extraFrames.count,
                                         paintedFrames: plan.maskedFrames)
    }

    func start(_ options: HorizonSubmissionOptions) async throws -> String {
        let submission = try await builder.write(options, to: uploader.stagingDirectory)
        do {
            try await uploader.enqueue(submission)
        } catch {
            try? FileManager.default.removeItem(at: submission.directory)
            throw error
        }
        return submission.id
    }

    func updates(_ uploadID: String) async -> AsyncStream<HorizonUploadStatus>? {
        await LiveHorizonUploadQueue(uploader: uploader).updates(uploadID)
    }
}

/// One explicit save of the painter's.
struct HorizonSave: Sendable {
    let frameIndex: Int
    let corrected: Bool
    /// The saved line, per column of a view `width` by `height`.
    let line: [Int?]
    let width: Int
    let height: Int
}

/// What a dialog was raised for.
struct HorizonSubmissionRequest: Sendable {
    /// The frame and line the dialog shows.
    let preview: HorizonSave
    /// The frame the last save was made on, which *Back to painting* returns to.
    let savedFrameIndex: Int
    /// The startup flow's frames when the offer ended it; nil from the ordinary painter.
    let startupIndices: [Int]?
    /// The saves behind the offer, kept again if the user goes back to painting.
    let saves: [HorizonSave]
}

/// The dialog's state.
@MainActor @Observable
final class HorizonSubmissionDialogModel: Identifiable {
    enum Estimate: Equatable {
        case estimating
        case ready(HorizonSubmissionEstimate)
        case failed(String)
    }

    let request: HorizonSubmissionRequest
    /// Only a stationary sequence has frames to add.
    let isStationary: Bool
    private let backend: any HorizonSubmissionBackend
    private let loadPreview: @Sendable () async -> CGImage?

    /// Not chosen for the user: Send asks for it.
    var precision: HorizonSubmissionPrecision? = nil
    /// Send was pressed with no precision: the follow-up question is showing.
    var askingPrecision = false
    private(set) var tags: Set<String> = []
    var extraFrames = HorizonSubmissionPrompt.defaultExtraFrames {
        didSet { if extraFrames != oldValue { estimateSize() } }
    }
    var fullResolution = false {
        didSet { if fullResolution != oldValue { estimateSize() } }
    }
    private(set) var estimate: Estimate = .estimating
    private(set) var preview: CGImage? = nil
    /// The painted frames of the last estimate that answered; kept while another is asked or fails.
    private var paintedCount: Int? = nil

    /// How many horizons Send sends.  A stationary sequence has one mask however many frames were painted; a moving
    /// one sends every painted frame on disk, which only the estimate knows.
    var horizonCount: Int {
        isStationary ? 1 : paintedCount ?? request.saves.count
    }

    @ObservationIgnored private var estimating: Task<Void, Never>? = nil
    @ObservationIgnored var onSend: (HorizonSubmissionOptions) -> Void = { _ in }
    @ObservationIgnored var onNotNow: () -> Void = {}
    @ObservationIgnored var onBackToPainting: () -> Void = {}

    init(request: HorizonSubmissionRequest, isStationary: Bool, backend: any HorizonSubmissionBackend,
         loadPreview: @escaping @Sendable () async -> CGImage? = { nil }) {
        self.request = request
        self.isStationary = isStationary
        self.backend = backend
        self.loadPreview = loadPreview
    }

    /// Start what the dialog shows: the picture and the first estimate.
    func appear() {
        estimateSize()
        if preview == nil {
            Task { preview = await loadPreview() }
        }
    }

    func toggle(tag: String) {
        if tags.remove(tag) == nil { tags.insert(tag) }
    }

    var options: HorizonSubmissionOptions {
        HorizonSubmissionOptions(licence: HorizonSubmissionPrompt.licence,
                                 extraFrames: isStationary ? extraFrames : 0,
                                 fullResolutionExtras: isStationary && fullResolution,
                                 precision: precision,
                                 tags: HorizonSubmissionPrompt.tags.filter { tags.contains($0) })
    }

    /// Ask again how big it would be, dropping the question still in flight.
    func estimateSize() {
        estimating?.cancel()
        estimate = .estimating
        let options = options
        let backend = backend
        estimating = Task { [weak self] in
            let answer: Estimate
            do {
                answer = .ready(try await backend.estimate(options))
            } catch {
                answer = .failed("\(error)")
            }
            guard !Task.isCancelled else { return }
            self?.estimate = answer
            if case .ready(let size) = answer { self?.paintedCount = size.paintedFrames.count }
        }
    }

    private func close() { estimating?.cancel() }

    func send() {
        guard precision != nil else { askingPrecision = true; return }
        close()
        onSend(options)
    }

    /// Exact in the follow-up sends at once.
    func answerPrecisionExact() {
        precision = .exact
        askingPrecision = false
        send()
    }

    /// Approximate in the follow-up only selects it: the user sees the ground instruction, then presses Send again.
    func answerPrecisionApproximate() {
        precision = .approximate
        askingPrecision = false
    }

    func cancelPrecisionQuestion() { askingPrecision = false }

    func notNow() {
        close()
        onNotNow()
    }

    func backToPainting() {
        close()
        onBackToPainting()
    }
}

/// One sequence's saves and the dialog they lead to.
@MainActor @Observable
final class HorizonSubmissionFlow {
    private(set) var saves: [HorizonSave] = []
    private(set) var dialog: HorizonSubmissionDialogModel? = nil

    /// A newer save of a frame replaces the older one.
    func record(_ save: HorizonSave) {
        saves.removeAll { $0.frameIndex == save.frameIndex }
        saves.append(save)
    }

    /// The painting was cancelled, or its sequence closed.
    func clear() { saves = [] }

    /// The last save of a painting has been made: offer what was recorded, through `question`.  A stationary sequence
    /// has one horizon, so only that last save counts; a moving one is offered if any frame was saved.
    func offer(savedFrameIndex: Int,
               isStationary: Bool,
               startupIndices: [Int]?,
               relayConfigured: Bool,
               question: HorizonSubmissionQuestion,
               backend: @escaping @MainActor () -> (any HorizonSubmissionBackend)?,
               preview: @escaping @Sendable (Int) async -> CGImage?,
               send: @escaping @MainActor (any HorizonSubmissionBackend, HorizonSubmissionOptions, Int) -> Void,
               reopen: @escaping @MainActor (HorizonSubmissionRequest) -> Void)
    {
        let recorded = saves
        saves = []
        let candidates = isStationary ? recorded.filter { $0.frameIndex == savedFrameIndex } : recorded
        // The dialog previews the first save that differs from the automatic line, else the first save.
        let shown = candidates.first { $0.corrected } ?? candidates.first
        let offered = HorizonSubmissionPrompt.isOffered(relayConfigured: relayConfigured, hasSave: shown != nil)
        Log.i("horizon submission: offer for frame \(savedFrameIndex): stationary \(isStationary), "
              + "\(recorded.count) save(s) recorded, \(candidates.count) candidate(s), "
              + "differs from automatic \(candidates.contains { $0.corrected }), relay configured \(relayConfigured) -> "
              + (offered ? "offered to the preference gate" : "not offered"))
        guard offered, let shown else { return }
        let request = HorizonSubmissionRequest(preview: shown, savedFrameIndex: savedFrameIndex,
                                               startupIndices: startupIndices, saves: recorded)
        question.offer { [weak self] in
            guard let self, let backend = backend() else { return }
            let index = request.preview.frameIndex
            let model = HorizonSubmissionDialogModel(request: request, isStationary: isStationary, backend: backend,
                                                     loadPreview: { await preview(index) })
            model.onSend = { [weak self, weak model] options in
                let count = model?.horizonCount ?? 1
                self?.dialog = nil
                send(backend, options, count)
            }
            model.onNotNow = { [weak self] in self?.dialog = nil }
            model.onBackToPainting = { [weak self] in
                self?.dialog = nil
                self?.saves = request.saves
                reopen(request)
            }
            dialog = model
        }
    }
}
