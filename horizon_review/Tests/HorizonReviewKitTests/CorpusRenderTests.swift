// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import XCTest
@testable import HorizonReviewKit

/// The Corpus section drawn into a bitmap, in a window that is never ordered in.
@MainActor
final class CorpusRenderTests: XCTestCase {
  /// Counts which frames' and masks' thumbnails were asked for.
  private final class CountingImages: ViewerImageSource, @unchecked Sendable {
    private let lock = NSLock()
    private var asked: Set<FolderFile> = []
    let picture: CGImage

    init(picture: CGImage) { self.picture = picture }

    var files: Set<FolderFile> { lock.withLock { asked } }

    func frameThumbnail(_ file: FolderFile) async throws -> CGImage {
      lock.withLock { _ = asked.insert(file) }
      return picture
    }

    func frameSize(_ file: FolderFile) async throws -> PixelSize {
      PixelSize(width: picture.width, height: picture.height)
    }
    func framePreview(_ file: FolderFile) async throws -> CGImage { picture }
    func frameFull(_ file: FolderFile) async throws -> CGImage { picture }
    func frameMask(_ file: FolderFile) async throws -> MaskImage {
      throw FrameImageError.missing(file.path)
    }
  }

  private func browser(_ entries: [[String: Any]], layout: CorpusLayout) async throws -> (CorpusBrowser, CountingImages) {
    let review = FakeReview()
    review.answer(entries)
    let cache = try ImageFixtures.folder(self).appending(path: "listing.json")
    let store = CorpusStore(runner: review, folders: { ("/nas", "/star") }, cacheFile: cache)
    await store.refresh()
    let images = CountingImages(picture: try ImageFixtures.image(width: 30, height: 20, bits: 8, channels: 1) { _, y in
      [y < 10 ? 255 : 0]
    })
    let defaults = try XCTUnwrap(UserDefaults(suiteName: "horizon-review-corpus-\(UUID().uuidString)"))
    let browser = CorpusBrowser(store: store, images: images, defaults: defaults)
    browser.layout = layout
    return (browser, images)
  }

  private func render(_ browser: CorpusBrowser, name: String) async throws -> Data {
    let host = NSHostingView(rootView: CorpusView(browser: browser).frame(width: 1000, height: 600)
      .background(Color.white)
      .environment(\.colorScheme, .light))
    host.appearance = NSAppearance(named: .aqua)
    host.frame = NSRect(x: 0, y: 0, width: 1000, height: 600)
    let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = host
    for _ in 0..<25 {
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(20))
    }
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    XCTAssertFalse(window.isVisible)
    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    if let folder = ProcessInfo.processInfo.environment["HORIZON_REVIEW_RENDERS"] {
      try png.write(to: URL(filePath: folder).appending(path: "\(name).png"))
    }
    return png
  }

  func testGridAndTableRenderWithNineteenAndWithNone() async throws {
    var pictures: Set<Data> = []
    for layout in CorpusLayout.allCases {
      let (browser, _) = try await browser(CorpusFixtures.many(19), layout: layout)
      XCTAssertEqual(browser.results.count, 19)
      let full = try await render(browser, name: "corpus-\(layout.rawValue)-19")
      browser.filter.search = "matches nothing"
      XCTAssertEqual(browser.results.count, 0)
      let empty = try await render(browser, name: "corpus-\(layout.rawValue)-0")
      XCTAssertNotEqual(full, empty)
      pictures.insert(full)
    }
    XCTAssertEqual(pictures.count, 2, "grid and table should differ")
  }

  func testASampleCanBeSelectedByItsSampleID() async throws {
    let (browser, _) = try await browser(CorpusFixtures.many(2), layout: .grid)
    let sample = browser.results[1]
    XCTAssertNotEqual(sample.id, sample.sampleID)
    browser.selection = sample.sampleID
    XCTAssertEqual(browser.selectedSample, sample)
  }

  func testASelectedSampleRenders() async throws {
    let (browser, _) = try await browser(CorpusFixtures.many(2), layout: .grid)
    let list = try await render(browser, name: "corpus-list")
    browser.selection = browser.results[0].id
    let detail = try await render(browser, name: "corpus-detail")
    XCTAssertNotEqual(list, detail)
  }

  func testAThousandSamplesAskForVisibleThumbnailsOnly() async throws {
    let (browser, images) = try await browser(CorpusFixtures.many(1000), layout: .grid)
    _ = try await render(browser, name: "corpus-1000")
    let asked = images.files
    XCTAssertGreaterThan(asked.count, 0)
    // a frame and a mask to a cell, and 1000×600 points holds only a few rows of them
    XCTAssertLessThan(asked.count, 100)
    XCTAssertTrue(asked.contains { $0.folder.lastPathComponent == "sample-0000" })
    XCTAssertFalse(asked.contains { $0.folder.lastPathComponent == "sample-0999" })
  }
}
