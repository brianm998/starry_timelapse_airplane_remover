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

    /// One mask's values as the reviewer decided them.
    struct MaskDetail {
        let precision: String
        let tags: [String]
    }

    /// The `--mask-details` file, as one value per mask of `submission` in its order. Every entry
    /// must name a mask's frame and every mask must be named. Called before `neutralize`, while
    /// the frame names are still the submitted ones.
    static func maskDetails(path: String, for submission: Submission) throws -> [MaskDetail] {
        guard let data = FileManager.default.contents(atPath: path),
              let top = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let entries = top["frames"] as? [[String: Any]] else {
            throw CorpusError("--mask-details \(path) is not a JSON object with a frames list")
        }
        var out = [MaskDetail?](repeating: nil, count: submission.masks.count)
        for entry in entries {
            guard let frame = entry["applies_to"] as? String else {
                throw CorpusError("--mask-details: an entry has no applies_to")
            }
            let positions = submission.masks.indices.filter { submission.masks[$0].appliesTo == frame }
            guard !positions.isEmpty else {
                throw CorpusError("--mask-details: no mask applies to '\(frame)'")
            }
            guard positions.allSatisfy({ out[$0] == nil }) else {
                throw CorpusError("--mask-details: '\(frame)' is given twice")
            }
            guard let precision = entry["precision"] as? String,
                  Submission.precisions.contains(precision) else {
                throw CorpusError("--mask-details: '\(frame)': precision is not exact or approximate")
            }
            guard let tags = entry["tags"] as? [String], tags.count <= Submission.maxMaskTags,
                  tags.allSatisfy({
                      (1...Submission.maxTagLength).contains($0.unicodeScalars.count)
                  }) else {
                throw CorpusError("--mask-details: '\(frame)': tags are not at most "
                    + "\(Submission.maxMaskTags) strings of 1-\(Submission.maxTagLength) characters")
            }
            for i in positions { out[i] = MaskDetail(precision: precision, tags: tags) }
        }
        return try zip(submission.masks, out).map { mask, detail in
            guard let detail else {
                throw CorpusError("--mask-details: nothing for the mask of '\(mask.appliesTo)'")
            }
            return detail
        }
    }

    /// Accepts `incoming/<id>` and returns the manifest entry added for it. `maskDetails` is the
    /// path of the reviewer's per-frame values, which then are the final word on precision and tags.
    @discardableResult
    static func accept(
        id: String, root: String, manifestPath: String, precision requested: String? = nil,
        tags: [String] = [], maskDetails detailsPath: String? = nil, force: Bool = false,
        separateGroup: Bool = false,
        log: (String) -> Void = { print($0) }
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
        let loaded = try Submission.load(directory: source, id: id)
        let relative = "corpus/\(loaded.kind)/\(id)"
        let destination = (root as NSString).appendingPathComponent(relative)
        guard (try? fm.attributesOfItem(atPath: destination)) == nil else {
            throw CorpusError("\(destination) already exists")
        }

        // matched to the masks by frame name, so before the names are replaced
        let details = try detailsPath.map { try maskDetails(path: $0, for: loaded) }

        // a user's folder and file names never reach the public manifest
        let neutral = try neutralize(loaded)
        var submission = neutral?.submission ?? loaded
        // `neutralize` keeps the order of the masks
        for (i, detail) in (details ?? []).enumerated() {
            submission.masks[i].precision = detail.precision
            submission.masks[i].tags = detail.tags
        }
        var accepted = false
        defer { if !accepted { neutral?.rollback() } }
        if neutral != nil {
            log("user upload: names replaced; scene group \(submission.sceneGroup)")
        }

        // `base` is the precision of masks without their own; one approximate mask makes the
        // whole sample approximate
        let base: String?
        if let details {
            base = details.contains { $0.precision == "approximate" } ? "approximate" : "exact"
        } else {
            base = requested ?? submission.precision
        }
        let own = submission.masks.map(\.precision)
        let precision: String?
        if own.contains("approximate") {
            precision = "approximate"
            if let base, base != "approximate" {
                log("some masks are approximate: the sample's precision is approximate, not \(base)")
            }
        } else {
            // every mask saying exact needs no sample value
            precision = base ?? (own.allSatisfy { $0 == "exact" } ? "exact" : nil)
        }
        // a mask without its own keeps `base` where the sample's value is another
        let maskPrecisions = own.map { $0 ?? (base == precision ? nil : base) }
        let report = try IngestChecks.run(
            submission, precision: base, requirePrecision: true,
            corpusHashes: CorpusHashes.load(root: root))
        for finding in report.findings { log(finding.line) }
        if !report.hardFailures.isEmpty {
            guard force else {
                throw CorpusError("\(id) not accepted: \(report.hardFailures.count) hard check "
                    + "failure(s); --force overrides")
            }
            log("--force: accepting despite \(report.hardFailures.count) hard check failure(s)")
        }

        // the same footage as a corpus sample is one scene: it takes that sample's group and split
        var sceneGroup = submission.sceneGroup
        if !separateGroup {
            let known = report.duplicateOf.compactMap { entry in
                manifest.samples.first { $0.id == entry.key }.map { (sample: $0, frames: entry.value) }
            }
            // most matching frames; a tie goes to the lowest id
            if let original = known.min(by: {
                $0.frames != $1.frames ? $0.frames > $1.frames : $0.sample.id < $1.sample.id
            })?.sample {
                sceneGroup = original.sceneGroup
                log("same footage as \(original.id): scene group \(sceneGroup) (\(original.split))")
            }
        }

        let reduced = try writeReducedFrames(submission, decodable: Set(report.frameBits.keys))

        guard var json = try JSONSerialization.jsonObject(with: submission.json) as? [String: Any] else {
            throw CorpusError("submission.json is not a JSON object")
        }
        var seen = Set<String>()
        let maskTags = submission.masks.flatMap { $0.tags ?? [] }
        let allTags = (details == nil ? submission.tags + maskTags + tags : maskTags)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        if var entries = json["masks"] as? [[String: Any]], entries.count == maskPrecisions.count {
            for (i, value) in maskPrecisions.enumerated() {
                if let value { entries[i]["precision"] = value }
                if let details { entries[i]["tags"] = details[i].tags }
            }
            json["masks"] = entries
        }
        json["precision"] = precision ?? NSNull()
        json["tags"] = allTags
        json["scene_group"] = sceneGroup
        let rewritten = try JSONSerialization.data(
            withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])

        // files missing under --force are left out: the loader fails on a listed file that is absent
        func sha(_ rel: String) throws -> String {
            try CorpusLoader.sha256Hex(path: submission.path(rel))
        }
        let frames = try submission.frames.filter { report.present.contains($0.file) }.map {
            CorpusManifestFrame(file: $0.file, sha256: try sha($0.file), index: $0.index, role: $0.role)
        }
        let masks = try zip(submission.masks, maskPrecisions)
            .filter { report.present.contains($0.0.file) }.map { mask, value in
                CorpusManifestMask(
                    file: mask.file, sha256: try sha(mask.file), appliesTo: mask.appliesTo,
                    precision: value, tags: mask.tags)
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
            newGroups: [sceneGroup], existing: groups)[sceneGroup]!
        let sample = CorpusManifestSample(
            id: id, kind: submission.kind, path: relative, sceneGroup: sceneGroup,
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
        accepted = true
        return sample
    }

    // MARK: - Neutral names

    /// A submission whose names have been replaced, and the way back.
    struct Neutralized {
        let submission: Submission
        let rollback: () -> Void
    }

    /// The scene group a user upload is filed under: `upload-` and 12 hex digits of the sha256 of
    /// the user's group. The same sequence always gets the same one, so its submissions still
    /// share a split; the user's folder name is not recoverable from it by reading.
    static func neutralGroup(_ group: String) -> String {
        let digest = SHA256.hash(data: Data(group.utf8)).map { String(format: "%02x", $0) }.joined()
        return "upload-" + digest.prefix(12)
    }

    /// For a `user-upload` submission: renames every listed file on disk to a neutral name
    /// (`frames/frame-0001.<ext>`, `masks/frame-0001.<ext>`, `interaction/frame-0001-band.<ext>`, ...),
    /// rewrites submission.json to match, replaces the scene group and the sequence name, and
    /// returns the reloaded submission. A copy in `masks-submitted/` follows its mask's new name. The bytes are untouched, so every sha256 stays valid.
    /// Anything else (the maintainer's own corpus) returns nil and keeps its names.
    static func neutralize(_ submission: Submission) throws -> Neutralized? {
        guard submission.source == "user-upload" else { return nil }
        guard var top = try JSONSerialization.jsonObject(with: submission.json) as? [String: Any] else {
            throw CorpusError("submission.json is not a JSON object")
        }
        var strings: [String: String] = [:]
        var moves: [(from: String, to: String)] = []
        var used = Set<String>()

        func safe(_ rel: String) throws {
            let parts = rel.split(separator: "/", omittingEmptySubsequences: false)
            guard !rel.isEmpty, !rel.hasPrefix("/"),
                  !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
                throw CorpusError("unsafe file path '\(rel)'")
            }
        }
        func move(_ from: String, folder: String, stem: String) throws {
            if strings[from] != nil { return }
            try safe(from)
            let ext = (from as NSString).pathExtension
            let suffix = ext.isEmpty ? "" : "." + ext
            var candidate = "\(folder)/\(stem)\(suffix)"
            var n = 1
            while !used.insert(candidate.lowercased()).inserted {
                n += 1
                candidate = "\(folder)/\(stem)-\(n)\(suffix)"
            }
            strings[from] = candidate
            moves.append((from, candidate))
        }

        var frameStems: [String: String] = [:]
        for (i, frame) in submission.frames.enumerated() {
            let stem = String(format: "frame-%04d", i + 1)
            guard frameStems[frame.name] == nil else {
                throw CorpusError("two frames are named '\(frame.name)'")
            }
            frameStems[frame.name] = stem
            let ext = (frame.name as NSString).pathExtension
            strings[frame.name] = stem + (ext.isEmpty ? "" : "." + ext)
            try move(frame.file, folder: Submission.isReducedOnly(frame.file) ? Submission.reducedFolder
                : "frames", stem: stem)
        }
        func maskFiles(_ key: String, folder: String) throws {
            guard let list = top[key] as? [[String: Any]] else { return }
            for (i, entry) in list.enumerated() {
                guard let file = entry["file"] as? String else { continue }
                let stem = (entry["applies_to"] as? String).flatMap { frameStems[$0] }
                    ?? String(format: "mask-%04d", i + 1)
                try move(file, folder: folder, stem: stem)
            }
        }
        try maskFiles("masks", folder: "masks")
        try maskFiles("auto_mask", folder: "auto-masks")
        for (i, entry) in (top["interaction"] as? [[String: Any]] ?? []).enumerated() {
            let stem = (entry["frame"] as? String).flatMap { frameStems[$0] }
                ?? String(format: "record-%04d", i + 1)
            for (key, tail) in [("band", "band"), ("first_mask", "first")] {
                if let file = (entry[key] as? [String: Any])?["file"] as? String {
                    try move(file, folder: Submission.interactionFolder, stem: stem + "-" + tail)
                }
            }
        }

        func rewrite(_ value: Any) -> Any {
            if let text = value as? String { return strings[text] ?? text }
            if let list = value as? [Any] { return list.map(rewrite) }
            if let object = value as? [String: Any] { return object.mapValues(rewrite) }
            return value
        }
        top = rewrite(top) as? [String: Any] ?? top
        let group = neutralGroup(submission.sceneGroup)
        top["scene_group"] = group
        var sequence = top["sequence"] as? [String: Any] ?? [:]
        sequence["name"] = group
        top["sequence"] = sequence
        let data = try JSONSerialization.data(
            withJSONObject: top, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])

        // a mask revised before accepting has its submitted copy under the same, user's, name
        let submitted = moves.compactMap { pair -> (from: String, to: String)? in
            guard pair.from.hasPrefix("masks/"), pair.to.hasPrefix("masks/") else { return nil }
            let folder = Submission.submittedMasksFolder
            return ("\(folder)/" + pair.from.dropFirst("masks/".count),
                    "\(folder)/" + pair.to.dropFirst("masks/".count))
        }
        moves += submitted

        let directory = submission.directory
        try relocate(moves, in: directory)
        let jsonURL = URL(fileURLWithPath: submission.path("submission.json"))
        let original = submission.json
        let reversed = moves.map { (from: $0.to, to: $0.from) }
        func rollback() {
            try? relocate(reversed, in: directory)
            try? original.write(to: jsonURL, options: .atomic)
        }
        do {
            try data.write(to: jsonURL, options: .atomic)
            let reloaded = try Submission.load(directory: directory, id: submission.id)
            return Neutralized(submission: reloaded, rollback: rollback)
        } catch {
            rollback()
            throw error
        }
    }

    /// Moves each existing `from` to `to` (under `directory`) through temporary names, so that a
    /// name may be both a source and a target; undoes what it did when one move fails.
    private static func relocate(_ pairs: [(from: String, to: String)], in directory: String) throws {
        let fm = FileManager.default
        func path(_ rel: String) -> String { (directory as NSString).appendingPathComponent(rel) }
        func exists(_ rel: String) -> Bool { (try? fm.attributesOfItem(atPath: path(rel))) != nil }
        let present = pairs.filter { exists($0.from) }
        let sources = Set(present.map { $0.from.lowercased() })
        for pair in present where exists(pair.to) && !sources.contains(pair.to.lowercased()) {
            throw CorpusError("\(pair.to) already exists")
        }
        var staged: [(temp: String, pair: (from: String, to: String))] = []
        var finished: [(from: String, to: String)] = []
        do {
            for (i, pair) in present.enumerated() {
                let temp = ".neutral-\(i)"
                try fm.moveItem(atPath: path(pair.from), toPath: path(temp))
                staged.append((temp, pair))
            }
            for (temp, pair) in staged {
                try fm.createDirectory(
                    atPath: (path(pair.to) as NSString).deletingLastPathComponent,
                    withIntermediateDirectories: true)
                try fm.moveItem(atPath: path(temp), toPath: path(pair.to))
                finished.append(pair)
            }
        } catch {
            for (temp, pair) in staged {
                if finished.contains(where: { $0.from == pair.from }) {
                    try? fm.moveItem(atPath: path(pair.to), toPath: path(temp))
                }
                try? fm.createDirectory(
                    atPath: (path(pair.from) as NSString).deletingLastPathComponent,
                    withIntermediateDirectories: true)
                try? fm.moveItem(atPath: path(temp), toPath: path(pair.from))
            }
            throw error
        }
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
