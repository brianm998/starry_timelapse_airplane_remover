// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// A frame with its mask, large, with a strip of the others to step through. It knows nothing about
/// submissions or corpus samples: give it the items and the selected one's id.
public struct HorizonViewer: View {
  let items: [ViewerItem]
  @Binding var selection: String?
  let source: any ViewerImageSource
  private var editing: MaskEditContext?
  /// What the strip says about an item, by its id.
  var marks: [String: [FrameMark]] = [:]
  @State private var model: ViewerModel
  @Environment(\.displayScale) private var displayScale

  public init(items: [ViewerItem], selection: Binding<String?>, source: any ViewerImageSource,
              marks: [String: [FrameMark]] = [:])
  {
    self.init(items: items, selection: selection, source: source, model: ViewerModel(source: source))
    self.marks = marks
  }

  init(items: [ViewerItem], selection: Binding<String?>, source: any ViewerImageSource, model: ViewerModel) {
    self.items = items
    _selection = selection
    self.source = source
    _model = State(initialValue: model)
  }

  /// The same viewer, able to edit the masks. Without this it is read only.
  func maskEditing(_ context: MaskEditContext?) -> HorizonViewer {
    var viewer = self
    viewer.editing = context
    return viewer
  }

  public var body: some View {
    VStack(spacing: 0) {
      ViewerControls(model: model)
      if model.canOfferEditing { MaskEditControls(model: model) }
      if let editing, editing.save != nil { MaskSaveBar(model: model, context: editing) }
      ForEach(model.warnings, id: \.self) { warning in
        Label(warning, systemImage: "exclamationmark.triangle")
          .foregroundStyle(.orange)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal)
      }
      ZStack {
        ViewerCanvas(model: model, scene: model.canvasScene)
          .onGeometryChange(for: CGSize.self) { $0.size } action: {
            model.resize(viewSize: $0, displayScale: displayScale)
          }
          .onChange(of: displayScale) {
            model.resize(viewSize: model.transform.viewSize, displayScale: displayScale)
          }
        ViewerStateView(model: model)
      }
      ThumbnailStrip(model: model, source: source, marks: marks)
    }
    .onChange(of: editing?.refusal, initial: true) { model.setEditContext(editing) }
    .onChange(of: items, initial: true) { model.show(items, selection: selection) }
    .onChange(of: selection) { if let selection { model.select(selection) } }
    .onChange(of: model.selectedID) { if selection != model.selectedID { selection = model.selectedID } }
  }
}

/// What is said over the canvas while there is no picture.
struct ViewerStateView: View {
  let model: ViewerModel

  var body: some View {
    if let failure = model.failure {
      ContentUnavailableView("Frame not shown", systemImage: "photo.badge.exclamationmark",
                             description: Text(failure))
        .environment(\.colorScheme, .dark)
    } else if model.isLoading {
      ProgressView("Loading…")
        .environment(\.colorScheme, .dark)
    } else if model.selectedItem == nil {
      ContentUnavailableView("No frames", systemImage: "photo")
        .environment(\.colorScheme, .dark)
    }
  }
}

struct ViewerControls: View {
  @Bindable var model: ViewerModel

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Button("Fit") { model.fit() }
        Button("100%") { model.showActualSize() }
        Picker("Overlay", selection: $model.overlay) {
          ForEach(OverlayMode.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .fixedSize()
        ColorPicker("Overlay colour", selection: color(\.color), supportsOpacity: false)
          .labelsHidden()
        Slider(value: $model.opacity, in: 0.1...1) { Text("Opacity") }
          .frame(maxWidth: 160)
        Spacer()
      }
      HStack {
        Picker("Levels", selection: $model.autoLevels) {
          Text("Off").tag(false)
          Text("Auto").tag(true)
        }
        .pickerStyle(.segmented)
        .fixedSize()
        .onChange(of: model.autoLevels) { if !model.autoLevels { model.exposure = 0 } }
        Slider(value: $model.exposure, in: ViewerModel.exposureRange) { Text("Exposure") }
          .frame(maxWidth: 220)
        // the legend, for the overlays this item has
        ForEach(model.extraOverlays) { extra in
          Toggle(extra.title, isOn: extra == .firstMask ? $model.showsFirstMask : $model.showsBand)
          ColorPicker(extra.title, selection: color(extra == .firstMask ? \.firstMaskColor : \.bandColor),
                      supportsOpacity: false)
            .labelsHidden()
        }
        Spacer()
      }
    }
    .padding(8)
  }

  private func color(_ path: ReferenceWritableKeyPath<ViewerModel, ViewerColor>) -> Binding<CGColor> {
    Binding(get: { model[keyPath: path].cgColor() },
            set: { new in
              guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                    let srgb = new.converted(to: space, intent: .defaultIntent, options: nil),
                    let parts = srgb.components, parts.count >= 3
              else { return }
              model[keyPath: path] = ViewerColor(red: parts[0], green: parts[1], blue: parts[2])
            })
  }
}

