// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers

public struct PixelSize: Equatable, Sendable {
  public let width: Int
  public let height: Int

  public init(width: Int, height: Int) {
    self.width = width
    self.height = height
  }
}

/// Decodes frames and masks with ImageIO, off the main thread. Identical requests in flight share one
/// decode, results are kept in memory up to a byte limit and thumbnails also on disk. EXIF orientation
/// is not applied, so that a frame and its mask stay in the same pixel coordinates.
///
/// Failures are `FrameImageError`; a cancelled request throws `CancellationError`.
public actor FrameImageLoader {
  public static let defaultByteLimit = 1_500_000_000
  public static let previewMaxPixel = 3200
  public static let thumbnailMaxPixel = 480

  public static var defaultThumbnailFolder: URL {
    URL.cachesDirectory.appending(path: "com.brianm998.star.horizon-review")
  }

  private struct Flight {
    let id = UUID()
    let cancel = CancelFlag()
    var waiters: [UUID: CheckedContinuation<Loaded, any Error>] = [:]
  }

  private let decoder: ImageDecoder
  private let queue = OperationQueue()
  private var flights: [ImageRequest: Flight] = [:]

  public init(byteLimit: Int = FrameImageLoader.defaultByteLimit,
              thumbnailFolder: URL = FrameImageLoader.defaultThumbnailFolder)
  {
    self.init(byteLimit: byteLimit, thumbnailFolder: thumbnailFolder, willDecode: {})
  }

  /// `willDecode` runs on the decoding thread before each decode; tests hold it there.
  init(byteLimit: Int, thumbnailFolder: URL, willDecode: @escaping @Sendable () -> Void) {
    decoder = ImageDecoder(byteLimit: byteLimit, thumbnailFolder: thumbnailFolder, willDecode: willDecode)
    // a full-size decode is hundreds of MB, so not one per waiting frame
    queue.maxConcurrentOperationCount = 4
    queue.qualityOfService = .userInitiated
  }

  /// The frame at no more than `maxPixel` on its long edge, from its reduced copy when that is big enough.
  public func preview(_ file: FolderFile, maxPixel: Int = FrameImageLoader.previewMaxPixel) async throws -> CGImage {
    try await image(ImageRequest(file: file, kind: .preview(maxPixel)))
  }

  /// The frame as stored, at its own size and depth.
  public func full(_ file: FolderFile) async throws -> CGImage {
    try await image(ImageRequest(file: file, kind: .full))
  }

  public func thumbnail(_ file: FolderFile, maxPixel: Int = FrameImageLoader.thumbnailMaxPixel) async throws -> CGImage {
    try await image(ImageRequest(file: file, kind: .thumbnail(maxPixel)))
  }

  /// The mask at its own size; see `MaskImage.fitted(toWidth:height:)`.
  public func mask(_ file: FolderFile) async throws -> MaskImage {
    guard case .mask(let mask) = try await load(ImageRequest(file: file, kind: .mask))
    else { throw FrameImageError.notDecodable(file.path) }
    return mask
  }

  /// The stored pixel size, read from the header.
  public func size(of file: FolderFile) async throws -> PixelSize {
    guard case .size(let size) = try await load(ImageRequest(file: file, kind: .size))
    else { throw FrameImageError.notDecodable(file.path) }
    return size
  }

  var decodeCount: Int { decoder.decodeCount }
  var cachedBytes: Int { decoder.cachedBytes }
  var waiterCount: Int { flights.values.reduce(0) { $0 + $1.waiters.count } }

  private func image(_ request: ImageRequest) async throws -> CGImage {
    guard case .image(let image) = try await load(request)
    else { throw FrameImageError.notDecodable(request.file.path) }
    return image
  }

  private func load(_ request: ImageRequest) async throws -> Loaded {
    let waiter = UUID()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        join(request, waiter: waiter, continuation)
      }
    } onCancel: {
      Task { await self.leave(request, waiter: waiter) }
    }
  }

  private func join(_ request: ImageRequest, waiter: UUID,
                    _ continuation: CheckedContinuation<Loaded, any Error>)
  {
    if Task.isCancelled {
      continuation.resume(throwing: CancellationError())
      return
    }
    if flights[request] != nil {
      flights[request]?.waiters[waiter] = continuation
      return
    }
    var flight = Flight()
    flight.waiters[waiter] = continuation
    flights[request] = flight
    let id = flight.id, cancel = flight.cancel, decoder = decoder
    queue.addOperation {
      let result = Result { try decoder.run(request, cancel) }
      Task { await self.finish(request, flight: id, result) }
    }
  }

  /// One caller has given up; the decode is abandoned when none is left.
  private func leave(_ request: ImageRequest, waiter: UUID) {
    guard let continuation = flights[request]?.waiters.removeValue(forKey: waiter) else { return }
    continuation.resume(throwing: CancellationError())
    if let flight = flights[request], flight.waiters.isEmpty {
      flight.cancel.cancel()
      flights[request] = nil
    }
  }

  private func finish(_ request: ImageRequest, flight id: UUID, _ result: Result<Loaded, any Error>) {
    guard let flight = flights[request], flight.id == id else { return }
    flights[request] = nil
    for continuation in flight.waiters.values { continuation.resume(with: result) }
  }
}

