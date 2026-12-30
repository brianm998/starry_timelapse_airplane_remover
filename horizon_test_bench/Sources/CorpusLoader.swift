/*
 CorpusLoader.swift — Load the horizon corpus through the committed manifest.

 The corpus itself lives outside the repo (default /mammoth/star_horizon_test_data, override with
 --corpus-root or STAR_HORIZON_CORPUS). `horizon_test_bench/corpus/manifest.json` lists every accepted
 submission with its scene group, its dev/holdout split (assigned once, never recomputed) and the sha256
 of every file. A missing root or listed file is always an error, never an empty set: the corpus is read
 only on the owner's Mac and a run without it must fail, not skip.
*/

import Foundation
import CryptoKit

struct CorpusError: Error, CustomStringConvertible, Sendable {
    let description: String
    init(_ d: String) { description = d }
}

// MARK: - Manifest (JSON)

struct CorpusManifestFile: Codable, Sendable, Equatable {
    var file: String
    var sha256: String
}

struct CorpusManifestFrame: Codable, Sendable, Equatable {
    var file: String
    var sha256: String
    var index: Int
    var role: String
}

struct CorpusManifestMask: Codable, Sendable, Equatable {
    var file: String
    var sha256: String
    /// `all` for a stationary mask, else a frame name.
    var appliesTo: String?
    /// This mask's own precision; nil takes the sample's.
    var precision: String? = nil
    var tags: [String]? = nil

    enum CodingKeys: String, CodingKey { case file, sha256, precision, tags, appliesTo = "applies_to" }
}

/// What the user did in the painter on one masked frame.
struct CorpusManifestInteraction: Codable, Sendable, Equatable {
    var frame: String
    var method: String
    var starVersion: String
    var band: CorpusManifestFile?
    var firstMask: CorpusManifestFile

    enum CodingKeys: String, CodingKey {
        case frame, method, band
        case starVersion = "star_version"
        case firstMask = "first_mask"
    }
}

struct CorpusManifestSample: Codable, Sendable, Equatable {
    var id: String
    var kind: String
    /// Relative to the corpus root, e.g. `corpus/moving/p0-07_11_2026-a9-1`.
    var path: String
    var sceneGroup: String
    var split: String
    var precision: String?
    var tags: [String]
    var format: String?
    var bitDepth: Int?
    var frames: [CorpusManifestFrame]
    var reducedFrames: [CorpusManifestFile]?
    var masks: [CorpusManifestMask]
    /// Absent for samples from before submissions carried it.
    var interaction: [CorpusManifestInteraction]? = nil

    enum CodingKeys: String, CodingKey {
        case id, kind, path, split, precision, tags, format, frames, masks, interaction
        case sceneGroup = "scene_group"
        case bitDepth = "bit_depth"
        case reducedFrames = "reduced_frames"
    }
}

struct CorpusManifest: Codable, Sendable, Equatable {
    var schema: Int
    var samples: [CorpusManifestSample]
}

// MARK: - Loaded values

struct CorpusFrame: Sendable, Equatable {
    let path: String
    let reducedPath: String?
    let index: Int
    let role: String
}

struct CorpusMask: Sendable, Equatable {
    let path: String
    /// `all`, a frame name, or nil when the manifest does not say.
    let appliesTo: String?
    /// The mask's own precision; nil takes the sample's.
    var precision: String? = nil
    var tags: [String]? = nil
}

struct CorpusInteraction: Sendable, Equatable {
    /// The masked frame's name.
    let frame: String
    /// `combined-band` or `automatic`.
    let method: String
    let starVersion: String
    /// White where the user painted the band; nil without a band.
    let bandPath: String?
    /// The mask computed before any correction.
    let firstMaskPath: String
}

struct CorpusSample: Sendable, Equatable {
    let id: String
    let kind: String
    let sceneGroup: String
    let split: String
    let precision: String?
    let tags: [String]
    let frames: [CorpusFrame]
    let masks: [CorpusMask]
    /// Empty when the sample carries none.
    var interaction: [CorpusInteraction] = []
}

// MARK: - Loader

enum CorpusLoader {
    static let defaultRoot = "/mammoth/star_horizon_test_data"
    static let environmentVariable = "STAR_HORIZON_CORPUS"
    static let splits: Set<String> = ["dev", "holdout"]
    static let kinds: Set<String> = ["stationary", "moving"]

    static let hint = "set STAR_HORIZON_CORPUS or pass --corpus-root; the corpus is on the owner's Mac "
        + "(\(defaultRoot))"

    /// `--corpus-root`, else `STAR_HORIZON_CORPUS`, else the default.
    static func resolveRoot(
        option: String?, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        if let o = option, !o.isEmpty { return o }
        if let e = environment[environmentVariable], !e.isEmpty { return e }
        return defaultRoot
    }

    /// `corpus/manifest.json` inside the package directory (`horizon_test_bench/corpus/manifest.json`).
    static var defaultManifestPath: String {
        let package = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        return package.appendingPathComponent("corpus/manifest.json").path
    }

