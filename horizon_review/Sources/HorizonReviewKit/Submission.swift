// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// One waiting submission as `review.py list --json` gives it (horizon_corpus/README.md). Everything but the id and
/// the folder may be missing, and unknown keys are ignored. Text in it comes from the submitter: show it as plain
/// text only.
public struct Submission: Identifiable, Equatable, Sendable {
  public struct Frame: Equatable, Sendable, Decodable {
    public var name: String
    public var file: String
    public var index: Int?
    public var role: String?
  }

  public struct Mask: Equatable, Sendable, Decodable {
    public var appliesTo: String
    public var file: String
    /// The values it would be accepted with; the precision is "" when there is none.
    public var precision: String?
    public var tags: [String]?
    /// `masks-submitted/` holds the mask as submitted: it has been edited.
    public var revised: Bool?

    enum CodingKeys: String, CodingKey {
      case appliesTo = "applies_to"
      case file, precision, tags, revised
    }
  }

  public struct Interaction: Equatable, Sendable, Decodable {
    public var frame: String?
    public var band: String?
    public var firstMask: String?

    enum CodingKeys: String, CodingKey {
      case frame, band
      case firstMask = "first_mask"
    }
  }

  public struct FirstFit: Equatable, Sendable, Decodable {
    public var text: String?
    public var bad: Bool?
  }

  public struct Findings: Equatable, Sendable {
    public var lines: [String] = []
    /// Corpus sample id to the number of frames that look like it.
    public var duplicateOf: [String: Int] = [:]
    public var firstFit: [FirstFit] = []
  }

  public var id: String
  public var folder: String
  public var origin: String?
  public var created: String?
  public var kind: String?
  public var sequence: String?
  public var width: Int?
  public var height: Int?
  public var bitDepth: Int?
  public var format: String?
  public var frameCount: Int?
  public var precision: String?
  public var tags: [String] = []
  public var notes: String = ""
  public var importProblems: [String] = []
  public var findings = Findings()
  public var frames: [Frame] = []
  public var masks: [Mask] = []
  public var interaction: [Interaction] = []
  public var issueURL: String?
  public var canDecide = false
  public var whyNot: String?
  public var camera: String?
  public var cameraSource: String?
  public var ownerNotes: String = ""

  /// Without what the catalogue holds: what submission.json and the checks say.
  var uncatalogued: Submission {
    var submission = self
    submission.catalog = CatalogValues(camera: nil, cameraSource: nil, notes: "")
    return submission
  }

  var catalog: CatalogValues {
    get { CatalogValues(camera: camera, cameraSource: cameraSource, notes: ownerNotes) }
    set {
      camera = newValue.camera
      cameraSource = newValue.cameraSource
      ownerNotes = newValue.notes
    }
  }

  /// How many times the app has saved one of the masks; not part of the listing.
  public var maskRevision = 0

  public var isUpload: Bool { origin == "github" }

  /// The frames the submitter painted a mask on; the rest of `frames` are extras.
  public var paintedFrames: [Frame] { frames.filter { $0.role != "extra" } }

  public var hasWarning: Bool {
    !canDecide || !findings.lines.isEmpty || !findings.duplicateOf.isEmpty
      || findings.firstFit.contains { $0.bad == true }
  }

