// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Foundation

/// Ties the monitor, the drain and the notifications to `AppModel`.
@MainActor
public final class AppController {
  static let python = "/usr/bin/python3"
  static let scanInterval = Duration.seconds(120)

  public let model: AppModel
  public let settings: AppSettings
  public let submissions: SubmissionStore
  public let decisions: DecisionQueue
  /// The mask edits not yet saved.
  public let maskEdits = MaskEditStore()
  /// Writes a mask edit back to the corpus.
  public private(set) lazy var maskSaver = MaskSaver(settings: settings, runner: runner, submissions: submissions,
                                                     edits: maskEdits, queue: decisions)
  /// The frames and masks every screen shows.
  public let images = FrameImageLoader()
  /// The Corpus section; nothing is read until it is first shown.
  public private(set) lazy var corpus = CorpusBrowser(
    store: CorpusStore(runner: runner, folders: { [settings] in (settings.corpusFolder, settings.checkoutFolder) },
                       edits: edits),
    images: images)
  /// Saves cameras and notes, for both sections.
  public let edits: CatalogEditor

  private let monitor: IncomingMonitor
  private let notifier: any Notifying
  private let runner: any ScriptRunning
  private let now: @Sendable () -> Date
  private var started = false

  public init(model: AppModel, settings: AppSettings, monitor: IncomingMonitor, notifier: any Notifying,
              runner: any ScriptRunning, decisionDefaults: UserDefaults = .standard,
              now: @escaping @Sendable () -> Date = { Date() })
  {
    self.model = model
    self.settings = settings
    self.monitor = monitor
    self.notifier = notifier
    self.runner = runner
    self.now = now
    let edits = CatalogEditor(runner: runner, folders: { (settings.corpusFolder, settings.checkoutFolder) })
    self.edits = edits
    submissions = SubmissionStore(model: model, settings: settings, runner: runner, edits: edits)
    decisions = DecisionQueue(settings: settings, runner: runner, defaults: decisionDefaults)
    submissions.keeps = { [decisions] in decisions.entry($0) != nil }
    decisions.succeeded = { [weak self] id in
      guard let self else { return }
      submissions.remove(id)
      maskEdits.discard(submission: id)
      Task {
        await self.scan()
        await self.submissions.refresh()
      }
    }
  }

  public static func system() -> AppController {
    let notifier = SystemNotifier()
    return AppController(model: AppModel(),
                         settings: AppSettings(loginItem: SystemLoginItem()),
                         monitor: IncomingMonitor(reader: FileSystemCorpusReader(), notifier: notifier,
                                                  store: DefaultsAnnouncedStore()),
                         notifier: notifier,
                         runner: ScriptRunner())
  }

  /// Asks for permission to notify, then scans now, every two minutes and when the Mac wakes. FSEvents does not
  /// report changes made elsewhere on an NFS share, so it polls.
  public func start() {
    guard !started else { return }
    started = true
    // Apart from the scans: the permission prompt may sit unanswered.
    Task { model.notificationsRefused = await notifier.requestPermission() }
    Task {
      while !Task.isCancelled {
        await scan()
        try? await Task.sleep(for: Self.scanInterval)
      }
    }
    NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                      queue: .main)
    { [weak self] _ in
      Task { @MainActor in await self?.scan() }
    }
  }

  public func scan() async {
    let outcome = await monitor.scan(corpus: settings.corpusFolder)
    model.apply(outcome, now: now())
  }

  public func refreshNotificationPermission() async {
    model.notificationsRefused = await notifier.isRefused()
  }

  /// One drain pass, then a scan. The drain's own notification is off: the scan announces what it downloaded.
  public func checkGitHubNow() async {
    guard !model.isCheckingGitHub else { return }
    model.isCheckingGitHub = true
    model.checkMessage = nil
    do {
      let result = try await runner.run(Self.python,
                                        arguments: [settings.checkoutFolder + "/" + AppSettings.drainScript],
                                        environment: ["STAR_HORIZON_CORPUS": settings.corpusFolder,
                                                      "STAR_HORIZON_NOTIFY": "0"])
      model.checkMessage = Self.message(for: result)
    } catch {
      model.checkMessage = "Could not run the drain: \(error.localizedDescription)"
    }
    await scan()
    model.isCheckingGitHub = false
  }

  /// What to say about a finished pass; nil when it simply worked.
  static func message(for result: ScriptResult) -> String? {
    if result.status == 0 {
      return result.output.contains("another drain is running") ? "Another drain is already running." : nil
    }
    let text = result.errorOutput.isEmpty ? result.output : result.errorOutput
    let last = text.split(whereSeparator: \.isNewline).last.map { String($0.prefix(300)) }
    return "The drain exited \(result.status)" + (last.map { ": " + $0 } ?? ".")
  }
}
