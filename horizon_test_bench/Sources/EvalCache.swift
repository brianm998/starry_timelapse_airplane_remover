/*
 EvalCache.swift — per-sample result cache for `corpus-eval`.

 A sample's score depends on exactly: the detector code, the input mode (reduced or full), and
 the sample itself (its manifest entry and the bytes of the files it names).  The cache key is a
 hash of those, so a new sample costs only itself and a detector change misses everywhere.
 Correctness over hit rate: any doubt (no git checkout, a failing git) turns the cache off.
*/

import Foundation
import CryptoKit

enum EvalCache {
    /// Bump when the cached layout or what a row means changes.
    static let version = 1

    /// The git every fingerprint call runs, and how long one call may take before it is killed.
    static let gitPath = FileManager.default.isExecutableFile(atPath: "/usr/bin/git")
        ? "/usr/bin/git" : "/usr/local/bin/git"
    static let gitTimeout: TimeInterval = 60

    /// Source trees whose contents decide a detector's output.
    static let codePaths = [
        "StarCore/Sources", "StarCpp", "StarDecisionTrees", "horizon_test_bench/Sources",
        "StarCore/Package.swift", "horizon_test_bench/Package.swift",
    ]

    /// Runs `git -C dir args`: Apple's git by absolute path (no PATH lookup), no stdin, no prompt, and a
    /// deadline, so a git that never answers gives nil instead of hanging the process (#1959).
    /// Where git is asked about the code under test: the directory of this file, or the one named by
    /// `STAR_BENCH_SOURCE_DIR` when the tool was built in a copy of the sources that is not a git checkout
    /// (run_eval.sh's persistent build tree sets it to the worktree's `horizon_test_bench/Sources`).
    static var sourceDirectory: String {
        if let e = ProcessInfo.processInfo.environment["STAR_BENCH_SOURCE_DIR"], !e.isEmpty { return e }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
    }

    static func runGit(_ args: [String], in dir: String) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: gitPath)
        process.arguments = ["-C", dir] + args
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = env
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + gitTimeout, execute: timer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()
        return process.terminationStatus == 0 ? data : nil
    }

    /// What the code under test is: git tree hashes of `codePaths` plus any uncommitted change to
    /// them, or nil when that cannot be told.
    static func codeFingerprint(
        directory: String = EvalCache.sourceDirectory
    ) -> String? {
        func git(_ args: [String], in dir: String = directory) -> Data? { runGit(args, in: dir) }
        guard let top = git(["rev-parse", "--show-toplevel"]),
              let root = String(data: top, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !root.isEmpty
        else { return nil }
        // Pathspecs are relative to the repository root, not to wherever this file lives.
        func inRoot(_ args: [String]) -> Data? { git(args, in: root) }
        var hasher = SHA256()
        for path in codePaths {
            // A path the checkout does not have (a sparse tree) simply is not part of the key.
            guard let tree = inRoot(["rev-parse", "HEAD:\(path)"]) else { continue }
            hasher.update(data: Data(path.utf8)); hasher.update(data: tree)
        }
        guard let diff = inRoot(["diff", "HEAD", "--"] + codePaths),
              let untracked = inRoot(["ls-files", "-o", "--exclude-standard", "-z", "--"] + codePaths)
        else { return nil }
        hasher.update(data: diff)
        for name in String(decoding: untracked, as: UTF8.self).split(separator: "\0") {
            hasher.update(data: Data(name.utf8))
            guard let bytes = FileManager.default.contents(
                atPath: (root as NSString).appendingPathComponent(String(name))) else { return nil }
            hasher.update(data: bytes)
        }
        return hex(hasher.finalize())
    }

    static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// The key for `sample` under `codeKey` and `full`.  The manifest entry is not enough on its
    /// own (`--verify` is optional), so every file's size and modification time join it.
    static func key(sample s: CorpusSample, codeKey: String, full: Bool) -> String {
        var parts: [String] = ["v\(version)", codeKey, full ? "full" : "reduced",
                               s.id, s.kind, s.sceneGroup, s.split, s.precision ?? "-",
                               s.tags.joined(separator: ",")]
        var files: [String] = []
        for f in s.frames {
            parts.append("frame \(f.path) \(f.reducedPath ?? "-") \(f.index) \(f.role)")
            files.append(f.path); if let r = f.reducedPath { files.append(r) }
        }
        for m in s.masks {
            var part = "mask \(m.path) \(m.appliesTo ?? "-")"
            if let precision = m.precision { part += " precision=\(precision)" }
            if let tags = m.tags { part += " tags=\(tags.joined(separator: ","))" }
            parts.append(part); files.append(m.path)
        }
        for i in s.interaction {
            parts.append("interaction \(i.frame) \(i.method) \(i.starVersion) \(i.bandPath ?? "-") \(i.firstMaskPath)")
            if let b = i.bandPath { files.append(b) }
            files.append(i.firstMaskPath)
        }
        for path in files.sorted() {
            let attrs = try? FileManager.default.attributesOfItem(atPath: path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? -1
            let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1
            parts.append("file \(path) \(size) \(mtime)")
        }
        return hex(SHA256.hash(data: Data(parts.joined(separator: "\n").utf8)))
    }

    struct Entry: Codable {
        struct Shot: Codable { var width: Int; var height: Int; var bgr: Data }
        var rows: [EvalSampleRow]
        /// One per row; nil where the row had no overlay.
        var overlays: [Shot?]
    }

    static func load(dir: String, key: String) -> [CorpusEvaluator.Evaluated]? {
        let path = (dir as NSString).appendingPathComponent(key + ".json")
        guard let data = FileManager.default.contents(atPath: path),
              let entry = try? JSONDecoder().decode(Entry.self, from: data),
              entry.rows.count == entry.overlays.count else { return nil }
        return zip(entry.rows, entry.overlays).map { row, shot in
            .init(row: row, overlay: shot.map { Overlay(width: $0.width, height: $0.height, bgr: [UInt8]($0.bgr)) })
        }
    }

    static func store(_ results: [CorpusEvaluator.Evaluated], dir: String, key: String) {
        let entry = Entry(
            rows: results.map(\.row),
            overlays: results.map { r in r.overlay.map { .init(width: $0.width, height: $0.height, bgr: Data($0.bgr)) } })
        let fm = FileManager.default
        do {
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let path = (dir as NSString).appendingPathComponent(key + ".json")
            try JSONEncoder().encode(entry).write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            // A cache that cannot be written only costs the next run its speed.
        }
    }
}