private struct ImageRequest: Hashable, Sendable {
  enum Kind: Hashable, Sendable {
    case preview(Int)
    case thumbnail(Int)
    case full
    case mask
    case size
  }

  let file: FolderFile
  let kind: Kind
}

private enum Loaded: Sendable {
  case image(CGImage)
  case mask(MaskImage)
  case size(PixelSize)

  var bytes: Int {
    switch self {
    case .image(let image): image.bytesPerRow * image.height
    case .mask(let mask): mask.pixels.count
    case .size: MemoryLayout<PixelSize>.size
    }
  }
}

private final class CancelFlag: Sendable {
  private let cancelled = Mutex(false)
  func cancel() { cancelled.withLock { $0 = true } }
  func check() throws {
    if cancelled.withLock({ $0 }) { throw CancellationError() }
  }
}

/// Least recently used first out.
private struct ByteCache {
  struct Key: Hashable {
    let request: ImageRequest
    let size: Int
    let modified: Int
    /// A file renamed over another is new even with the same size and a coarse time.
    let inode: UInt64
  }

  let limit: Int
  private(set) var bytes = 0
  private var values: [Key: Loaded] = [:]
  /// Oldest first.
  private var order: [Key] = []

  init(limit: Int) {
    self.limit = limit
  }

  mutating func value(for key: Key) -> Loaded? {
    guard let value = values[key] else { return nil }
    order.removeAll { $0 == key }
    order.append(key)
    return value
  }

  mutating func insert(_ value: Loaded, for key: Key) {
    // and what an earlier state of the file gave
    for stale in order where stale.request == key.request {
      if let old = values.removeValue(forKey: stale) { bytes -= old.bytes }
    }
    order.removeAll { $0.request == key.request }
    guard value.bytes <= limit else { return }
    while bytes + value.bytes > limit, !order.isEmpty {
      if let old = values.removeValue(forKey: order.removeFirst()) { bytes -= old.bytes }
    }
    values[key] = value
    order.append(key)
    bytes += value.bytes
  }
}

/// The blocking half of the loader: everything here runs on its operation queue.
private final class ImageDecoder: Sendable {
  private static let types: Set<String> = [UTType.jpeg.identifier, UTType.png.identifier, UTType.tiff.identifier]
  /// Over four times the largest camera frame; a header claiming more is not decoded.
  private static let maxPixels = 200_000_000

  private let cache: Mutex<ByteCache>
  private let count = Mutex(0)
  private let thumbnailFolder: URL
  private let willDecode: @Sendable () -> Void

  init(byteLimit: Int, thumbnailFolder: URL, willDecode: @escaping @Sendable () -> Void) {
    cache = Mutex(ByteCache(limit: byteLimit))
    self.thumbnailFolder = thumbnailFolder
    self.willDecode = willDecode
  }