    static func load(
        root: String, manifestPath: String, verify: Bool = false
    ) throws -> [CorpusSample] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else {
            throw CorpusError("Horizon corpus root does not exist: \(root) (\(hint))")
        }
        guard let data = fm.contents(atPath: manifestPath) else {
            throw CorpusError("Corpus manifest not found: \(manifestPath)")
        }
        let manifest: CorpusManifest
        do { manifest = try JSONDecoder().decode(CorpusManifest.self, from: data) }
        catch { throw CorpusError("Corpus manifest \(manifestPath) is not valid: \(error)") }
        guard manifest.schema == 1 else {
            throw CorpusError("Corpus manifest \(manifestPath) has schema \(manifest.schema), expected 1")
        }

        var groupSplit: [String: String] = [:]
        var seenIDs = Set<String>()
        var out: [CorpusSample] = []
        for s in manifest.samples {
            guard seenIDs.insert(s.id).inserted else {
                throw CorpusError("Corpus manifest lists id \(s.id) twice")
            }
            guard splits.contains(s.split) else {
                throw CorpusError("Corpus sample \(s.id): split '\(s.split)' is not dev or holdout")
            }
            guard kinds.contains(s.kind) else {
                throw CorpusError("Corpus sample \(s.id): kind '\(s.kind)' is not stationary or moving")
            }
            if let prior = groupSplit[s.sceneGroup], prior != s.split {
                throw CorpusError(
                    "Scene group \(s.sceneGroup) is in both \(prior) and \(s.split) (sample \(s.id)): "
                    + "the split is per scene group")
            }
            groupSplit[s.sceneGroup] = s.split

            let base = (root as NSString).appendingPathComponent(s.path)
            func resolve(_ rel: String, _ sha: String) throws -> String {
                let p = (base as NSString).appendingPathComponent(rel)
                guard fm.fileExists(atPath: p) else {
                    throw CorpusError("Corpus file missing: \(p) (sample \(s.id)); \(hint)")
                }
                if verify {
                    let actual = try sha256Hex(path: p)
                    guard actual.lowercased() == sha.lowercased() else {
                        throw CorpusError("sha256 mismatch for \(p): manifest \(sha), file \(actual)")
                    }
                }
                return p
            }

            // by stem: a reduced copy of a JPEG is a PNG
            func stem(_ file: String) -> String {
                ((file as NSString).lastPathComponent as NSString).deletingPathExtension
            }
            var reducedByStem: [String: String] = [:]
            for r in s.reducedFrames ?? [] {
                reducedByStem[stem(r.file)] = try resolve(r.file, r.sha256)
            }
            var frames: [CorpusFrame] = []
            for f in s.frames {
                let p = try resolve(f.file, f.sha256)
                frames.append(CorpusFrame(
                    path: p, reducedPath: reducedByStem[stem(f.file)],
                    index: f.index, role: f.role))
            }
            var masks: [CorpusMask] = []
            for m in s.masks {
                masks.append(CorpusMask(
                    path: try resolve(m.file, m.sha256), appliesTo: m.appliesTo,
                    precision: m.precision, tags: m.tags))
            }

            var interaction: [CorpusInteraction] = []
            for i in s.interaction ?? [] {
                interaction.append(CorpusInteraction(
                    frame: i.frame, method: i.method, starVersion: i.starVersion,
                    bandPath: try i.band.map { try resolve($0.file, $0.sha256) },
                    firstMaskPath: try resolve(i.firstMask.file, i.firstMask.sha256)))
            }

            out.append(CorpusSample(
                id: s.id, kind: s.kind, sceneGroup: s.sceneGroup, split: s.split,
                precision: s.precision, tags: s.tags, frames: frames, masks: masks,
                interaction: interaction))
        }
        return out
    }

    static func sha256Hex(path: String) throws -> String {
        guard let h = FileHandle(forReadingAtPath: path) else {
            throw CorpusError("Cannot open \(path)")
        }
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try h.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Counts per kind / split / precision / tag, as printed by `corpus-list`.
    static func summary(_ samples: [CorpusSample]) -> String {
        func block(_ title: String, _ keys: [String]) -> String {
            var counts: [String: Int] = [:]
            for k in keys { counts[k, default: 0] += 1 }
            let lines = counts.keys.sorted().map { "    \($0): \(counts[$0]!)" }
            return "  \(title):\n" + (lines.isEmpty ? "    (none)" : lines.joined(separator: "\n"))
        }
        let groups = Set(samples.map(\.sceneGroup)).count
        return [
            "Corpus: \(samples.count) samples, \(groups) scene groups, "
                + "\(samples.reduce(0) { $0 + $1.frames.count }) frames",
            block("kind", samples.map(\.kind)),
            block("split", samples.map(\.split)),
            block("precision", samples.map { $0.precision ?? "unreviewed" }),
            block("tag", samples.flatMap(\.tags)),
        ].joined(separator: "\n")
    }
}
