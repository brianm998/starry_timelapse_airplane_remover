// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Foundation
import Observation

public enum Decision: String, Codable, Sendable {
  /// The values `review.py decide` takes.
  case approve = "accept"
  case deny = "reject"
}

/// The sha256 of a submission's submission.json, to tell whether it is still the one that was decided.
public enum SubmissionDigest {
  /// Starts reading at once, on a GCD thread: the folder may be on a mount that does not answer.
  public static func read(folder: String) -> Task<String, any Error> {
    let file = URL(filePath: folder, directoryHint: .isDirectory).appending(path: "submission.json")
    let (stream, continuation) = AsyncThrowingStream<String, any Error>.makeStream()
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let data = try Data(contentsOf: file)
        continuation.yield(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        continuation.finish()
      } catch {
        continuation.finish(throwing: error)
      }
    }
    return Task {
      for try await digest in stream { return digest }
      throw CancellationError()
    }
  }
}

/// One decision that has been made and not yet carried out, or that failed.
public struct DecisionEntry: Identifiable, Equatable, Sendable {
  public enum State: Equatable, Sendable {
    case waiting, running
    case failed(message: String, output: String)
  }

  /// The submission's id.
  public let id: String
  public let title: String
  public let folder: String
  /// The corpus it was decided in, whatever the settings say by the time its turn comes.
  public let corpus: String
  public let decision: Decision
  public let precision: String?
  public let tags: [String]
  /// Every mask's values, when they are sent per frame; `precision` and `tags` then only sum them up.
  public var frames: [FrameDecision]?
  public internal(set) var state = State.waiting

  public var stateLabel: String {
    switch state {
    case .waiting: "Waiting"
    case .running: decision == .approve ? "Approving…" : "Denying…"
    case .failed: "Failed"
    }
  }
}

/// Carries out decisions with `review.py decide --json`, one at a time and in the order they were made. The queue is
/// kept in `UserDefaults`; what was not finished when the app stopped comes back as failed and is never run by itself.
@MainActor @Observable
public final class DecisionQueue {
  public nonisolated static let notFinished = "not finished: check and retry"
  public nonisolated static let changed = "changed since you decided"
  nonisolated static let key = "decisionQueue"
  nonisolated static let outputLimit = 20000

  public private(set) var entries: [DecisionEntry] = []
  /// What the finished decisions had to say, newest last.
  public private(set) var notices: [String] = []
  /// Called with the id of each decision that succeeded.
  @ObservationIgnored var succeeded: (String) -> Void = { _ in }

  private let settings: AppSettings
  @ObservationIgnored private let runner: any ScriptRunning
  @ObservationIgnored private let defaults: UserDefaults
  /// The sha256 each waiting decision was made on.
  @ObservationIgnored private var digests: [String: Task<String, any Error>] = [:]

