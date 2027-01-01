// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// One mask's values as `review.py decide` takes them in `frames`.
public struct FrameDecision: Codable, Equatable, Sendable {
  public var appliesTo: String
  public var precision: String
  public var tags: [String]

  enum CodingKeys: String, CodingKey {
    case appliesTo = "applies_to"
    case precision, tags
  }
}

/// The owner's choices for one submission.
struct DecisionForm: Equatable {
  static let precisions = ["exact", "approximate"]
  /// The scene tags offered (HorizonSubmissionPrompt.tags); a submission's own tags are offered too.
  static let standardTags = ["trees_near", "trees_far", "mountains", "snow", "moon", "clouds",
                             "lit_foreground", "dark_foreground", "water", "city_lights"]

  struct Frame: Equatable {
    let appliesTo: String
    var precision: String?
    var tags: Set<String>
  }

  enum Scope: String, CaseIterable, Identifiable {
    case all, frame

    var id: String { rawValue }
    var title: String { self == .all ? "All frames" : "This frame" }
  }

  enum TagState { case off, on, mixed }

  /// The values of the whole sample, where there are no per-frame ones. nil until chosen: there is no default when
  /// none was submitted.
  var precision: String?
  var tags: Set<String>
  /// One per mask of a moving submission with more than one, else empty.
  var frames: [Frame]
  private(set) var submitted: [Frame]
  var scope = Scope.all
  /// Deny has been pressed and waits to be confirmed.
  var confirmingDeny = false
  private let submittedPrecision: String?
  private let submittedTags: Set<String>

  init(_ submission: Submission) {
    let precision = Self.known(submission.precision)
    var seen: Set<String> = []
    var masks: [Frame] = []
    if submission.kind == "moving" {
      masks = submission.masks.filter { seen.insert($0.appliesTo).inserted }.map {
        // the list gives every mask its effective values: "" is no precision
        Frame(appliesTo: $0.appliesTo, precision: $0.precision.map(Self.known) ?? precision,
              tags: Set($0.tags ?? submission.tags))
      }
    }
    if masks.count < 2 { masks = [] }
    self.precision = precision
    tags = Set(submission.tags)
    frames = masks
    submitted = masks
    submittedPrecision = precision
    submittedTags = Set(submission.tags)
  }

  private static func known(_ precision: String?) -> String? {
    precision.flatMap { precisions.contains($0) ? $0 : nil }
  }

  /// Whether choices made on `old` still apply: nothing that `submission.json` says has changed. The checks,
  /// whether it can be decided, and the camera and notes come from elsewhere.
  static func sameAsDecided(_ old: Submission, _ new: Submission) -> Bool {
    var old = old
    old.catalog = new.catalog
    old.findings = new.findings
    old.canDecide = new.canDecide
    old.whyNot = new.whyNot
    old.issueURL = new.issueURL
    // a saved mask keeps the choices
    old.maskRevision = new.maskRevision
    var new = new
    for index in old.masks.indices { old.masks[index].revised = nil }
    for index in new.masks.indices { new.masks[index].revised = nil }
    return old == new
  }

  var showsScope: Bool { !frames.isEmpty }

  var isChanged: Bool {
    frames != submitted || precision != submittedPrecision || tags != submittedTags
  }

  mutating func reset() {
    (precision, tags, frames) = (submittedPrecision, submittedTags, submitted)
  }

  /// The mask of the viewer's item; nil for an extra frame.
  func key(forItem item: String?, in submission: Submission) -> String? {
    guard let name = submission.frames.first(where: { $0.file == item })?.name else { return nil }
    return (frames.first { $0.appliesTo == name } ?? frames.first { $0.appliesTo == "all" })?.appliesTo
  }

  /// The frames that `key` names; every one for nil.
  private func chosen(_ key: String?) -> [Frame] {
    frames.filter { key == nil || $0.appliesTo == key }
  }

  private mutating func change(_ key: String?, _ body: (inout Frame) -> Void) {
    for index in frames.indices where key == nil || frames[index].appliesTo == key {
      body(&frames[index])
    }
  }

  /// nil when there is none, or the frames differ.
  func precision(of key: String?) -> String? {
    guard showsScope else { return precision }
    let values = Set(chosen(key).map(\.precision))
    return values.count == 1 ? values.first! : nil
  }

