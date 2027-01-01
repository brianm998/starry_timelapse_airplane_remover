// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Observation

/// What the catalogue holds of one submission or sample (horizon_corpus/catalog.py): all the app may change.
public struct CatalogValues: Equatable, Sendable {
  public var camera: String?
  /// `name` (read from the shoot name), `owner` or nil.
  public var cameraSource: String?
  public var notes: String

  public init(camera: String?, cameraSource: String?, notes: String) {
    self.camera = camera
    self.cameraSource = cameraSource
    self.notes = notes
  }

  public var isFromShootName: Bool { camera != nil && cameraSource == "name" }

  func applying(_ change: CatalogChange) -> CatalogValues {
    var values = self
    switch change {
    case let .camera(camera):
      if camera != values.camera {
        values.camera = camera
        values.cameraSource = "owner"
      }
    case .confirmCamera:
      if values.isFromShootName { values.cameraSource = "owner" }
    case let .notes(notes):
      values.notes = notes
    }
    return values
  }
}

public enum CatalogChange: Equatable, Sendable {
  case camera(String?)
  /// The camera read from the shoot name is right.
  case confirmCamera
  case notes(String)

  /// What was typed in the camera field. Nothing, or "Unknown", is an unknown camera.
  static func typedCamera(_ text: String) -> CatalogChange {
    let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return .camera(name.isEmpty || name.caseInsensitiveCompare(CorpusSample.unknown) == .orderedSame ? nil : name)
  }

  /// The catalogue takes no control characters but line breaks, so a tab becomes a space.
  static func typedNotes(_ text: String) -> CatalogChange {
    .notes(text.replacingOccurrences(of: "\t", with: " "))
  }

  var what: String {
    switch self {
    case .camera, .confirmCamera: "camera was"
    case .notes: "notes were"
    }
  }
}

/// Saves camera and notes with `review.py catalog-set --json`, one save at a time. A change shows at once; when it
/// cannot be saved it is taken back, with the reason. The stores that list these register to be told.
@MainActor @Observable
public final class CatalogEditor {
  private struct Key: Hashable {
    let corpus: String
    let id: String
  }

  private struct Edit {
    let key: Key
    let change: CatalogChange
    let checkout: String
  }

  private struct Saved {
    let sequence: Int
    let key: Key
    let values: CatalogValues
  }

  /// Sends the values of (corpus, id) to whatever shows them.
  public typealias Observer = @MainActor (String, String, CatalogValues) -> Void

  @ObservationIgnored private let runner: any ScriptRunning
  @ObservationIgnored private let folders: @MainActor () -> (corpus: String, checkout: String)
  @ObservationIgnored private var observers: [Observer] = []
  /// The first is being saved.
  private var queue: [Edit] = []
  /// What is on disk, for the ids with a change on the way.
  @ObservationIgnored private var saved: [Key: CatalogValues] = [:]
  @ObservationIgnored private var log: [Saved] = []
  @ObservationIgnored private var sequence = 0
  @ObservationIgnored private var pump: Task<Void, Never>?
  private var failures: [Key: String] = [:]

  public init(runner: any ScriptRunning, folders: @escaping @MainActor () -> (corpus: String, checkout: String)) {
    self.runner = runner
    self.folders = folders
  }

  public func observe(_ observer: @escaping Observer) {
    observers.append(observer)
  }

  public func isSaving(_ id: String) -> Bool {
    let corpus = folders().corpus
    return queue.contains { $0.key == Key(corpus: corpus, id: id) }
  }

  /// Why the last change of `id` was taken back.
  public func failure(_ id: String) -> String? {
    failures[Key(corpus: folders().corpus, id: id)]
  }

  /// `current` is what is on show. A change that changes nothing sends nothing.
  public func commit(_ change: CatalogChange, to id: String, current: CatalogValues) {
    let (corpus, checkout) = folders()
    let key = Key(corpus: corpus, id: id)
    // a view may not have caught up with a change made just before
    let shown = saved[key].map { overlaid($0, key) } ?? current
    guard shown.applying(change) != shown else { return }
    failures[key] = nil
    if saved[key] == nil { saved[key] = current }
    queue.append(Edit(key: key, change: change, checkout: checkout))
    publish(key, shown.applying(change))
    if pump == nil { pump = Task { await drain() } }
  }

  /// Returns when nothing is left to save.
  public func settle() async {
    await pump?.value
  }

  /// Taken before a listing is asked for, and given to `reconcile` with its answer.
  func mark() -> Int { sequence }

  /// What to show for a listed item: a save that ended after the listing was asked for beats it, and changes on
  /// the way are laid over it.
  func reconcile(corpus: String, id: String, listed: CatalogValues, since mark: Int) -> CatalogValues {
    let key = Key(corpus: corpus, id: id)
    let base = log.last { $0.key == key && $0.sequence > mark }?.values ?? listed
    guard queue.contains(where: { $0.key == key }) else { return base }
    saved[key] = base
    return overlaid(base, key)
  }

  /// `base` with the changes of `key` that are on the way.
  private func overlaid(_ base: CatalogValues, _ key: Key) -> CatalogValues {
    queue.filter { $0.key == key }.reduce(base) { $0.applying($1.change) }
  }

  private func publish(_ key: Key, _ values: CatalogValues) {
    for observer in observers { observer(key.corpus, key.id, values) }
  }

  private func drain() async {
    while let edit = queue.first {
      let key = edit.key
      var failure: String?
      if let base = saved[key], base.applying(edit.change) != base {
        let next = base.applying(edit.change)
        failure = await send(edit, next)
        if failure == nil {
          saved[key] = next
          sequence += 1
          log.append(Saved(sequence: sequence, key: key, values: next))
        }
      }
      queue.removeFirst()
      if let failure { failures[key] = "The \(edit.change.what) not saved: \(failure)" }
      if let base = saved[key] {
        publish(key, overlaid(base, key))
        if !queue.contains(where: { $0.key == key }) { saved[key] = nil }
      }
    }
    pump = nil
  }

  /// nil when saved, else why not.
  private func send(_ edit: Edit, _ values: CatalogValues) async -> String? {
    var request: [String: Any] = ["id": edit.key.id, "camera": values.camera as Any? ?? NSNull(),
                                  "notes": values.notes]
    if edit.change == .confirmCamera { request["confirm_camera"] = true }
    do {
      let input = try JSONSerialization.data(withJSONObject: request, options: .sortedKeys)
      let result = try await runner.run(AppController.python,
                                        arguments: [edit.checkout + "/" + AppSettings.reviewScript,
                                                    "catalog-set", "--json"],
                                        environment: ["STAR_HORIZON_CORPUS": edit.key.corpus],
                                        input: input)
      let answer = (try? JSONSerialization.jsonObject(with: Data(result.output.utf8))) as? [String: Any]
      if result.status == 0, answer?["ok"] as? Bool == true { return nil }
      if let message = answer?["message"] as? String, !message.isEmpty { return String(message.prefix(300)) }
      let text = result.errorOutput.isEmpty ? result.output : result.errorOutput
      let last = text.split(whereSeparator: \.isNewline).last.map { String($0.prefix(300)) }
      return "the catalog-set command exited \(result.status)" + (last.map { ": " + $0 } ?? ".")
    } catch {
      return "the catalog-set command could not be run: \(error.localizedDescription)"
    }
  }
}
