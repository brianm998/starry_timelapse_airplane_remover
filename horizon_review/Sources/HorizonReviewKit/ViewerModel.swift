// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import Observation

/// One frame to look at, with its mask. A stationary submission gives every frame the same mask.
public struct ViewerItem: Identifiable, Hashable, Sendable {
  public let id: String
  public let name: String
  public let frame: FolderFile
  public let mask: FolderFile?
  /// What star's detector showed the user before corrections.
  public let firstMask: FolderFile?
  /// What the user painted, white where painted.
  public let band: FolderFile?
  /// Goes up when a mask file was rewritten, so that the item differs and is loaded again.
  public let revision: Int

  public init(id: String, name: String, frame: FolderFile, mask: FolderFile?,
              firstMask: FolderFile? = nil, band: FolderFile? = nil, revision: Int = 0)
  {
    self.id = id
    self.name = name
    self.frame = frame
    self.mask = mask
    self.firstMask = firstMask
    self.band = band
    self.revision = revision
  }
}

/// Where the viewer's pictures come from: `FrameImageLoader`, or a fake in tests.
public protocol ViewerImageSource: Sendable {
  func frameSize(_ file: FolderFile) async throws -> PixelSize
  func framePreview(_ file: FolderFile) async throws -> CGImage
  func frameFull(_ file: FolderFile) async throws -> CGImage
  func frameThumbnail(_ file: FolderFile) async throws -> CGImage
  func frameMask(_ file: FolderFile) async throws -> MaskImage
}

extension FrameImageLoader: ViewerImageSource {
  public func frameSize(_ file: FolderFile) async throws -> PixelSize { try await size(of: file) }
  public func framePreview(_ file: FolderFile) async throws -> CGImage { try await preview(file) }
  public func frameFull(_ file: FolderFile) async throws -> CGImage { try await full(file) }
  public func frameThumbnail(_ file: FolderFile) async throws -> CGImage { try await thumbnail(file) }
  public func frameMask(_ file: FolderFile) async throws -> MaskImage { try await mask(file) }
}

/// How the mask is drawn over the frame.
public enum OverlayMode: String, CaseIterable, Identifiable, Sendable {
  case off, outline, tint

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .off: "Off"
    case .outline: "Outline"
    case .tint: "Tint sky"
    }
  }

  var next: OverlayMode {
    let all = Self.allCases
    return all[(all.firstIndex(of: self)! + 1) % all.count]
  }
}

/// The two overlays that only some items have.
public enum ExtraOverlay: String, CaseIterable, Identifiable, Sendable {
  case firstMask, band

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .firstMask: "Star's first mask"
    case .band: "Painted band"
    }
  }
}

/// An sRGB colour, components 0...1.
public struct ViewerColor: Equatable, Sendable {
  public var red: Double
  public var green: Double
  public var blue: Double

  public init(red: Double, green: Double, blue: Double) {
    self.red = red
    self.green = green
    self.blue = blue
  }

  func cgColor(alpha: Double = 1) -> CGColor {
    CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
  }
}

/// A mask made ready to draw: its pixels as a grey image and its edge, both in the mask's own pixels.
struct MaskLayer: @unchecked Sendable {
  let width: Int
  let height: Int
  let gray: CGImage
  let edge: CGPath

  /// Takes a while on a full-size mask: not on the main thread.
  init?(_ mask: MaskImage) {
    let bytes = Data(mask.pixels.map { $0 == 0 ? 0 : 255 })
    guard let provider = CGDataProvider(data: bytes as CFData),
          let gray = CGImage(width: mask.width, height: mask.height, bitsPerComponent: 8, bitsPerPixel: 8,
                             bytesPerRow: mask.width, space: CGColorSpaceCreateDeviceGray(),
                             bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                             provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { return nil }
    width = mask.width
    height = mask.height
    self.gray = gray
    edge = mask.edgePath(in: CGSize(width: mask.width, height: mask.height))
  }
}

/// The state of one `HorizonViewer`. Every picture is loaded off the main thread, and one that arrives for
/// a frame already left is dropped.
@MainActor @Observable
public final class ViewerModel {
  public static let exposureRange = -2.0...6.0

