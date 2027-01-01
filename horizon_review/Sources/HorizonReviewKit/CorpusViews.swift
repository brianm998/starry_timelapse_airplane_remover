// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// The Corpus section: the facets, and the samples they leave as a grid or a table. A chosen sample is shown
/// over them, so that going back finds them where they were.
struct CorpusView: View {
  @Bindable var browser: CorpusBrowser
  @FocusState private var searching: Bool

  private var store: CorpusStore { browser.store }

  var body: some View {
    let results = browser.results
    let sample = browser.selectedSample
    ZStack {
      HStack(spacing: 0) {
        FacetPanel(browser: browser)
          .frame(width: 240)
        Divider()
        VStack(spacing: 0) {
          header(shown: results.count)
          notes
          Divider()
          content(results)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      .opacity(sample == nil ? 1 : 0)
      .disabled(sample != nil)
      if let sample {
        CorpusDetailView(sample: sample, images: browser.images, edits: store.edits,
                         cameras: browser.cameras(), sameScene: browser.sameScene(as: sample),
                         select: { browser.selection = $0 }, close: { browser.selection = nil })
          .id(sample.id)
      }
    }
    .background {
      Button("Find") {
        browser.selection = nil
        // after the detail has gone and the field is enabled again
        Task { searching = true }
      }
      .keyboardShortcut("f", modifiers: .command)
      .opacity(0)
      .accessibilityHidden(true)
    }
    .task { await store.loadIfNeeded() }
  }

  private func header(shown: Int) -> some View {
    HStack {
      TextField("Search id, scene group, camera, tags, notes", text: $browser.filter.search)
        .textFieldStyle(.roundedBorder)
        .focused($searching)
        .onExitCommand { browser.filter.search = "" }
      Text("\(shown) of \(store.samples.count) samples")
        .monospacedDigit()
        .fixedSize()
      if browser.filter.isActive {
        Button("Clear filters") { browser.clearFilters() }
      }
      Picker("Layout", selection: $browser.layout) {
        ForEach(CorpusLayout.allCases) { Text($0.title).tag($0) }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .fixedSize()
      Button("Refresh") { Task { await store.refresh() } }
        .disabled(store.isLoading)
    }
    .padding(8)
  }

  @ViewBuilder private var notes: some View {
    VStack(alignment: .leading, spacing: 2) {
      if let failure = store.failure, store.listed != nil {
        Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
      }
      if let age = store.ageNote { Text(age).foregroundStyle(.secondary) }
      if let error = store.manifestError {
        Label("The manifest could not be read, so every sample shows as not landed yet: \(error)",
              systemImage: "exclamationmark.triangle")
          .foregroundStyle(.orange)
      }
      if store.isLoading { Text("Listing the corpus…").foregroundStyle(.secondary) }
      if let missing = browser.missingSample {
        HStack {
          Label("No sample \(missing) in the corpus\(store.isCached ? "'s saved list" : "").",
                systemImage: "questionmark.folder")
            .foregroundStyle(.red)
          Button("Dismiss") { browser.selection = nil }.controlSize(.small)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 8)
  }

  @ViewBuilder private func content(_ results: [CorpusSample]) -> some View {
    if store.listed == nil {
      if let failure = store.failure {
        ContentUnavailableView("Corpus not listed", systemImage: "exclamationmark.triangle",
                               description: Text(failure))
      } else {
        ProgressView("Listing the corpus…")
      }
    } else if results.isEmpty {
      if browser.filter.isActive {
        ContentUnavailableView {
          Label("No samples match", systemImage: "line.3.horizontal.decrease.circle")
        } actions: {
          Button("Clear filters") { browser.clearFilters() }
        }
      } else {
        ContentUnavailableView("The corpus has no samples", systemImage: AppSection.corpus.symbol)
      }
    } else if browser.layout == .grid {
      CorpusGrid(browser: browser, samples: results)
    } else {
      CorpusTable(browser: browser, samples: results)
    }
  }
}

struct FacetPanel: View {
  @Bindable var browser: CorpusBrowser
  /// Scene groups are many, so they start closed.
  @State private var closed: Set<CorpusFacet> = [.sceneGroup]

  var body: some View {
    let facets = browser.filter.facets(browser.store.samples)
    ScrollView {
      VStack(alignment: .leading, spacing: 10) {
        ForEach(CorpusFacet.allCases) { facet in
          let values = facets[facet] ?? []
          if !values.isEmpty {
            DisclosureGroup(isExpanded: expanded(facet)) {
              VStack(alignment: .leading, spacing: 2) {
                ForEach(values) { row(facet, $0) }
              }
            } label: {
              Text(facet.title).font(.headline)
            }
          }
        }
        VStack(alignment: .leading) {
          Text("Date").font(.headline)
          DayBound(title: "From", day: $browser.filter.from)
          DayBound(title: "To", day: $browser.filter.to)
        }
      }
      .padding(8)
    }
  }

  private func row(_ facet: CorpusFacet, _ value: FacetValue) -> some View {
    HStack {
      Toggle(value.value, isOn: Binding(get: { value.isChosen },
                                        set: { _ in browser.filter.toggle(value.value, in: facet) }))
        .toggleStyle(.checkbox)
      Spacer()
      Text("\(value.count)").monospacedDigit().foregroundStyle(.secondary)
    }
    .opacity(value.count == 0 ? 0.4 : 1)
  }

  private func expanded(_ facet: CorpusFacet) -> Binding<Bool> {
    Binding(get: { !closed.contains(facet) },
            set: { if $0 { closed.remove(facet) } else { closed.insert(facet) } })
  }
}

/// One end of the date range, off or a day.
struct DayBound: View {
  let title: String
  @Binding var day: String?

  private static let utc = TimeZone(identifier: "UTC")!
  private static var format: Date.ISO8601FormatStyle { .iso8601.year().month().day() }

  var body: some View {
    HStack {
      Toggle(title, isOn: Binding(get: { day != nil },
                                  set: { day = $0 ? Date().formatted(Self.format) : nil }))
        .toggleStyle(.checkbox)
      if let day, let date = try? Date(day, strategy: Self.format) {
        DatePicker(title, selection: Binding(get: { date }, set: { self.day = $0.formatted(Self.format) }),
                   displayedComponents: .date)
          .labelsHidden()
          .environment(\.timeZone, Self.utc)
      }
    }
  }
}

struct CorpusGrid: View {
  let browser: CorpusBrowser
  let samples: [CorpusSample]

  var body: some View {
    ScrollView {
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 10)], spacing: 10) {
        ForEach(samples) { sample in
          Button { browser.selection = sample.id } label: {
            CorpusCell(sample: sample, images: browser.images)
          }
          .buttonStyle(.plain)
        }
      }
      .padding(10)
    }
  }
}

/// A thumbnail with its mask's outline. It loads when it comes into view and gives up when it leaves.
struct CorpusCell: View {
  let sample: CorpusSample
  let images: any ViewerImageSource
  @State private var image: CGImage?
  @State private var outline: Path?
  @State private var failed = false

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      ZStack {
        Color.black
        if let image {
          Image(decorative: image, scale: 1)
            .resizable()
            .scaledToFit()
            .overlay { if let outline { UnitPath(unit: outline).stroke(.red, lineWidth: 1) } }
        } else if failed {
          Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.gray)
        }
      }
      .aspectRatio(1.5, contentMode: .fit)
      Text(sample.cameraName).lineLimit(1)
      Text(sample.sampleID).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
    }
    .contentShape(Rectangle())
    .task(id: sample) { await load() }
  }

  private func load() async {
    image = nil
    outline = nil
    failed = false
    guard let cover = sample.cover else {
      failed = true
      return
    }
    do {
      image = try await images.frameThumbnail(cover.frame)
      guard let file = cover.mask else { return }
      // a reduced mask is enough for an outline this small
      let mask = try await images.frameThumbnail(file)
      outline = await Task.detached {
        MaskImage(mask).map { Path($0.edgePath(in: CGSize(width: 1, height: 1))) }
      }.value
    } catch is CancellationError {
    } catch {
      failed = image == nil
    }
  }
}

