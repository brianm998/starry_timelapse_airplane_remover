/*
 Ingest.swift — Accept or reject an incoming corpus submission.

 Accept: check, write reduced copies, set precision/tags, move to corpus/<kind>/<id>/ and add the
 manifest entry. Reject: log the reason, then delete the folder.
*/

import Foundation
import CryptoKit
import StarCore
import StarCppBridge

// MARK: - Split

enum SplitAssignment {
    /// Splits for `newGroups`, given the groups already assigned (which keep theirs). The first
    /// group is dev and the second holdout; after that a new group goes to holdout when holdout
    /// stays at or below 20% of groups. New groups are taken in sha256(name) order.
    static func assign(newGroups: [String], existing: [String: String]) -> [String: String] {
        func digest(_ name: String) -> String {
            SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        var all = existing
        var out: [String: String] = [:]
        for group in newGroups.sorted(by: { digest($0) < digest($1) }) {
            if let split = all[group] {
                out[group] = split
                continue
            }
            let holdout = all.values.filter { $0 == "holdout" }.count
            let split: String
            switch all.count {
            case 0: split = "dev"
            case 1: split = "holdout"
            default: split = (holdout + 1) * 5 <= all.count + 1 ? "holdout" : "dev"
            }
            all[group] = split
            out[group] = split
        }
        return out
    }
}

// MARK: - Accept

enum Ingest {
    static let reducedLongEdge = 3200

    static func loadManifest(_ path: String) throws -> CorpusManifest {
        guard let data = FileManager.default.contents(atPath: path) else {
            throw CorpusError("Corpus manifest not found: \(path)")
        }
        let manifest: CorpusManifest
        do { manifest = try JSONDecoder().decode(CorpusManifest.self, from: data) }
        catch { throw CorpusError("Corpus manifest \(path) is not valid: \(error)") }
        guard manifest.schema == 1 else {
            throw CorpusError("Corpus manifest \(path) has schema \(manifest.schema), expected 1")
        }
        return manifest
    }

