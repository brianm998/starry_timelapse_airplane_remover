// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

/// Writes a waiting submission's edited mask back with `review.py revise --json`, or puts the submitted one back.
/// One run per submission at a time; its editing and deciding are locked meanwhile. A failed run leaves the edits.
@MainActor @Observable
public final class MaskSaver {
  public struct Failure: Error, Equatable, Sendable {
    /// The mask file it was about.
    public let mask: String
    public let message: String
    public let output: String
  }

  /// By submission id, until its next run.
  public private(set) var failures: [String: Failure] = [:]

  private let settings: AppSettings
  private let submissions: SubmissionStore
  private let edits: MaskEditStore
  private let queue: DecisionQueue
  @ObservationIgnored private let runner: any ScriptRunning

  public init(settings: AppSettings, runner: any ScriptRunning, submissions: SubmissionStore, edits: MaskEditStore,
              queue: DecisionQueue)
  {
    self.settings = settings
    self.runner = runner
    self.submissions = submissions
    self.edits = edits
    self.queue = queue
  }

  /// Whether a run may start on the submission now.
  func canRun(_ id: String) -> Bool {
    !edits.isSaving(id) && queue.entry(id) == nil
  }

  /// Saves the unsaved edit of the mask file. nil when there is none or a run may not start.
  @discardableResult
  public func save(_ id: String, mask: String) -> Task<Void, Never>? {
    guard canRun(id), edits.isEdited(id, mask), let model = edits.edit(id, mask)?.model else { return nil }
    model.endStroke()
    // a copy: what is saved is what there was when Save was pressed
    return start(id, mask: mask, buffer: (model.pixels, model.width, model.height))
  }

  /// Puts the submitted mask back, dropping any unsaved edit of it. The owner has confirmed.
  @discardableResult
  public func restore(_ id: String, mask: String) -> Task<Void, Never>? {
    guard canRun(id) else { return nil }
    return start(id, mask: mask, buffer: nil)
  }

  private func start(_ id: String, mask: String, buffer: ([UInt8], Int, Int)?) -> Task<Void, Never> {
    // locked before anything is awaited
    edits.setSaving(id, true)
    failures[id] = nil
    let corpus = settings.corpusFolder
    let script = settings.checkoutFolder + "/" + AppSettings.reviewScript
    return Task {
      defer { edits.setSaving(id, false) }
      do {
        let answer = try await run(id, mask: mask, buffer: buffer, script: script, corpus: corpus)
        edits.discard(submission: id, mask: mask)
        submissions.maskSaved(id, answer)
      } catch let failure as Failure {
        failures[id] = failure
      } catch {
        failures[id] = Failure(mask: mask, message: "Could not save the mask: \(error.localizedDescription)",
                               output: "")
      }
    }
  }

  /// The submission's new entry, if the command gave one that can be read.
  private func run(_ id: String, mask: String, buffer: ([UInt8], Int, Int)?, script: String,
                   corpus: String) async throws -> Submission?
  {
    var request: [String: Any] = ["id": id, "mask": mask]
    var folder: URL?
    defer {
      if let folder { try? FileManager.default.removeItem(at: folder) }
    }
    if let (pixels, width, height) = buffer {
      let temporary = FileManager.default.temporaryDirectory.appending(path: "horizon-review-mask-\(UUID().uuidString)")
      folder = temporary
      let image = temporary.appending(path: "mask.png")
      try await Task.detached {
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        try Self.writePNG(pixels, width: width, height: height, to: image)
      }.value
      request["from"] = image.path
    } else {
      request["revert"] = true
    }

    let result = try await runner.run(AppController.python, arguments: [script, "revise", "--json"],
                                      environment: ["STAR_HORIZON_CORPUS": corpus, "STAR_HORIZON_NOTIFY": "0"],
                                      input: try JSONSerialization.data(withJSONObject: request, options: .sortedKeys))

    let answer = try? JSONDecoder().decode(Answer.self, from: Data(result.output.utf8))
    if let answer, answer.ok, result.status == 0 { return answer.submission }
    let text = result.errorOutput.isEmpty ? result.output : result.errorOutput
    let message: String, output: String
    if let answer {
      (message, output) = (answer.message, answer.output.isEmpty ? result.errorOutput : answer.output)
    } else {
      let last = text.split(whereSeparator: \.isNewline).last.map { String($0.prefix(300)) }
      (message, output) = ("The revise command exited \(result.status)" + (last.map { ": " + $0 } ?? "."), text)
    }
    throw Failure(mask: mask, message: message, output: String(output.suffix(DecisionQueue.outputLimit)))
  }

  /// The buffer (1 sky, 0 ground) as an 8-bit grey PNG of 255 and 0.
  nonisolated static func writePNG(_ pixels: [UInt8], width: Int, height: Int, to url: URL) throws {
    let bytes = Data(pixels.map { $0 == 0 ? 0 : 255 })
    guard let provider = CGDataProvider(data: bytes as CFData),
          let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                              bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                              provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
  }

  private struct Answer: Decodable {
    var ok: Bool
    var message: String
    var output: String
    var submission: Submission?

    enum CodingKeys: String, CodingKey { case ok, message, output, submission }

    init(from decoder: any Decoder) throws {
      let values = try decoder.container(keyedBy: CodingKeys.self)
      ok = try values.decode(Bool.self, forKey: .ok)
      message = try values.decode(String.self, forKey: .message)
      output = try values.decode(String.self, forKey: .output)
      // an entry that cannot be read is listed again instead
      submission = try? values.decode(Submission.self, forKey: .submission)
    }
  }
}
