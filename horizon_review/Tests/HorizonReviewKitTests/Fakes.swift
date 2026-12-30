// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
@testable import HorizonReviewKit

/// Answers with what it was given; `block()` makes the next read hang until `release()`.
final class FakeReader: CorpusReading, @unchecked Sendable {
  struct Missing: Error {}

  private let lock = NSLock()
  private let gate = DispatchSemaphore(value: 0)
  private var answer: CorpusScan?
  private var blocking = false
  private var count = 0

  /// nil: the folder is missing.
  func set(_ scan: CorpusScan?) { lock.withLock { answer = scan } }
  func set(ids: [String]) {
    set(CorpusScan(waiting: ids.map { IncomingSubmission(id: $0, kind: .moving, frameCount: 13) }))
  }

  func block() { lock.withLock { blocking = true } }
  func release() {
    lock.withLock { blocking = false }
    gate.signal()
  }

  var reads: Int { lock.withLock { count } }

  func scan(corpus: String) throws -> CorpusScan {
    let wait = lock.withLock {
      count += 1
      return blocking
    }
    if wait { gate.wait() }
    guard let answer = lock.withLock({ answer }) else { throw Missing() }
    return answer
  }
}

final class FakeNotifier: Notifying, @unchecked Sendable {
  private let lock = NSLock()
  private var list: [Announcement] = []
  var refused = false

  var posted: [Announcement] { lock.withLock { list } }

  func requestPermission() async -> Bool { refused }
  func isRefused() async -> Bool { refused }
  func post(_ announcement: Announcement) async { lock.withLock { list.append(announcement) } }
}