  public init(settings: AppSettings, runner: any ScriptRunning, defaults: UserDefaults = .standard) {
    self.settings = settings
    self.runner = runner
    self.defaults = defaults
    let saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Saved].self, from: $0) }
    entries = (saved ?? []).map(\.entry)
  }

  public func entry(_ id: String) -> DecisionEntry? {
    entries.first { $0.id == id }
  }

  /// Why quitting should be confirmed; nil when nothing waits or runs.
  public var quitQuestion: String? {
    let running = entries.contains { $0.state == .running }
    let waiting = entries.count { $0.state == .waiting }
    guard running || waiting > 0 else { return nil }
    let count = waiting + (running ? 1 : 0)
    return (count == 1 ? "1 decision is not finished." : "\(count) decisions are not finished.")
      + " After a restart it is up to you to check and retry."
  }

  /// Queues a decision on a submission that can be decided and has none queued. `seen` is the digest of what the
  /// owner was looking at; without one it is read now.
  public func add(_ decision: Decision, _ submission: Submission, precision: String?, tags: [String],
                  frames: [FrameDecision]? = nil, seen: Task<String, any Error>? = nil)
  {
    guard submission.canDecide, entry(submission.id) == nil else { return }
    let precisions = frames.map { $0.map(\.precision) } ?? [precision ?? ""]
    if decision == .approve, precisions.isEmpty || !precisions.allSatisfy(DecisionForm.precisions.contains) { return }
    digests[submission.id] = seen ?? SubmissionDigest.read(folder: submission.folder)
    entries.append(DecisionEntry(id: submission.id, title: SubmissionRow.title(submission),
                                 folder: submission.folder, corpus: settings.corpusFolder, decision: decision,
                                 precision: decision == .approve ? precision : nil,
                                 tags: decision == .approve ? tags : [],
                                 frames: decision == .approve ? frames : nil))
    save()
    runNext()
  }

  /// Puts a failed decision at the end of the queue again, on the submission as it is now.
  public func retry(_ id: String) {
    guard let index = entries.firstIndex(where: { $0.id == id }), case .failed = entries[index].state else { return }
    var entry = entries.remove(at: index)
    entry.state = .waiting
    digests[id] = SubmissionDigest.read(folder: entry.folder)
    entries.append(entry)
    save()
    runNext()
  }

  /// Takes back a waiting decision or drops a failed one. A running one stays.
  public func remove(_ id: String) {
    guard let entry = entry(id), entry.state != .running else { return }
    entries.removeAll { $0.id == id }
    digests[id] = nil
    save()
  }

  public func dismissNotices() {
    notices = []
  }

  /// The submission to look at after deciding `id`: the next one in `list` with no decision, else an earlier one.
  public func nextUndecided(after id: String, in list: [Submission]) -> String? {
    let start = list.firstIndex { $0.id == id } ?? 0
    return (list[start...] + list[..<start]).first { $0.id != id && entry($0.id) == nil }?.id
  }

  private func runNext() {
    guard !entries.contains(where: { $0.state == .running }),
          let index = entries.firstIndex(where: { $0.state == .waiting })
    else { return }
    entries[index].state = .running
    save()
    let entry = entries[index]
    let digest = digests.removeValue(forKey: entry.id)
    Task {
      await run(entry, decidedOn: digest)
      runNext()
    }
  }

  private func run(_ entry: DecisionEntry, decidedOn digest: Task<String, any Error>?) async {
    let held: String, current: String
    do {
      guard let digest else { throw CancellationError() }
      held = try await digest.value
      current = try await SubmissionDigest.read(folder: entry.folder).value
    } catch {
      fail(entry.id, "submission.json could not be read: \(error.localizedDescription)")
      return
    }
    guard held == current else {
      fail(entry.id, Self.changed)
      return
    }

    let result: ScriptResult
    do {
      result = try await runner.run(AppController.python,
                                    arguments: [settings.checkoutFolder + "/" + AppSettings.reviewScript,
                                                "decide", "--json"],
                                    environment: ["STAR_HORIZON_CORPUS": entry.corpus, "STAR_HORIZON_NOTIFY": "0"],
                                    input: try Self.request(for: entry))
    } catch {
      fail(entry.id, "Could not run the decide command: \(error.localizedDescription)")
      return
    }

    let answer = try? JSONDecoder().decode(Answer.self, from: Data(result.output.utf8))
    if let answer, answer.ok, result.status == 0 {
      entries.removeAll { $0.id == entry.id }
      save()
      notices = Array((notices + [answer.message]).suffix(5))
      succeeded(entry.id)
    } else if let answer {
      fail(entry.id, answer.message, answer.output.isEmpty ? result.errorOutput : answer.output)
    } else {
      let text = result.errorOutput.isEmpty ? result.output : result.errorOutput
      let last = text.split(whereSeparator: \.isNewline).last.map { String($0.prefix(300)) }
      fail(entry.id, "The decide command exited \(result.status)" + (last.map { ": " + $0 } ?? "."), text)
    }
  }

  static func request(for entry: DecisionEntry) throws -> Data {
    var request: [String: Any] = ["id": entry.id, "decision": entry.decision.rawValue]
    if let frames = entry.frames {
      request["frames"] = frames.map { ["applies_to": $0.appliesTo, "precision": $0.precision, "tags": $0.tags] }
    } else if let precision = entry.precision {
      request["precision"] = precision
      request["tags"] = entry.tags
    }
    return try JSONSerialization.data(withJSONObject: request, options: .sortedKeys)
  }

  private func fail(_ id: String, _ message: String, _ output: String = "") {
    guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
    // the end of a long output is what says what went wrong
    entries[index].state = .failed(message: message, output: String(output.suffix(Self.outputLimit)))
    save()
  }

  private func save() {
    if entries.isEmpty {
      defaults.removeObject(forKey: Self.key)
    } else if let data = try? JSONEncoder().encode(entries.map(Saved.init)) {
      defaults.set(data, forKey: Self.key)
    }
  }

  private struct Answer: Decodable {
    var ok: Bool
    var message: String
    var output: String
  }

  /// An entry as it is kept. One with no failure was waiting or running.
  private struct Saved: Codable {
    var id, title, folder, corpus: String
    var decision: Decision
    var precision: String?
    var tags: [String]
    var frames: [FrameDecision]?
    var message: String?
    var output: String?

    init(_ entry: DecisionEntry) {
      (id, title, folder, corpus) = (entry.id, entry.title, entry.folder, entry.corpus)
      (decision, precision, tags, frames) = (entry.decision, entry.precision, entry.tags, entry.frames)
      if case let .failed(message, output) = entry.state {
        (self.message, self.output) = (message, output)
      }
    }

    var entry: DecisionEntry {
      DecisionEntry(id: id, title: title, folder: folder, corpus: corpus, decision: decision, precision: precision,
                    tags: tags, frames: frames, state: .failed(message: message ?? DecisionQueue.notFinished, output: output ?? ""))
    }
  }
}