/// A path drawn in a unit square, stretched to the view.
private struct UnitPath: Shape {
  let unit: Path

  func path(in rect: CGRect) -> Path {
    unit.applying(CGAffineTransform(scaleX: rect.width, y: rect.height))
  }
}

struct CorpusTable: View {
  let browser: CorpusBrowser
  let samples: [CorpusSample]
  @State private var order = [KeyPathComparator(\CorpusSample.cameraName)]

  var body: some View {
    Table(samples.sorted(using: order),
          selection: Binding(get: { browser.selection }, set: { browser.selection = $0 }),
          sortOrder: $order)
    {
      TableColumn("Camera", value: \.cameraName).width(min: 80, ideal: 120)
      TableColumn("Resolution", value: \.pixelCount) { Text($0.resolutionName) }.width(min: 100, ideal: 160)
      TableColumn("Kind", value: \.kindName).width(min: 50, ideal: 70)
      TableColumn("Frames", value: \.frameTotal) { Text("\($0.frameTotal)") }.width(min: 40, ideal: 50)
      TableColumn("Precision", value: \.precisionName).width(min: 60, ideal: 80)
      TableColumn("Split", value: \.splitName).width(min: 50, ideal: 80)
      TableColumn("Date", value: \.dayText).width(min: 80, ideal: 90)
    }
  }
}

private extension CorpusSample {
  var dayText: String { day ?? "" }
}
