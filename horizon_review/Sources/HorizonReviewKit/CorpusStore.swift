// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Observation

/// The last listing, kept on disk.
struct CachedListing: Codable, Sendable {
  let corpus: String
  let listed: Date
  let output: String
}

/// The corpus's samples. The listing is `review.py`'s; the last good one is kept on disk, to open at once
/// and when the NAS is away. A failed load keeps what was there.
@MainActor @Observable
public final class CorpusStore {
  public static var defaultCacheFile: URL {
    FrameImageLoader.defaultThumbnailFolder.appending(path: "corpus-listing.json")
  }

  public private(set) var samples: [CorpusSample] = []
  public private(set) var manifestError: String?
  /// When `samples` was listed; nil while there is no list.
  public private(set) var listed: Date?
  /// The list on show is the one kept on disk, not one from this run.
  public private(set) var isCached = false
  public private(set) var isLoading = false
  /// Why the last load gave nothing, or that it is taking too long.
  public private(set) var failure: String?

  /// Saves changes to the samples' cameras and notes.
  @ObservationIgnored public let edits: CatalogEditor?
  @ObservationIgnored private let runner: any ScriptRunning
  @ObservationIgnored private let folders: @MainActor () -> (corpus: String, checkout: String)
  @ObservationIgnored private let cacheFile: URL
  @ObservationIgnored private let timeout: Duration
  @ObservationIgnored private let now: @Sendable () -> Date
  /// The corpus `samples` belongs to.
  @ObservationIgnored private var shownCorpus: String?

  public init(runner: any ScriptRunning, folders: @escaping @MainActor () -> (corpus: String, checkout: String),
              cacheFile: URL = CorpusStore.defaultCacheFile, timeout: Duration = .seconds(60),
              now: @escaping @Sendable () -> Date = { Date() }, edits: CatalogEditor? = nil)
  {
    self.edits = edits
    self.runner = runner
    self.folders = folders
    self.cacheFile = cacheFile
    self.timeout = timeout
    self.now = now
    edits?.observe { [weak self] corpus, id, values in self?.show(values, of: id, corpus: corpus) }
  }

  private func show(_ values: CatalogValues, of id: String, corpus: String) {
    guard corpus == shownCorpus else { return }
    for index in samples.indices where samples[index].sampleID == id {
      samples[index].catalog = values
    }
  }

  private func reconciled(_ listed: [CorpusSample], corpus: String, since mark: Int) -> [CorpusSample] {
    guard let edits else { return listed }
    return listed.map {
      var sample = $0
      sample.catalog = edits.reconcile(corpus: corpus, id: sample.sampleID, listed: sample.catalog, since: mark)
      return sample
    }
  }

  /// When the section is shown: loads the first time, and again if the corpus folder has been changed.
  public func loadIfNeeded() async {
    if shownCorpus != folders().corpus { await refresh() }
  }

  /// Does nothing while a load is going: a hung mount must not collect processes.
  public func refresh() async {
    guard !isLoading else { return }
    isLoading = true
    defer { isLoading = false }
    repeat {
      await load()
      // the folder setting may have changed while the NAS was answering
    } while shownCorpus != folders().corpus
  }

  /// How old a list is that was not made just now; nil for a fresh one.
  public var ageNote: String? {
    guard let listed, isCached || failure != nil else { return nil }
    let formatter = RelativeDateTimeFormatter()
    formatter.locale = Locale(identifier: "en_US")
    formatter.unitsStyle = .full
    let age = now().timeIntervalSince(listed)
    let when = age < 60 ? "just now" : formatter.localizedString(fromTimeInterval: -age)
    return "Saved list from \(when)."
  }

  private func load() async {
    let (corpus, checkout) = folders()
    if shownCorpus != corpus {
      shownCorpus = corpus
      samples = []
      manifestError = nil
      listed = nil
      isCached = false
      await showCache(of: corpus)
    }
    failure = nil

    let timeout = timeout
    let slow = Task { [weak self] in
      try await Task.sleep(for: timeout)
      self?.failure = "No answer from the corpus yet. Is the NAS mounted?"
    }
    defer { slow.cancel() }

    let mark = edits?.mark() ?? 0
    do {
      let output = try await ReviewListing.run("corpus", runner: runner, checkout: checkout, corpus: corpus)
      let listing = try await Task.detached { try CorpusListing(output) }.value
      slow.cancel()
      guard corpus == folders().corpus else { return }
      let date = now()
      samples = reconciled(listing.samples, corpus: corpus, since: mark)
      manifestError = listing.manifestError
      listed = date
      isCached = false
      failure = nil
      await keep(CachedListing(corpus: corpus, listed: date, output: output))
    } catch {
      slow.cancel()
      failure = (error as? ReviewListing.Failure)?.reason ?? error.localizedDescription
    }
  }

  private func showCache(of corpus: String) async {
    let file = cacheFile
    let cached = await Task.detached { () -> (CorpusListing, Date)? in
      guard let data = try? Data(contentsOf: file),
            let cached = try? JSONDecoder().decode(CachedListing.self, from: data),
            cached.corpus == corpus,
            let listing = try? CorpusListing(cached.output)
      else { return nil }
      return (listing, cached.listed)
    }.value
    guard let (listing, date) = cached else { return }
    samples = reconciled(listing.samples, corpus: corpus, since: 0)
    manifestError = listing.manifestError
    listed = date
    isCached = true
  }

  /// A list that cannot be kept is only asked for again next time.
  private func keep(_ listing: CachedListing) async {
    let file = cacheFile
    await Task.detached {
      try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try? JSONEncoder().encode(listing).write(to: file, options: .atomic)
    }.value
  }
}
