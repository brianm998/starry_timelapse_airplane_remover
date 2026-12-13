import Foundation
import logging

/// Frames a partial-range run rebuilt under settings other than the sequence's record,
/// with the settings they were built with.
///
/// `ArtifactInputs` is one record per sequence, so a partial run cannot write it without
/// claiming its settings for frames it never touched.  Leaving it alone has a hole: change
/// a setting, process a few frames, change it back, and the next run finds the record
/// matching and keeps those frames' artifacts for good.  This remembers them instead, so
/// a later run compares its settings with the ones they were really built with.
///
/// One entry per distinct settings set, with the frames it covers per stage range.
struct PartialBuilds: Codable, Equatable {

    struct Entry: Codable, Equatable {
        var builtWith: ArtifactInputs
        /// Sorted, unique frame indices.
        var horizon: [Int]
        var keypoint: [Int]
        var output: [Int]

        /// The frames of this entry whose artifacts of `stage` were built with `builtWith`.
        func frames(for stage: ArtifactStage) -> [Int] {
            switch stage {
            case .horizon: return horizon
            case .mergedHorizon, .keypoints: return keypoint
            default: return output
            }
        }

        var isEmpty: Bool { horizon.isEmpty && keypoint.isEmpty && output.isEmpty }

        /// Takes the given frames out of each list.
        mutating func remove(horizon h: [Int], keypoint k: [Int], output o: [Int]) {
            let hs = Set(h), ks = Set(k), os = Set(o)
            horizon.removeAll { hs.contains($0) }
            keypoint.removeAll { ks.contains($0) }
            output.removeAll { os.contains($0) }
        }
    }

    var entries: [Entry] = []

    private static func merged(_ a: [Int], _ b: [Int]) -> [Int] {
        Array(Set(a).union(b)).sorted()
    }

    /// Adds frames built with `inputs`, merging into the entry with equal settings.
    mutating func add(builtWith inputs: ArtifactInputs,
                      horizon: [Int], keypoint: [Int], output: [Int]) {
        if let i = entries.firstIndex(where: { $0.builtWith == inputs }) {
            entries[i].horizon = Self.merged(entries[i].horizon, horizon)
            entries[i].keypoint = Self.merged(entries[i].keypoint, keypoint)
            entries[i].output = Self.merged(entries[i].output, output)
        } else {
            entries.append(Entry(builtWith: inputs,
                                 horizon: Self.merged([], horizon),
                                 keypoint: Self.merged([], keypoint),
                                 output: Self.merged([], output)))
        }
    }

    /// Takes frames out of every entry (they are being rebuilt), dropping empty entries.
    mutating func remove(horizon: [Int], keypoint: [Int], output: [Int]) {
        for i in entries.indices {
            entries[i].remove(horizon: horizon, keypoint: keypoint, output: output)
        }
        entries.removeAll { $0.isEmpty }
    }

    static func filename(inTempOutputPath tempOutputPath: String) -> String {
        "\(tempOutputPath)/artifact_inputs_partial.json"
    }

    /// Absent or unreadable yields an empty marker, like `ArtifactInputs.load` yields nil.
    static func load(fromTempOutputPath tempOutputPath: String) -> PartialBuilds {
        let path = filename(inTempOutputPath: tempOutputPath)
        guard FileManager.default.fileExists(atPath: path) else { return PartialBuilds() }
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            return try JSONDecoder().decode(PartialBuilds.self, from: data)
        } catch {
            Log.w("could not read \(path): \(error) — treating it as absent")
            return PartialBuilds()
        }
    }

    /// Atomic; deletes the file when there are no entries.
    func save(toTempOutputPath tempOutputPath: String) throws {
        let path = Self.filename(inTempOutputPath: tempOutputPath)
        if entries.isEmpty {
            if FileManager.default.fileExists(atPath: path) {
                try FileManager.default.removeItem(atPath: path)
            }
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        StarCore.mkdir(tempOutputPath)
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        Log.d("wrote \(path)")
    }
}