    static func writeManifest(_ manifest: CorpusManifest, to path: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(manifest)
        data.append(0x0A)
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    /// Accepts `incoming/<id>` and returns the manifest entry added for it.
    @discardableResult
    static func accept(
        id: String, root: String, manifestPath: String, precision requested: String? = nil,
        tags: [String] = [], force: Bool = false, log: (String) -> Void = { print($0) }
    ) throws -> CorpusManifestSample {
        let fm = FileManager.default
        if let requested, !Submission.precisions.contains(requested) {
            throw CorpusError("precision must be exact or approximate, not '\(requested)'")
        }
        let source = try Submission.directory(root: root, id: id)
        var manifest = try loadManifest(manifestPath)
        guard !manifest.samples.contains(where: { $0.id == id }) else {
            throw CorpusError("\(id) is already in the manifest")
        }
        let submission = try Submission.load(directory: source, id: id)
        let relative = "corpus/\(submission.kind)/\(id)"
        let destination = (root as NSString).appendingPathComponent(relative)
        guard (try? fm.attributesOfItem(atPath: destination)) == nil else {
            throw CorpusError("\(destination) already exists")
        }

        let precision = requested ?? submission.precision
        let report = try IngestChecks.run(
            submission, precision: precision, requirePrecision: true,
            corpusHashes: CorpusHashes.load(root: root))
        for finding in report.findings { log(finding.line) }
        if !report.hardFailures.isEmpty {
            guard force else {
                throw CorpusError("\(id) not accepted: \(report.hardFailures.count) hard check "
                    + "failure(s); --force overrides")
            }
            log("--force: accepting despite \(report.hardFailures.count) hard check failure(s)")
        }

        let reduced = try writeReducedFrames(submission, decodable: Set(report.frameBits.keys))

        guard var json = try JSONSerialization.jsonObject(with: submission.json) as? [String: Any] else {
            throw CorpusError("submission.json is not a JSON object")
        }
        var seen = Set<String>()
        let allTags = (submission.tags + tags).filter { !$0.isEmpty && seen.insert($0).inserted }
        json["precision"] = precision ?? NSNull()
        json["tags"] = allTags
        let rewritten = try JSONSerialization.data(
            withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])

        // files missing under --force are left out: the loader fails on a listed file that is absent
        func sha(_ rel: String) throws -> String {
            try CorpusLoader.sha256Hex(path: submission.path(rel))
        }
        let frames = try submission.frames.filter { report.present.contains($0.file) }.map {
            CorpusManifestFrame(file: $0.file, sha256: try sha($0.file), index: $0.index, role: $0.role)
        }
        let masks = try submission.masks.filter { report.present.contains($0.file) }.map {
            CorpusManifestMask(file: $0.file, sha256: try sha($0.file), appliesTo: $0.appliesTo)
        }
        // a record with a file missing under --force is left out whole
        let interaction = try submission.interaction.filter {
            $0.files.allSatisfy { report.present.contains($0.file) }
        }.map { record in
            CorpusManifestInteraction(
                frame: record.frame, method: record.method, starVersion: record.starVersion,
                band: try record.band.map {
                    CorpusManifestFile(file: $0.file, sha256: try sha($0.file))
                },
                firstMask: CorpusManifestFile(
                    file: record.firstMask.file, sha256: try sha(record.firstMask.file)))
        }
        let reducedEntries = try reduced.map { CorpusManifestFile(file: $0, sha256: try sha($0)) }
        let groups = Dictionary(
            manifest.samples.map { ($0.sceneGroup, $0.split) }, uniquingKeysWith: { first, _ in first })
        let split = SplitAssignment.assign(
            newGroups: [submission.sceneGroup], existing: groups)[submission.sceneGroup]!
        let sample = CorpusManifestSample(
            id: id, kind: submission.kind, path: relative, sceneGroup: submission.sceneGroup,
            split: split, precision: precision, tags: allTags,
            format: submission.format
                ?? submission.frames.first.map { ($0.file as NSString).pathExtension.lowercased() },
            bitDepth: submission.frames.lazy.compactMap { report.frameBits[$0.file] }.first
                ?? submission.bitDepth,
            frames: frames, reducedFrames: reducedEntries.isEmpty ? nil : reducedEntries, masks: masks,
            interaction: interaction.isEmpty ? nil : interaction)
        manifest.samples.append(sample)

        let jsonURL = URL(fileURLWithPath: submission.path("submission.json"))
        do {
            try rewritten.write(to: jsonURL, options: .atomic)
            try CorpusHashes.write(report.hashes, to: source)
            try? fm.removeItem(atPath: submission.path("review"))
            try fm.createDirectory(
                atPath: (destination as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true)
            try fm.moveItem(atPath: source, toPath: destination)
            do {
                try writeManifest(manifest, to: manifestPath)
            } catch {
                try fm.moveItem(atPath: destination, toPath: source)
                throw error
            }
        } catch {
            try? submission.json.write(to: jsonURL, options: .atomic)
            throw error
        }
        log("accepted \(id): \(relative), scene group \(sample.sceneGroup) (\(split)), "
            + "precision \(precision ?? "unreviewed"), \(reducedEntries.count) reduced frame(s)")
        return sample
    }

    /// Writes into `frames-reduced/` area-averaged copies (long edge 3200, same bit depth,
    /// lossless) of the frames larger than that, replacing whatever else is there, and returns
    /// the relative paths of the reduced frames.  A listed frame already there (an extra sent
    /// only reduced) is kept and is its own reduced frame.
    private static func writeReducedFrames(
        _ submission: Submission, decodable: Set<String>
    ) throws -> [String] {
        let fm = FileManager.default
        let folder = submission.path("frames-reduced")
        let listed = Set(submission.frames.map(\.file).filter(Submission.isReducedOnly)
            .map { submission.path($0).lowercased() })
        if Submission.isRealDirectory(folder) {
            // remove what is not listed, keeping the folders that lead to what is
            func clear(_ directory: String) throws {
                for name in try fm.contentsOfDirectory(atPath: directory) {
                    let path = (directory as NSString).appendingPathComponent(name)
                    let key = path.lowercased()
                    if listed.contains(key) { continue }
                    if listed.contains(where: { $0.hasPrefix(key + "/") }),
                       Submission.isRealDirectory(path) {
                        try clear(path)
                    } else {
                        try fm.removeItem(atPath: path)
                    }
                }
            }
            try clear(folder)
            if listed.isEmpty { try fm.removeItem(atPath: folder) }
        } else if (try? fm.attributesOfItem(atPath: folder)) != nil {
            // a link or a file: `Submission.load` refuses one that frames are listed under
            try fm.removeItem(atPath: folder)
        }
        var out: [String] = []
        for frame in submission.frames where decodable.contains(frame.file) {
            if Submission.isReducedOnly(frame.file) {
                out.append(frame.file)
                continue
            }
            guard let image = IngestImage.load(submission.path(frame.file)) else {
                throw CorpusError("Cannot decode \(frame.file)")
            }
            guard max(image.width, image.height) > reducedLongEdge else { continue }
            let size = IngestImage.fit(
                width: image.width, height: image.height, longEdge: reducedLongEdge)
            let name = (frame.file as NSString).lastPathComponent
            let lossless = ["tif", "tiff", "png"].contains((name as NSString).pathExtension.lowercased())
            let rel = "frames-reduced/" + (lossless ? name : Submission.stem(name) + ".png")
            try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
            // downScaleTo is INTER_AREA, which keeps depth and channels
            guard let scaled = image.downScaleTo(width: UInt(size.width), height: UInt(size.height)),
                  scaled.writeTIFFEncoding(toFilename: submission.path(rel)) else {
                throw CorpusError("Cannot write \(submission.path(rel))")
            }
            out.append(rel)
        }
        return out
    }

    // MARK: - Reject

    /// Logs the reason to `incoming/rejected.log`, then deletes `incoming/<id>`.
    static func reject(id: String, root: String, reason: String? = nil, now: Date = Date()) throws {
        let directory = try Submission.directory(root: root, id: id)
        let log = (root as NSString).appendingPathComponent("incoming/rejected.log")
        let oneLine = (reason ?? "").components(separatedBy: CharacterSet.newlines.union(.controlCharacters))
            .joined(separator: " ")
        let line = "\(ISO8601DateFormatter().string(from: now))\t\(id)\t\(oneLine)\n"
        let fm = FileManager.default
        if !fm.fileExists(atPath: log) {
            guard fm.createFile(atPath: log, contents: nil) else {
                throw CorpusError("Cannot create \(log); \(id) was not deleted")
            }
        }
        guard let handle = FileHandle(forWritingAtPath: log) else {
            throw CorpusError("Cannot write \(log); \(id) was not deleted")
        }
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(line.utf8))
        try fm.removeItem(atPath: directory)
    }
}
