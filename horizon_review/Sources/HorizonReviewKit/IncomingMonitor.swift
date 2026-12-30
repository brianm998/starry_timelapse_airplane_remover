// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// The ids already announced, kept across restarts; nil before the first run.
public protocol AnnouncedStore: Sendable {
  func load() -> Set<String>?
  func save(_ ids: Set<String>)
}

public struct DefaultsAnnouncedStore: AnnouncedStore {
  static let key = "announcedSubmissions"
  /// `UserDefaults` is thread-safe.
  private nonisolated(unsafe) let defaults: UserDefaults

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  public func load() -> Set<String>? {
    defaults.stringArray(forKey: Self.key).map(Set.init)
  }

  public func save(_ ids: Set<String>) {
    defaults.set(ids.sorted(), forKey: Self.key)
  }
}

public enum ScanOutcome: Sendable, Equatable {
  case scanned(CorpusScan)
  /// The corpus is missing or did not answer in time: what was known before still stands.
  case unreachable
}

/// Looks at `incoming/` and announces each new submission once. The app decides when (`AppController`).
public actor IncomingMonitor {
  /// More new submissions than this in one scan give one summary.
  static let summaryThreshold = 3

  private let reader: any CorpusReading
  private let notifier: any Notifying
  private let store: any AnnouncedStore
  private let timeout: TimeInterval
  /// The scan in progress, until it answers or times out.
  private var current: Task<ScanOutcome, Never>?
  /// A read has not returned, even if its scan gave up on it.
  private var reading = false

  public init(reader: any CorpusReading, notifier: any Notifying, store: any AnnouncedStore,
              timeout: TimeInterval = 10)
  {
    self.reader = reader
    self.notifier = notifier
    self.store = store
    self.timeout = timeout
  }

  /// Waits for a scan already going and then looks again, so the answer is never older than the question.
  /// While a read is stuck no other is started.
  public func scan(corpus: String) async -> ScanOutcome {
    while let current { _ = await current.value }
    if reading { return .unreachable }
    reading = true
    let task = Task { await self.readAndAnnounce(corpus: corpus) }
    current = task
    return await task.value
  }

  private func readAndAnnounce(corpus: String) async -> ScanOutcome {
    let result = await read(corpus: corpus)
    // Cleared here and not by the caller, so that a waiter never finds a finished scan still in the way.
    defer { current = nil }
    // nil: timed out, and `reading` stays set until the read comes back.
    guard let result else { return .unreachable }
    reading = false
    guard case let .success(scan) = result else { return .unreachable }
    await announce(scan)
    return .scanned(scan)
  }

  private func readReturnedLate() {
    reading = false
  }

  /// The read's answer, or nil after `timeout`. On a GCD thread, so that a hung mount does not hold one of Swift
  /// concurrency's few threads.
  private func read(corpus: String) async -> Result<CorpusScan, any Error>? {
    let reader = reader
    let timeout = timeout
    return await withCheckedContinuation { continuation in
      let answer = FirstAnswer(continuation)
      DispatchQueue.global(qos: .utility).async {
        let result = Result { try reader.scan(corpus: corpus) }
        if !answer.give(result) {
          Task { await self.readReturnedLate() }
        }
      }
      DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
        _ = answer.give(nil)
      }
    }
  }

  private func announce(_ scan: CorpusScan) async {
    let ids = Set(scan.waiting.map(\.id))
    guard let announced = store.load() else {
      // The first run only counts.
      store.save(ids)
      return
    }
    let new = scan.waiting.filter { !announced.contains($0.id) }
    let remembered = announced.intersection(scan.present).union(ids)
    if remembered != announced { store.save(remembered) }
    if new.count > Self.summaryThreshold {
      await notifier.post(.summary(count: new.count))
    } else {
      for submission in new {
        await notifier.post(.new(submission))
      }
    }
  }
}

/// Resumes a continuation with whichever of the read and the timeout comes first.
private final class FirstAnswer: @unchecked Sendable {
  typealias Answer = Result<CorpusScan, any Error>?

  private let lock = NSLock()
  private var continuation: CheckedContinuation<Answer, Never>?

  init(_ continuation: CheckedContinuation<Answer, Never>) {
    self.continuation = continuation
  }

  /// Whether this answer was the one used.
  func give(_ answer: Answer) -> Bool {
    let taken = lock.withLock {
      defer { continuation = nil }
      return continuation
    }
    taken?.resume(returning: answer)
    return taken != nil
  }
}