  var decodeCount: Int { count.withLock { $0 } }
  var cachedBytes: Int { cache.withLock { $0.bytes } }

  func run(_ request: ImageRequest, _ cancel: CancelFlag) throws -> Loaded {
    try cancel.check()
    let original = try request.file.resolved()
    let key = ByteCache.Key(request: request, size: original.size, modified: original.modified,
                            inode: original.inode)
    if let value = cache.withLock({ $0.value(for: key) }) { return value }
    try cancel.check()

    let value = try load(request, original, cancel)
    cache.withLock { $0.insert(value, for: key) }
    return value
  }

  private func load(_ request: ImageRequest, _ original: FolderFile.Resolved,
                    _ cancel: CancelFlag) throws -> Loaded
  {
    let path = request.file.path
    switch request.kind {
    case .size:
      return .size(try header(original.url, path).size)

    case .full:
      return .image(try decode(original.url, path, maxPixel: nil, cancel))

    case .mask:
      let image = try decode(original.url, path, maxPixel: nil, cancel)
      try cancel.check()
      guard let mask = MaskImage(image) else { throw FrameImageError.notDecodable(path) }
      return .mask(mask)

    case .preview(let maxPixel):
      return .image(try scaled(request.file, original, maxPixel: maxPixel, cancel))

    case .thumbnail(let maxPixel):
      let name = "\(original.url.path)\n\(original.size)\n\(original.modified)\n\(maxPixel)"
      let digest = SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
      let cached = thumbnailFolder.appending(path: digest + ".png")
      if let source = CGImageSourceCreateWithURL(cached as CFURL, nil),
         let image = CGImageSourceCreateImageAtIndex(
           source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
      {
        return .image(image)
      }
      let image = try scaled(request.file, original, maxPixel: maxPixel, cancel)
      store(image, at: cached)
      return .image(image)
    }
  }

  /// From the reduced copy if it can serve, else from the original.
  private func scaled(_ file: FolderFile, _ original: FolderFile.Resolved, maxPixel: Int,
                      _ cancel: CancelFlag) throws -> CGImage
  {
    if maxPixel <= FrameImageLoader.previewMaxPixel {
      for copy in file.reducedCopies {
        try cancel.check()
        // a missing, unreadable or linked-away copy is passed over, never opened
        guard let reduced = try? copy.resolved() else { continue }
        do {
          return try decode(reduced.url, copy.path, maxPixel: maxPixel, cancel)
        } catch is FrameImageError {
          continue
        }
      }
    }
    return try decode(original.url, file.path, maxPixel: maxPixel, cancel)
  }

  private func header(_ url: URL, _ path: String) throws -> (source: CGImageSource, size: PixelSize) {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let type = CGImageSourceGetType(source), Self.types.contains(type as String),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int,
          width > 0, height > 0, width <= Self.maxPixels / height
    else { throw FrameImageError.notDecodable(path) }
    return (source, PixelSize(width: width, height: height))
  }

  private func decode(_ url: URL, _ path: String, maxPixel: Int?, _ cancel: CancelFlag) throws -> CGImage {
    let source = try header(url, path).source
    willDecode()
    try cancel.check()
    count.withLock { $0 += 1 }
    var options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
    let image: CGImage?
    if let maxPixel {
      options[kCGImageSourceCreateThumbnailFromImageAlways] = true
      options[kCGImageSourceThumbnailMaxPixelSize] = maxPixel
      image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    } else {
      image = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    }
    // a truncated file still yields an image
    guard let image, CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    else { throw FrameImageError.notDecodable(path) }
    return image
  }

  /// A thumbnail that cannot be kept is only decoded again next time.
  private func store(_ image: CGImage, at url: URL) {
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
    else { return }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { return }
    try? FileManager.default.createDirectory(at: thumbnailFolder, withIntermediateDirectories: true)
    try? (data as Data).write(to: url, options: .atomic)
  }
}