/// "Edit mask", and once editing, the tools.
struct MaskEditControls: View {
  @Bindable var model: ViewerModel

  var body: some View {
    HStack {
      if model.isEditing {
        Picker("Tool", selection: $model.tool) {
          ForEach(MaskTool.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .fixedSize()
        Slider(value: $model.brushSize, in: ViewerModel.brushSizes) { Text("Size") }
          .frame(maxWidth: 160)
          .disabled(model.tool == .line)
        let edit = model.currentEdit?.model
        Button("Undo") { model.undo() }
          .keyboardShortcut("z", modifiers: .command)
          .disabled(edit?.canUndo != true)
        Button("Redo") { model.redo() }
          .keyboardShortcut("z", modifiers: [.command, .shift])
          .disabled(edit?.canRedo != true)
        Button("Revert to saved") { model.revert() }
          .disabled(edit?.isModified != true)
        Button("Done") { model.endEditing() }
      } else {
        Button("Edit mask") { model.beginEditing() }
          .disabled(model.editBlocked != nil)
        if let reason = model.editBlocked {
          Text(verbatim: reason).foregroundStyle(.secondary)
        }
      }
      Spacer()
    }
    .padding(.horizontal, 8)
    .padding(.bottom, 8)
  }
}

/// Something the thumbnail strip says about a frame.
public enum FrameMark: String, Sendable {
  case approximate = "≈ approximate"
  case changed = "changed"
}

struct ThumbnailStrip: View {
  let model: ViewerModel
  let source: any ViewerImageSource
  var marks: [String: [FrameMark]] = [:]

  var body: some View {
    ScrollViewReader { scroll in
      ScrollView(.horizontal) {
        LazyHStack(spacing: 6) {
          ForEach(model.items) { item in
            ThumbnailView(item: item, source: source, isSelected: item.id == model.selectedID,
                          isEdited: model.editContext.map { context in
                            item.mask.map { context.store.isEdited(context.submission, $0.path) } ?? false
                          } ?? false,
                          marks: marks[item.id] ?? [])
              .onTapGesture { model.select(item.id) }
              .id(item.id)
          }
        }
        .padding(6)
      }
      .frame(height: 112)
      .onChange(of: model.selectedID) { if let id = model.selectedID { scroll.scrollTo(id) } }
    }
  }
}

struct ThumbnailView: View {
  let item: ViewerItem
  let source: any ViewerImageSource
  let isSelected: Bool
  var isEdited = false
  var marks: [FrameMark] = []
  @State private var image: CGImage?
  @State private var failed = false

  var body: some View {
    VStack(spacing: 2) {
      ZStack {
        Color.black
        if let image {
          Image(decorative: image, scale: 1).resizable().scaledToFit()
        } else if failed {
          Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.gray)
        }
      }
      .frame(width: 120, height: 80)
      .overlay(alignment: .topLeading) {
        VStack(alignment: .leading, spacing: 2) {
          ForEach(marks, id: \.self) { mark in
            Text(verbatim: mark.rawValue)
              .font(.caption2.bold())
              .padding(.horizontal, 3)
              .background(mark == .approximate ? Color.orange : Color.yellow)
              .foregroundStyle(.black)
          }
        }
        .padding(2)
      }
      .border(isSelected ? Color.accentColor : .clear, width: 2)
      .overlay(alignment: .topTrailing) {
        if isEdited {
          Image(systemName: "pencil.circle.fill")
            .foregroundStyle(.white, .orange)
            .padding(4)
            .help("Unsaved mask edits")
        }
      }
      Text(item.name)
        .font(.caption)
        .lineLimit(1)
        .truncationMode(.middle)
        .frame(width: 120)
    }
    .contentShape(Rectangle())
    .task(id: item.frame) {
      image = nil
      failed = false
      do {
        image = try await source.frameThumbnail(item.frame)
      } catch is CancellationError {
      } catch {
        failed = true
      }
    }
  }
}
