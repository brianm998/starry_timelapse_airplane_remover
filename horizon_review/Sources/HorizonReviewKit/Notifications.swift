// SPDX-License-Identifier: GPL-3.0-or-later

import UserNotifications

/// A desktop notification. Its text is made from an id's kind and frame count only, never from anything a
/// submitter wrote.
public struct Announcement: Sendable, Equatable {
  public let title: String
  public let body: String
  /// The submission a click opens; nil for a summary.
  public let submissionID: String?

  public static func new(_ submission: IncomingSubmission) -> Announcement {
    let kind = switch submission.kind {
    case .stationary: "Stationary sequence"
    case .moving: "Moving sequence"
    case nil: "Unknown kind"
    }
    let frames = submission.frameCount.map { ", \($0) frame\($0 == 1 ? "" : "s")" } ?? ""
    return Announcement(title: "New horizon submission", body: kind + frames, submissionID: submission.id)
  }

  public static func summary(count: Int) -> Announcement {
    Announcement(title: "New horizon submissions", body: "\(count) submissions are waiting for review.",
                 submissionID: nil)
  }
}

/// Behind a protocol: `UNUserNotificationCenter` needs a real app bundle and fails in a test process.
public protocol Notifying: Sendable {
  /// Asks for permission if it was never asked; whether notifications are refused.
  func requestPermission() async -> Bool
  func isRefused() async -> Bool
  func post(_ announcement: Announcement) async
}

public struct SystemNotifier: Notifying {
  static let submissionKey = "submission"

  public init() {}

  /// False for a bare executable (`swift run`), where `UNUserNotificationCenter.current()` traps.
  static var isAvailable: Bool { Bundle.main.bundleIdentifier != nil }

  public func requestPermission() async -> Bool {
    guard Self.isAvailable else { return false }
    _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    return await isRefused()
  }

  public func isRefused() async -> Bool {
    guard Self.isAvailable else { return false }
    return await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
  }

  public func post(_ announcement: Announcement) async {
    guard Self.isAvailable else { return }
    let content = UNMutableNotificationContent()
    content.title = announcement.title
    content.body = announcement.body
    content.sound = .default
    if let id = announcement.submissionID {
      content.userInfo = [Self.submissionKey: id]
    }
    let request = UNNotificationRequest(identifier: announcement.submissionID ?? "summary",
                                        content: content, trigger: nil)
    try? await UNUserNotificationCenter.current().add(request)
  }
}
