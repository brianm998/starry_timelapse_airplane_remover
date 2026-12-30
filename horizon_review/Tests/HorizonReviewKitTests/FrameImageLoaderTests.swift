// SPDX-License-Identifier: GPL-3.0-or-later

import UniformTypeIdentifiers
import XCTest
@testable import HorizonReviewKit

final class FrameImageLoaderTests: XCTestCase {
  private var root = URL(filePath: "/")

  override func setUpWithError() throws {
    root = try ImageFixtures.folder(self)
  }

  private var sample: URL { root.appending(path: "sample") }

  private func file(_ path: String) -> FolderFile { FolderFile(folder: sample, path: path) }

  private func loader(byteLimit: Int = FrameImageLoader.defaultByteLimit,
                      willDecode: @escaping @Sendable () -> Void = {}) -> FrameImageLoader
  {
    FrameImageLoader(byteLimit: byteLimit, thumbnailFolder: root.appending(path: "thumbnails"),
                     willDecode: willDecode)
  }

  @discardableResult
  private func write(_ path: String, width: Int = 40, height: Int = 24, bits: Int = 8,
                     color: [Int] = [200, 100, 50], type: UTType = .png) throws -> FolderFile
  {
    let image = try ImageFixtures.image(width: width, height: height, bits: bits, channels: 3) { _, _ in color }
    try ImageFixtures.write(image, to: sample.appending(path: path), type: type)
    return file(path)
  }

  private func assertFails(_ expected: FrameImageError, file: StaticString = #filePath, line: UInt = #line,
                           _ work: () async throws -> Void) async
  {
    do {
      try await work()
      XCTFail("no error", file: file, line: line)
    } catch {
      XCTAssertEqual(error as? FrameImageError, expected, file: file, line: line)
    }
  }

  func testFormatsDecodeToTheirSizeAndValues() async throws {
    let cases: [(String, UTType, Int, [Int], Int)] = [
      ("frames/a.jpg", .jpeg, 8, [200, 100, 50], 3 * 257),
      ("frames/b.png", .png, 8, [200, 100, 50], 0),
      ("frames/c.tif", .tiff, 16, [50_001, 1_234, 7], 0),
    ]
    let loader = loader()
    for (path, type, bits, color, tolerance) in cases {
      let frame = try write(path, width: 64, height: 32, bits: bits, color: color, type: type)
      let image = try await loader.full(frame)
      XCTAssertEqual([image.width, image.height, image.bitsPerComponent], [64, 32, bits], path)
      let size = try await loader.size(of: frame)
      XCTAssertEqual(size, PixelSize(width: 64, height: 32), path)
      let expected = color.map { bits == 8 ? $0 * 257 : $0 }
      for (got, want) in zip(try ImageFixtures.rgb(image, x: 10, y: 10), expected) {
        XCTAssertLessThanOrEqual(abs(got - want), tolerance, "\(path): \(got) for \(want)")
      }
    }
  }

  func testPreviewAndThumbnailAreScaledAndPreferTheReducedCopy() async throws {
    let frame = try write("frames/a.tif", width: 800, height: 400, color: [10, 10, 10], type: .tiff)
    let loader = loader()
    var preview = try await loader.preview(frame, maxPixel: 200)
    XCTAssertEqual([preview.width, preview.height], [200, 100])
    XCTAssertEqual(try ImageFixtures.rgb(preview, x: 5, y: 5)[0], 10 * 257)

    // paired by stem, whatever the extension; a different colour shows which was read
    try write("frames-reduced/a.png", width: 400, height: 200, color: [90, 90, 90])
    let fresh = self.loader()
    preview = try await fresh.preview(frame, maxPixel: 200)
    XCTAssertEqual(try ImageFixtures.rgb(preview, x: 5, y: 5)[0], 90 * 257)
    let thumbnail = try await fresh.thumbnail(frame, maxPixel: 100)
    XCTAssertEqual([thumbnail.width, thumbnail.height], [100, 50])
    XCTAssertEqual(try ImageFixtures.rgb(thumbnail, x: 5, y: 5)[0], 90 * 257)
    let full = try await fresh.full(frame)
    XCTAssertEqual(full.width, 800)
  }

  func testThumbnailsAreKeptOnDiskUntilTheFrameChanges() async throws {
    let frame = try write("frames/a.png", width: 200, height: 100)
    _ = try await loader().thumbnail(frame, maxPixel: 50)

    let second = loader()
    _ = try await second.thumbnail(frame, maxPixel: 50)
    var decodes = await second.decodeCount
    XCTAssertEqual(decodes, 0)

    try write("frames/a.png", width: 300, height: 100, color: [1, 2, 3])
    let changed = try await second.thumbnail(frame, maxPixel: 60)
    XCTAssertEqual(changed.width, 60)
    decodes = await second.decodeCount
    XCTAssertEqual(decodes, 1)
  }

  func testCacheStaysUnderItsLimit() async throws {
    let frames = try (0..<4).map { try write("frames/\($0).png", width: 100, height: 100) }
    // room for two decoded 100x100 images of four bytes a pixel
    let loader = loader(byteLimit: 100_000)
    for frame in frames {
      _ = try await loader.full(frame)
      let bytes = await loader.cachedBytes
      XCTAssertLessThanOrEqual(bytes, 100_000)
      XCTAssertGreaterThan(bytes, 0)
    }
    _ = try await loader.full(frames[3])
    var decodes = await loader.decodeCount
    XCTAssertEqual(decodes, 4, "the newest is still cached")
    _ = try await loader.full(frames[0])
    decodes = await loader.decodeCount
    XCTAssertEqual(decodes, 5, "the oldest was dropped")

    let tiny = self.loader(byteLimit: 10)
    _ = try await tiny.full(frames[0])
    let bytes = await tiny.cachedBytes
    XCTAssertEqual(bytes, 0)
  }

