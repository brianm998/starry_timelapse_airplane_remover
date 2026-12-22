import Foundation

/*
 The decision tree's features read the groups of the frames either side of the one being judged, so
 whoever runs it has to have those in memory first.  Both clients (the mac gui and the daemon behind
 the desktop client) go through here, so that they decide the same way.
 */

public extension FrameAirplaneRemover {
    /// Load the saved outliers of this frame and of the frames either side of it, where they are not
    /// already in memory.  Never calculates outliers.
    func loadOutliersWithNeighbours() async {
        for frame in [previousFrame, self, nextFrame].compactMap({ $0 }) {
            if await frame.getOutlierGroups() == nil {
                try? await frame.loadOutliers(loadOnly: true)
            }
        }
    }
}

/// Run the decision tree over every frame in `frames` (in sequence order) that has saved outliers.
///
/// Each frame is judged with its neighbours loaded.  A frame is marked as changed only if one of its
/// decisions changed, and frames left behind are released (one with an unsaved edit refuses), so a
/// long sequence does not pile up in memory.  Cancelling the task stops the sweep before the next frame.
///
/// - Parameters:
///   - mayRelease: whether a frame left behind may be released.  `loadedHere` is true when the sweep
///     itself loaded its groups.
///   - visited: called for each frame that was judged, while its groups are still loaded.
public func applyDecisionTreeSweep(
  over frames: [FrameAirplaneRemover],
  overwrite: Bool,
  minimumSize: Int?,
  mayRelease: @Sendable (_ frame: FrameAirplaneRemover, _ loadedHere: Bool) async -> Bool,
  visited: @Sendable (_ frame: FrameAirplaneRemover, _ changed: Bool) async -> Void) async
{
    var loadedHere: Set<Int> = []   // positions in `frames`

    func release(_ position: Int) async {
        let frame = frames[position]
        if await mayRelease(frame, loadedHere.contains(position)),
           await frame.releaseOutlierGroups()
        {
            loadedHere.remove(position)
        }
    }

    var position = 0
    while position < frames.count, !Task.isCancelled {
        for near in max(0, position - 1)...min(frames.count - 1, position + 1) {
            if await frames[near].getOutlierGroups() == nil {
                try? await frames[near].loadOutliers(loadOnly: true)
                if await frames[near].getOutlierGroups() != nil { loadedHere.insert(near) }
            }
        }
        // a load cut short by a cancel would leave this frame judged without a neighbour
        if Task.isCancelled { break }

        let frame = frames[position]
        if let groups = await frame.getOutlierGroups() { // no outliers on disk: nothing to decide
            let before = await decisions(of: groups)
            await frame.applyDecisionTreeToAllOutliers(overwrite: overwrite, minimumSize: minimumSize)
            let changed = await decisions(of: groups) != before
            if changed { await frame.markAsChanged() }
            await visited(frame, changed)
        }
        if position >= 2 { await release(position - 2) }
        position += 1
    }

    // the frames still held around where the sweep ended
    for left in max(0, position - 2)..<max(0, min(frames.count, position + 2)) {
        await release(left)
    }
}

/// Every group's decision, by id, to tell whether the decision tree changed a frame.
private func decisions(of groups: OutlierGroups) async -> [UInt16: String] {
    var result: [UInt16: String] = [:]
    for (id, group) in await groups.getMembers() {
        result[id] = String(describing: await group.shouldRemove())
    }
    return result
}
