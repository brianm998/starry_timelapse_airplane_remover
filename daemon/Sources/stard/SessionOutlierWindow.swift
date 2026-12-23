import StarCore
import logging

/// What a session remembers about the outlier groups it holds (see `Session.releaseOutliersOutsideWindow`).
struct OutlierWindowState {
    /// The frame whose outliers were asked for last.
    var center: Int?
    /// Requests working with outlier groups now.  Nothing is released while there are any.
    var users = 0
    /// The release pass under way, which a new request waits for.
    var releasing: Task<Void, Never>?
    /// The decision counts of the frames released, which their `FrameInfo` still reports.
    var releasedCounts: [Int: OutlierCounts] = [:]
}

extension Session {
    /// Run `body`, which works with outlier groups: nothing is released under it, and once no such work is
    /// left the groups far from the frame asked for last are dropped from memory.  `index` is the frame this
    /// request asks about, nil when it is not about one the client is looking at.
    nonisolated func usingOutliers(at index: Int?, _ body: () async throws -> Void) async rethrows {
        await beginOutlierUse(at: index)
        do {
            try await body()
        } catch {
            await endOutlierUse()
            throw error
        }
        await endOutlierUse()
    }

    func beginOutlierUse(at index: Int?) async {
        outlierWindow.users += 1
        // an index out of range is refused by the request, and must not move the window
        if let index, frames.indices.contains(index) { outlierWindow.center = index }
        // a release already under way may be about to take the groups this request is after
        await outlierWindow.releasing?.value
    }

    func endOutlierUse() async {
        outlierWindow.users -= 1
        guard outlierWindow.users == 0, outlierWindow.releasing == nil else { return }
        let pass = Task { await self.releaseOutliersOutsideWindow() }
        outlierWindow.releasing = pass
        await pass.value
    }

    /// Keep this frame's decision counts, for its `FrameInfo` once something else releases its groups.
    func rememberOutlierCounts(of frame: FrameAirplaneRemover) async {
        guard let groups = await frame.getOutlierGroups() else { return }
        outlierWindow.releasedCounts[frame.frameIndex] = await groups.currentCounts()
    }

    /// Drop the outlier groups of every frame outside the window, as the macOS app does while browsing.  They
    /// reload from disk when next asked for.  A frame with an unsaved edit refuses, as does one a run still
    /// needs (`FrameAirplaneRemover.releaseOutlierGroups`), and one being saved is left alone.
    private func releaseOutliersOutsideWindow() async {
        defer { outlierWindow.releasing = nil }
        for frame in frames {
            // another request has come in: it makes its own pass when it is done
            guard outlierWindow.users == 0 else { return }
            let index = frame.frameIndex
            if let center = outlierWindow.center, abs(index - center) <= OutlierMemoryWindow.keepRadius { continue }
            guard let groups = await frame.getOutlierGroups() else { continue }
            switch await frame.savingState() {
            case .savePending, .saving: continue
            case .notSaving, .inPurgatory: break
            }
            let counts = await groups.currentCounts()
            if await frame.releaseOutlierGroups() {
                outlierWindow.releasedCounts[index] = counts
            }
        }
    }
}