  public var createdDate: Date? {
    guard let created else { return nil }
    return (try? Date(created, strategy: .iso8601))
      ?? (try? Date(created, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
  }

  public var resolution: String? {
    guard let width, let height else { return nil }
    return "\(width)×\(height)"
  }

  public func isRevised(mask path: String) -> Bool {
    masks.contains { $0.file == path && $0.revised == true }
  }

  /// The issue on GitHub, only for an upload and only at an https github.com address.
  public var issueLink: URL? {
    guard isUpload, let issueURL, let parts = URLComponents(string: issueURL),
          parts.scheme == "https", parts.host?.lowercased() == "github.com",
          parts.user == nil, parts.password == nil, parts.port == nil
    else { return nil }
    return parts.url
  }

  /// The folder as a URL, without asking the file system: the corpus may be on a mount that hangs.
  public var folderURL: URL { URL(filePath: folder, directoryHint: .isDirectory) }

  /// What the viewer shows: the painted frames first, then the extras, each with the mask that applies to it
  /// (a stationary submission's one mask applies to all).
  public var viewerItems: [ViewerItem] {
    let folder = folderURL
    let ordered = paintedFrames + frames.filter { $0.role == "extra" }
    func file(_ path: String?) -> FolderFile? { path.map { FolderFile(folder: folder, path: $0) } }
    var seen: Set<String> = []
    return ordered.compactMap { frame in
      guard seen.insert(frame.file).inserted else { return nil }
      let mask = masks.first { $0.appliesTo == frame.name } ?? masks.first { $0.appliesTo == "all" }
      let records = interaction.filter { $0.frame == frame.name }
      return ViewerItem(id: frame.file, name: frame.name,
                        frame: FolderFile(folder: folder, path: frame.file),
                        mask: file(mask?.file),
                        firstMask: file(records.lazy.compactMap(\.firstMask).first),
                        band: file(records.lazy.compactMap(\.band).first),
                        revision: maskRevision)
    }
  }
}

/// An element that could not be decoded is dropped, not the whole list.
private struct Lossy<Value: Decodable>: Decodable {
  let value: Value?

  init(from decoder: any Decoder) throws {
    value = try? Value(from: decoder)
  }
}

private extension KeyedDecodingContainer {
  /// nil for a missing key or one of another type.
  func optional<T: Decodable>(_ key: Key) -> T? {
    (try? decodeIfPresent(T.self, forKey: key)) ?? nil
  }

  func list<T: Decodable>(_ key: Key) -> [T] {
    (optional(key) as [Lossy<T>]?)?.compactMap(\.value) ?? []
  }
}

extension Submission.Findings: Decodable {
  private enum Keys: String, CodingKey {
    case lines
    case duplicateOf = "duplicate_of"
    case firstFit = "first_fit"
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: Keys.self)
    lines = values.list(.lines)
    duplicateOf = values.optional(.duplicateOf) ?? [:]
    firstFit = values.list(.firstFit)
  }
}

extension Submission: Decodable {
  private enum Keys: String, CodingKey {
    case id, folder, origin, created, kind, sequence, width, height, format, precision, tags, notes, findings
    case frames, masks, interaction, camera
    case cameraSource = "camera_source"
    case ownerNotes = "owner_notes"
    case bitDepth = "bit_depth"
    case frameCount = "frame_count"
    case importProblems = "import_problems"
    case issueURL = "issue_url"
    case canDecide = "can_decide"
    case whyNot = "why_not"
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: Keys.self)
    id = try values.decode(String.self, forKey: .id)
    folder = try values.decode(String.self, forKey: .folder)
    origin = values.optional(.origin)
    created = values.optional(.created)
    kind = values.optional(.kind)
    sequence = values.optional(.sequence)
    width = values.optional(.width)
    height = values.optional(.height)
    bitDepth = values.optional(.bitDepth)
    format = values.optional(.format)
    frameCount = values.optional(.frameCount)
    precision = values.optional(.precision)
    tags = values.list(.tags)
    notes = values.optional(.notes) ?? ""
    importProblems = values.list(.importProblems)
    findings = values.optional(.findings) ?? Findings()
    frames = values.list(.frames)
    masks = values.list(.masks)
    interaction = values.list(.interaction)
    issueURL = values.optional(.issueURL)
    canDecide = values.optional(.canDecide) ?? false
    whyNot = values.optional(.whyNot)
    camera = values.optional(.camera)
    cameraSource = values.optional(.cameraSource)
    ownerNotes = values.optional(.ownerNotes) ?? ""
  }
}

/// The whole answer of `list --json`.
public struct SubmissionList: Equatable, Sendable {
  public var githubError: String?
  public var submissions: [Submission]
  /// Entries that could not be read at all.
  public var unreadable: Int

  public enum Failure: Error, Equatable {
    case notJSON
    case unknownSchema
  }

  private struct Document: Decodable {
    var schema: Int
    var github_error: String?
    var submissions: [Lossy<Submission>]
  }

  public init(json: Data) throws {
    guard let document = try? JSONDecoder().decode(Document.self, from: json) else { throw Failure.notJSON }
    guard document.schema == 1 else { throw Failure.unknownSchema }
    githubError = document.github_error
    var seen: Set<String> = []
    submissions = document.submissions.compactMap(\.value).filter { seen.insert($0.id).inserted }
    unreadable = document.submissions.count { $0.value == nil }
  }
}