  func testTwoSimultaneousRequestsDecodeOnce() async throws {
    let frame = try write("frames/a.png")
    let gate = DispatchSemaphore(value: 0)
    let loader = loader(willDecode: { gate.wait() })
    async let first = loader.full(frame)
    async let second = loader.full(frame)
    try await waitForWaiters(2, loader)
    // more signals than one decode needs, so that a second decode would not hang the test
    gate.signal()
    gate.signal()
    let images = try await [first, second]
    XCTAssertTrue(images[0] === images[1])
    let decodes = await loader.decodeCount
    XCTAssertEqual(decodes, 1)
  }

  func testCancellingOneCallerLeavesTheOthersAndCancellingAllSkipsTheDecode() async throws {
    let frame = try write("frames/a.png")
    let gate = DispatchSemaphore(value: 0)
    let loader = loader(willDecode: { gate.wait() })

    let stays = Task { try await loader.full(frame) }
    let leaves = Task { try await loader.full(frame) }
    try await waitForWaiters(2, loader)
    leaves.cancel()
    await assertCancelled(leaves)
    gate.signal()
    let image = try await stays.value
    XCTAssertEqual(image.width, 40)

    let other = try write("frames/b.png")
    let only = Task { try await loader.full(other) }
    try await waitForWaiters(1, loader)
    only.cancel()
    await assertCancelled(only)
    gate.signal()
    let decodes = await loader.decodeCount
    XCTAssertEqual(decodes, 1)
  }

  func testPathsAndLinksLeadingOutsideAreRefused() async throws {
    try write("frames/a.png")
    let outside = root.appending(path: "outside.png")
    try FileManager.default.copyItem(at: sample.appending(path: "frames/a.png"), to: outside)
    let fm = FileManager.default
    try fm.createSymbolicLink(at: sample.appending(path: "frames/link.png"), withDestinationURL: outside)
    try fm.createSymbolicLink(at: sample.appending(path: "away"), withDestinationURL: root)
    try fm.createSymbolicLink(at: sample.appending(path: "frames/inside.png"),
                              withDestinationURL: sample.appending(path: "frames/a.png"))
    let loader = loader()

    for path in ["frames/link.png", "away/outside.png", "../outside.png", "frames/../../outside.png",
                 outside.path]
    {
      await assertFails(.outsideFolder(path)) { _ = try await loader.full(self.file(path)) }
      await assertFails(.outsideFolder(path)) { _ = try await loader.thumbnail(self.file(path)) }
      await assertFails(.outsideFolder(path)) { _ = try await loader.mask(self.file(path)) }
    }
    // a whole folder that is a link
    let linked = root.appending(path: "linked")
    try fm.createSymbolicLink(at: linked, withDestinationURL: sample)
    await assertFails(.outsideFolder("frames/a.png")) {
      _ = try await loader.full(FolderFile(folder: linked, path: "frames/a.png"))
    }
    var decodes = await loader.decodeCount
    XCTAssertEqual(decodes, 0)

    _ = try await loader.full(file("frames/inside.png"))

    // a reduced copy that leads outside is passed over
    try write("frames/b.png", color: [7, 7, 7])
    try fm.createDirectory(at: sample.appending(path: "frames-reduced"), withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: sample.appending(path: "frames-reduced/b.png"), withDestinationURL: outside)
    let preview = try await loader.preview(file("frames/b.png"))
    XCTAssertEqual(try ImageFixtures.rgb(preview, x: 1, y: 1)[0], 7 * 257)
    decodes = await loader.decodeCount
    XCTAssertEqual(decodes, 2)
  }

  func testMissingAndBrokenFilesGiveReasons() async throws {
    try write("frames/a.png")
    try Data("not an image".utf8).write(to: sample.appending(path: "frames/bad.jpg"))
    let whole = try Data(contentsOf: sample.appending(path: "frames/a.png"))
    try whole.prefix(whole.count / 2).write(to: sample.appending(path: "frames/cut.png"))
    let loader = loader()
    await assertFails(.missing("frames/none.png")) { _ = try await loader.full(self.file("frames/none.png")) }
    await assertFails(.notDecodable("frames/bad.jpg")) { _ = try await loader.full(self.file("frames/bad.jpg")) }
    await assertFails(.notDecodable("frames/cut.png")) { _ = try await loader.full(self.file("frames/cut.png")) }
    await assertFails(.notDecodable("frames")) { _ = try await loader.preview(self.file("frames")) }
    XCTAssertEqual(FrameImageError.missing("x.png").localizedDescription, "x.png is missing.")
  }

  private func assertCancelled(_ task: Task<CGImage, any Error>) async {
    do {
      _ = try await task.value
      XCTFail("not cancelled")
    } catch {
      XCTAssertTrue(error is CancellationError, "\(error)")
    }
  }

  private func waitForWaiters(_ count: Int, _ loader: FrameImageLoader) async throws {
    for _ in 0..<1000 {
      if await loader.waiterCount == count { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTFail("never had \(count) waiting")
  }
}
