// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// One accepted sample, as `review.py corpus --json` gives it (horizon_corpus/README.md).
public struct CorpusSample: Identifiable, Equatable, Sendable {
  public struct Frame: Equatable, Sendable {
    public let name: String
    public let file: String
  }

  public struct Mask: Equatable, Sendable {
    public let file: String
    /// A frame's name, or "all".
    public let appliesTo: String
  }

  public struct Interaction: Equatable, Sendable {
    public let frame: String?
    public let band: String?
    public let firstMask: String?
  }

  public static let unknown = "Unknown"
  public static let notLanded = "not landed yet"

  public let sampleID: String
  public let folder: String
  public let kind: String?
  public let created: String?
  public let source: String?
  public let width: Int?
  public let height: Int?
  public let bitDepth: Int?
  public let format: String?
  public let frameCount: Int?
  public let precision: String?
  public let tags: [String]
  public let sceneGroup: String?
  public let split: String?
  public let inManifest: Bool
  public let notes: String
  public private(set) var ownerNotes: String
  public private(set) var camera: String?
  public private(set) var cameraSource: String?
  public let frames: [Frame]
  public let masks: [Mask]
  public let interaction: [Interaction]
  public let error: String?
  /// Everything the search field looks in, folded.
  private(set) var searchText = ""

  /// Unique even if one id is in both kind folders.
  public var id: String { folder.isEmpty ? sampleID : folder }

  /// nil without an id: there is nothing to call it.
  init?(_ json: JSONFields) {
    guard let sampleID = json.string("id"), !sampleID.isEmpty else { return nil }
    self.sampleID = sampleID
    folder = json.string("folder") ?? ""
    kind = json.string("kind")
    created = json.string("created")
    source = json.string("source")
    width = json.int("width")
    height = json.int("height")
    bitDepth = json.int("bit_depth")
    format = json.string("format")
    frameCount = json.int("frame_count")
    precision = json.string("precision")
    tags = json.strings("tags")
    sceneGroup = json.string("scene_group")
    split = json.string("split")
    inManifest = json.bool("in_manifest")
    notes = json.string("notes") ?? ""
    ownerNotes = json.string("owner_notes") ?? ""
    camera = json.string("camera")
    cameraSource = json.string("camera_source")
    frames = (json.objects("frames") ?? []).compactMap { frame in
      guard let file = frame.string("file") else { return nil }
      return Frame(name: frame.string("name") ?? (file as NSString).lastPathComponent, file: file)
    }
    masks = (json.objects("masks") ?? []).compactMap { mask in
      guard let file = mask.string("file"), let appliesTo = mask.string("applies_to") else { return nil }
      return Mask(file: file, appliesTo: appliesTo)
    }
    interaction = (json.objects("interaction") ?? []).map {
      Interaction(frame: $0.string("frame"), band: $0.string("band"), firstMask: $0.string("first_mask"))
    }
    error = json.string("error")
    searchText = foldedText
  }

  private var foldedText: String {
    CorpusFilter.folded(([sampleID, sceneGroup ?? "", camera ?? "", notes, ownerNotes] + tags)
      .joined(separator: "\n"))
  }

  var catalog: CatalogValues {
    get { CatalogValues(camera: camera, cameraSource: cameraSource, notes: ownerNotes) }
    set {
      camera = newValue.camera
      cameraSource = newValue.cameraSource
      ownerNotes = newValue.notes
      searchText = foldedText
    }
  }

  public var cameraName: String { camera ?? Self.unknown }
  public var kindName: String { kind ?? Self.unknown }
  public var formatName: String { format ?? Self.unknown }
  public var bitDepthName: String { bitDepth.map { "\($0)-bit" } ?? Self.unknown }
  public var precisionName: String { precision ?? Self.unknown }
  public var sceneGroupName: String { sceneGroup ?? Self.unknown }
  public var splitName: String { inManifest ? split ?? Self.unknown : Self.notLanded }
  public var frameTotal: Int { frameCount ?? frames.count }
  public var pixelCount: Int { (width ?? 0) * (height ?? 0) }

  /// `7952 × 5304 (42 MP)`.
  public var resolutionName: String {
    guard let width, let height, width > 0, height > 0 else { return Self.unknown }
    let megapixels = Double(width) * Double(height) / 1_000_000
    let shown = megapixels >= 1 ? String(Int(megapixels.rounded())) : String(format: "%.1f", megapixels)
    return "\(width) × \(height) (\(shown) MP)"
  }

  /// `created`'s day, `yyyy-MM-dd`; nil when it does not start with one.
  public var day: String? {
    guard let prefix = created?.prefix(10), prefix.wholeMatch(of: /\d{4}-\d{2}-\d{2}/) != nil else { return nil }
    return String(prefix)
  }

  private func file(_ path: String) -> FolderFile {
    FolderFile(folder: URL(filePath: folder), path: path)
  }

  private func mask(for frame: Frame) -> Mask? {
    masks.first { $0.appliesTo == frame.name } ?? masks.first { $0.appliesTo == "all" }
  }

  /// The frame and mask that stand for the sample in the grid: the first frame with a mask of its own.
  public var cover: (frame: FolderFile, mask: FolderFile?)? {
    guard !folder.isEmpty,
          let frame = frames.first(where: { mask(for: $0) != nil }) ?? frames.first
    else { return nil }
    return (file(frame.file), mask(for: frame).map { file($0.file) })
  }

  /// Every frame with its mask, for the viewer.
  public var viewerItems: [ViewerItem] {
    guard !folder.isEmpty else { return [] }
    var seen: Set<String> = []
    return frames.compactMap { frame in
      guard seen.insert(frame.file).inserted else { return nil }
      let record = interaction.first { $0.frame == frame.name }
      return ViewerItem(id: frame.file, name: frame.name, frame: file(frame.file),
                        mask: mask(for: frame).map { file($0.file) },
                        firstMask: record?.firstMask.map(file), band: record?.band.map(file))
    }
  }
}

/// `review.py corpus --json`, decoded.
struct CorpusListing: Equatable, Sendable {
  let samples: [CorpusSample]
  let manifestError: String?

  init(_ output: String) throws {
    let json = try ReviewListing.object(output)
    guard let entries = json.objects("samples") else {
      throw ReviewListing.Failure(reason: "review.py's answer has no samples.")
    }
    var seen: Set<String> = []
    samples = entries.compactMap(CorpusSample.init).filter { seen.insert($0.id).inserted }
    manifestError = json.string("manifest_error")
  }
}