  private enum Layer: CaseIterable {
    case mask, firstMask, band

    var title: String {
      switch self {
      case .mask: "mask"
      case .firstMask: "first mask"
      case .band: "painted band"
      }
    }

    func file(of item: ViewerItem) -> FolderFile? {
      switch self {
      case .mask: item.mask
      case .firstMask: item.firstMask
      case .band: item.band
      }
    }
  }

  private struct Levelled: Equatable {
    let generation: Int
    let auto: Bool
    let exposure: Double
    let hasFull: Bool
  }

  public private(set) var items: [ViewerItem] = []
  public private(set) var selectedID: String?
  public private(set) var transform = ViewportTransform()
  /// Screen pixels per view point.
  public private(set) var displayScale: CGFloat = 1
  /// The selected frame's stored size.
  public private(set) var frameSize: PixelSize?
  /// Why the frame cannot be shown.
  public private(set) var failure: String?

  public var overlay: OverlayMode = .outline
  public var color = ViewerColor(red: 1, green: 0.2, blue: 0.2)
  public var opacity = 0.8
  public var firstMaskColor = ViewerColor(red: 0.2, green: 0.8, blue: 1)
  public var bandColor = ViewerColor(red: 1, green: 0.85, blue: 0)
  public var showsFirstMask = true
  public var showsBand = true
  public var autoLevels = false { didSet { relevel() } }
  /// In stops, on top of the levels.
  public var exposure = 0.0 { didSet { relevel() } }

  /// Painting on the mask rather than panning.
  var isEditing = false
  var editContext: MaskEditContext?
  var tool = MaskTool.ground
  /// The brush's diameter in view points.
  var brushSize: CGFloat = 30
  /// The mask as loaded, which an edit starts from.
  private(set) var maskImage: MaskImage?
  @ObservationIgnored var gesture: EditGesture?

  private var shownPreview: CGImage?
  private var shownFull: CGImage?
  private var layers: [Layer: MaskLayer] = [:]
  private var layerFailures: [Layer: String] = [:]
  /// Why the preview is still shown where the full image should be.
  private var fullFailure: String?

  @ObservationIgnored private let source: any ViewerImageSource
  @ObservationIgnored private var rawPreview: CGImage?
  @ObservationIgnored private var rawFull: CGImage?
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var loadTask: Task<Void, Never>?
  @ObservationIgnored private var fullTask: Task<Void, Never>?
  @ObservationIgnored private var levelTask: Task<Void, Never>?
  @ObservationIgnored private var preloads: [FolderFile: Task<Void, Never>] = [:]
  @ObservationIgnored private var levelled: Levelled?
  /// Every task still running, so that tests can wait for them.
  @ObservationIgnored private var running: [UUID: Task<Void, Never>] = [:]

  public init(source: any ViewerImageSource) {
    self.source = source
  }

  public var selectedItem: ViewerItem? { items.first { $0.id == selectedID } }

  /// The frame as it is to be drawn: the full image once there is one, else the preview.
  public var picture: CGImage? { shownFull ?? shownPreview }

  public var isLoading: Bool { selectedItem != nil && picture == nil && failure == nil }

  /// The overlays the selected item has, for the controls and the legend.
  public var extraOverlays: [ExtraOverlay] {
    guard let item = selectedItem else { return [] }
    return (item.firstMask == nil ? [] : [.firstMask]) + (item.band == nil ? [] : [.band])
  }

  public var warnings: [String] {
    let full = fullFailure.map { "This is only the preview, the full image did not load: \($0)" }
    return (full.map { [$0] } ?? []) + Layer.allCases.compactMap { layer in
      if let failure = layerFailures[layer] { return failure }
      guard let mask = layers[layer], let frame = frameSize,
            mask.width != frame.width || mask.height != frame.height
      else { return nil }
      return "The \(layer.title) is \(mask.width)×\(mask.height) but the frame is \(frame.width)×\(frame.height)."
    }
  }