  func isPrecisionMixed(of key: String?) -> Bool {
    Set(chosen(key).map(\.precision)).count > 1
  }

  mutating func setPrecision(_ value: String, of key: String?) {
    if showsScope { change(key) { $0.precision = value } } else { precision = value }
  }

  func state(of tag: String, in key: String?) -> TagState {
    guard showsScope else { return tags.contains(tag) ? .on : .off }
    let chosen = chosen(key)
    let count = chosen.count { $0.tags.contains(tag) }
    return count == 0 ? .off : count == chosen.count ? .on : .mixed
  }

  mutating func setTag(_ tag: String, _ on: Bool, of key: String?) {
    func set(_ tags: inout Set<String>) {
      if on { tags.insert(tag) } else { tags.remove(tag) }
    }
    if showsScope { change(key) { set(&$0.tags) } } else { set(&tags) }
  }

  /// The viewer's item of the first frame with no precision, the painted frames first.
  func firstLacking(in submission: Submission) -> String? {
    let lacking = Set(frames.filter { $0.precision == nil }.map(\.appliesTo))
    guard !lacking.isEmpty else { return nil }
    return submission.viewerItems.first { key(forItem: $0.id, in: submission).map(lacking.contains) == true }?.id
  }

  /// What the strip says about each of the viewer's items.
  func marks(in submission: Submission) -> [String: [FrameMark]] {
    guard showsScope else { return [:] }
    var marks: [String: [FrameMark]] = [:]
    for item in submission.viewerItems {
      guard let key = key(forItem: item.id, in: submission),
            let index = frames.firstIndex(where: { $0.appliesTo == key })
      else { continue }
      var list: [FrameMark] = frames[index].precision == "approximate" ? [.approximate] : []
      if frames[index] != submitted[index] { list.append(.changed) }
      marks[item.id] = list.isEmpty ? nil : list
    }
    return marks
  }

  /// Every mask's values, when one differs from the others or from what was submitted; nil for the plain request.
  var sentFrames: [FrameDecision]? {
    guard let first = frames.first,
          frames != submitted || frames.contains(where: { $0.precision != first.precision || $0.tags != first.tags })
    else { return nil }
    return frames.map { FrameDecision(appliesTo: $0.appliesTo, precision: $0.precision ?? "", tags: $0.tags.sorted()) }
  }

  var sentPrecision: String? {
    guard showsScope else { return precision }
    return frames.contains { $0.precision == "approximate" } ? "approximate" : frames.first?.precision
  }

  func sentTags(_ submission: Submission) -> [String] {
    guard showsScope else { return tags.sorted() }
    // per frame the scripts take the union; a plain request keeps the sample's own tags as well
    let union = frames.reduce(into: Set<String>()) { $0.formUnion($1.tags) }
    return (sentFrames == nil ? union.union(submission.tags) : union).sorted()
  }

  /// The ten tags, then the submission's own.
  static func tagChoices(_ submission: Submission) -> [String] {
    var seen = Set(standardTags)
    let own = submission.tags + submission.masks.flatMap { $0.tags ?? [] }
    return standardTags + own.filter { seen.insert($0).inserted }
  }

  static func cannotDecide(_ submission: Submission) -> String? {
    submission.canDecide ? nil : "Cannot be decided: \(submission.whyNot ?? "no reason was given")"
  }

  /// Why Approve is disabled; nil when it is not.
  func approveBlocked(_ submission: Submission) -> String? {
    if let reason = Self.cannotDecide(submission) { return reason }
    guard showsScope else { return precision == nil ? "Choose a precision to approve." : nil }
    let lacking = frames.count { $0.precision == nil }
    if lacking == 0 { return nil }
    return lacking == 1 ? "1 frame has no precision." : "\(lacking) frames have no precision."
  }

  /// What a near-duplicate means for approving; it does not block.
  static func duplicateNote(_ submission: Submission) -> String? {
    let findings = submission.findings
    guard !findings.duplicateOf.isEmpty || findings.lines.contains(where: { $0.contains("nearDuplicate") })
    else { return nil }
    return "Near-duplicate: if approved, the sample will join the existing scene group."
  }

  static func denyQuestion(_ submission: Submission) -> String {
    let title = SubmissionRow.title(submission)
    let name = title == submission.id ? title : "\(title) (\(submission.id))"
    return "Deny \(name)? Its files are permanently deleted."
  }
}
