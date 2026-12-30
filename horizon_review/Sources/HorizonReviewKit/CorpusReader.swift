// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A downloaded submission waiting for review. Only what is safe to show: nothing a submitter typed.
public struct IncomingSubmission: Sendable, Equatable {
  public enum Kind: String, Sendable {
    case stationary, moving
  }

  public let id: String
  public let kind: Kind?
  public let frameCount: Int?

  public init(id: String, kind: Kind?, frameCount: Int?) {
    self.id = id
    self.kind = kind
    self.frameCount = frameCount
  }
}

/// `reports/drain-status.json` as found on disk.
public enum DrainStatusFile: Sendable, Equatable {
  case absent
  case unreadable
  case contents(Data)
}

/// One look at the corpus.
public struct CorpusScan: Sendable, Equatable {
  /// The submissions waiting for review, by id.
  public var waiting: [IncomingSubmission]
  /// Every name in `incoming/`, whether or not it counts: an id is forgotten only once it has left the folder.
  public var present: Set<String>
  public var drainStatus: DrainStatusFile

  public init(waiting: [IncomingSubmission], present: Set<String>? = nil, drainStatus: DrainStatusFile = .absent) {
    self.waiting = waiting
    self.present = present ?? Set(waiting.map(\.id))
    self.drainStatus = drainStatus
  }
}

/// Reads the corpus. The call blocks, for as long as the NAS takes: never make it on the main thread.
public protocol CorpusReading: Sendable {
  /// Throws when `incoming/` cannot be listed.
  func scan(corpus: String) throws -> CorpusScan
}

public struct FileSystemCorpusReader: CorpusReading {
  /// relay/PROTOCOL.md's limit on submission.json, as drain.py.
  static let maxMetadataBytes = 8 * 1024 * 1024

  public init() {}

  public func scan(corpus: String) throws -> CorpusScan {
    let incoming = corpus + "/incoming"
    let names = try FileManager.default.contentsOfDirectory(atPath: incoming)
    var waiting: [IncomingSubmission] = []
    for name in names.sorted() where Self.isSafe(name) {
      let folder = incoming + "/" + name
      // `attributesOfItem` does not follow links, so a link is neither a directory nor a file here.
      guard type(of: folder) == .typeDirectory,
            type(of: folder + "/submission.json") == .typeRegular,
            !inCorpus(name, corpus: corpus)
      else { continue }
      waiting.append(submission(name, file: folder + "/submission.json"))
    }
    return CorpusScan(waiting: waiting, present: Set(names), drainStatus: drainStatus(corpus: corpus))
  }

  /// review.py's `FILE_SAFE`; a leading dot (the drain's partial downloads) fails it.
  static func isSafe(_ name: String) -> Bool {
    name.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_.\-]{0,199}/) != nil
  }

  private func type(of path: String) -> FileAttributeType? {
    (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType
  }

  /// As review.py's `in_corpus`.
  private func inCorpus(_ id: String, corpus: String) -> Bool {
    ["stationary", "moving"].contains { kind in
      [id, "upload-\(id)"].contains { name in
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: "\(corpus)/corpus/\(kind)/\(name)", isDirectory: &isDirectory)
          && isDirectory.boolValue
      }
    }
  }

  private func submission(_ id: String, file: String) -> IncomingSubmission {
    var json: [String: Any] = [:]
    let size = (try? FileManager.default.attributesOfItem(atPath: file))?[.size] as? Int
    if let size, size <= Self.maxMetadataBytes,
       let data = FileManager.default.contents(atPath: file),
       let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    {
      json = object
    }
    let kind = (json["sequence"] as? [String: Any])?["kind"] as? String
    return IncomingSubmission(id: id,
                              kind: kind.flatMap(IncomingSubmission.Kind.init),
                              frameCount: (json["frames"] as? [Any])?.count)
  }

  private func drainStatus(corpus: String) -> DrainStatusFile {
    do {
      return .contents(try Data(contentsOf: URL(filePath: corpus + "/reports/drain-status.json")))
    } catch CocoaError.fileReadNoSuchFile {
      return .absent
    } catch {
      return .unreadable
    }
  }
}