  var canvasScene: CanvasScene {
    // the revision, so that the canvas draws again after an edit
    _ = editContext?.store.revision
    return CanvasScene(picture: picture,
                transform: transform,
                mode: overlay,
                color: color,
                opacity: opacity,
                mask: layers[.mask],
                firstMask: showsFirstMask ? layers[.firstMask] : nil,
                firstMaskColor: firstMaskColor,
                band: showsBand ? layers[.band] : nil,
                bandColor: bandColor,
                edit: currentEdit?.layer)
  }

  // MARK: selection

  /// The list to step through, and which of it to show (the first, when `selection` is not in it).
  public func show(_ items: [ViewerItem], selection: String?) {
    let previous = selectedItem
    finishGesture()
    self.items = items
    let item = items.first { $0.id == selection } ?? items.first
    selectedID = item?.id
    if item != previous { load(item) }
  }

  public func select(_ id: String) {
    guard id != selectedID, let item = items.first(where: { $0.id == id }) else { return }
    finishGesture()
    selectedID = id
    load(item)
  }

  /// Left and right: stops at the ends.
  public func step(_ offset: Int) {
    guard let index = items.firstIndex(where: { $0.id == selectedID }) else { return }
    let next = min(max(index + offset, 0), items.count - 1)
    select(items[next].id)
  }

  public func cycleOverlay() {
    overlay = overlay.next
  }

  // MARK: zoom

  /// The scale at which one image pixel is one screen pixel.
  public var actualSizeScale: CGFloat { 1 / displayScale }

  public func resize(viewSize: CGSize, displayScale: CGFloat) {
    self.displayScale = max(displayScale, 1)
    transform.resize(viewSize: viewSize)
    loadFullIfNeeded()
  }

  public func fit() {
    transform.fit()
    loadFullIfNeeded()
  }

  public func showActualSize() {
    transform.zoom(to: actualSizeScale, actualSize: actualSizeScale)
    loadFullIfNeeded()
  }

  public func zoom(by factor: CGFloat, anchor: CGPoint?) {
    transform.zoom(by: factor, anchor: anchor, actualSize: actualSizeScale)
    loadFullIfNeeded()
  }

  public func pan(by delta: CGSize) {
    transform.pan(by: delta)
  }

  // MARK: loading

  private func load(_ item: ViewerItem?) {
    generation += 1
    loadTask?.cancel()
    fullTask?.cancel()
    fullTask = nil
    rawPreview = nil
    rawFull = nil
    shownPreview = nil
    shownFull = nil
    frameSize = nil
    failure = nil
    layers = [:]
    maskImage = nil
    editContext?.store.releaseUntouched()
    layerFailures = [:]
    fullFailure = nil
    guard let item else { return }

    // a preload of a frame that is no longer near is abandoned
    let near = Set(neighbours.map(\.frame) + [item.frame])
    for (file, task) in preloads where !near.contains(file) {
      task.cancel()
      preloads[file] = nil
    }

    let generation = generation
    loadTask = track { [weak self] in
      guard let self else { return }
      async let masks: Void = self.loadLayers(item, generation)
      await self.loadFrame(item, generation)
      await masks
    }
  }

  private func loadFrame(_ item: ViewerItem, _ wanted: Int) async {
    do {
      let size = try await source.frameSize(item.frame)
      let preview = try await source.framePreview(item.frame)
      guard wanted == generation else { return }
      frameSize = size
      transform.show(imageSize: CGSize(width: size.width, height: size.height))
      attachEdit()
      rawPreview = preview
      relevel()
      loadFullIfNeeded()
      preloadNeighbours()
    } catch is CancellationError {
    } catch {
      guard wanted == generation else { return }
      failure = Self.reason(error)
    }
  }

  private func loadLayers(_ item: ViewerItem, _ wanted: Int) async {
    await withTaskGroup(of: Void.self) { group in
      for layer in Layer.allCases {
        guard let file = layer.file(of: item) else { continue }
        group.addTask { await self.loadLayer(layer, file, wanted) }
      }
    }
  }

  private func loadLayer(_ layer: Layer, _ file: FolderFile, _ wanted: Int) async {
    do {
      let mask = try await source.frameMask(file)
      let prepared = await Task.detached { MaskLayer(mask) }.value
      guard wanted == generation else { return }
      if let prepared {
        layers[layer] = prepared
        if layer == .mask {
          maskImage = mask
          attachEdit()
        }
      } else {
        layerFailures[layer] = "The \(layer.title) cannot be drawn."
      }
    } catch is CancellationError {
    } catch {
      guard wanted == generation else { return }
      layerFailures[layer] = Self.reason(error)
    }
  }

  /// The full image replaces the preview once the screen has more pixels for it than the preview does.
  /// A load that failed is tried again after zooming back out and in, not on every event of one gesture.
  private func loadFullIfNeeded() {
    guard rawFull == nil, let item = selectedItem, let size = frameSize,
          let preview = rawPreview, preview.width < size.width
    else { return }
    guard transform.scale * displayScale > CGFloat(preview.width) / CGFloat(size.width) * 1.001 else {
      if fullFailure != nil { fullTask = nil }
      return
    }
    guard fullTask == nil else { return }
    let wanted = generation
    fullTask = track { [weak self, source] in
      do {
        let full = try await source.frameFull(item.frame)
        guard let self, wanted == self.generation else { return }
        self.fullFailure = nil
        self.rawFull = full
        self.relevel()
      } catch is CancellationError {
      } catch {
        // the preview stays, and says so
        guard let self, wanted == self.generation else { return }
        self.fullFailure = Self.reason(error)
      }
    }
  }

  private var neighbours: [ViewerItem] {
    guard let index = items.firstIndex(where: { $0.id == selectedID }) else { return [] }
    return [index + 1, index - 1].filter(items.indices.contains).map { items[$0] }
  }

  private func preloadNeighbours() {
    for file in neighbours.map(\.frame) where preloads[file] == nil {
      preloads[file] = track { [weak self, source] in
        _ = try? await source.framePreview(file)
        // the loader's cache holds it from here
        if !Task.isCancelled { self?.preloads[file] = nil }
      }
    }
  }

  // MARK: levels

  private var wantedLevels: Levelled {
    Levelled(generation: generation, auto: autoLevels, exposure: exposure, hasFull: rawFull != nil)
  }

  /// One pass at a time, repeated while what is wanted has changed: a slider asks faster than a full
  /// frame can be brightened.
  private func relevel() {
    guard let preview = rawPreview else { return }
    if !autoLevels, exposure == 0 {
      shownPreview = preview
      shownFull = rawFull
      levelled = wantedLevels
      return
    }
    guard levelTask == nil else { return }
    levelTask = track { [weak self] in
      while let self, let preview = self.rawPreview, self.levelled != self.wantedLevels {
        let wanted = self.wantedLevels
        let full = self.rawFull
        let result = await Task.detached {
          let base = wanted.auto ? Levels.auto(for: preview) : .off
          let levels = base.exposed(by: wanted.exposure)
          return (levels.apply(to: preview) ?? preview, full.map { levels.apply(to: $0) ?? $0 })
        }.value
        // shown even if the slider has moved on, but never for another frame
        if wanted.generation == self.generation, self.autoLevels || self.exposure != 0 {
          self.shownPreview = result.0
          self.shownFull = result.1
          self.levelled = wanted
        }
      }
      self?.levelTask = nil
    }
  }

  // MARK: tasks

  private func track(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
    let id = UUID()
    let task = Task {
      await work()
      running[id] = nil
    }
    running[id] = task
    return task
  }

  /// Returns when nothing is being loaded or computed.
  func idle() async {
    while let task = running.values.first {
      await task.value
    }
  }

  private static func reason(_ error: any Error) -> String {
    (error as? FrameImageError)?.reason ?? error.localizedDescription
  }
}
