/*
 IngestRevise.swift — Replace one mask of a submission waiting in incoming/.

 submission.json lists each mask with a sha256 that the checks require, so the mask and its sha are
 replaced together. The submitted mask is kept in masks-submitted/.
*/

import Foundation
import StarCore
import StarCppBridge

enum IngestRevise {
    enum Source {
        /// An image to threshold into the new mask.
        case image(String)
        /// The mask as submitted.
        case submitted
    }

    static let losslessExtensions: Set<String> = ["tif", "tiff", "png"]

    /// Renames `from` over `to`.
    static func rename(_ from: String, over to: String) throws {
        guard Foundation.rename(from, to) == 0 else {
            throw CorpusError("Cannot write \(to): \(String(cString: strerror(errno)))")
        }
    }

    /// Replaces the listed mask `mask` of `incoming/<id>`, then reviews the submission again.
    /// `replace` moves a finished temporary file into place.
    static func run(
        id: String, root: String, mask: String, source: Source,
        replace: (String, String) throws -> Void = { try rename($0, over: $1) },
        log: (String) -> Void = { print($0) }
    ) throws {
        let fm = FileManager.default
        let submission = try Submission.load(
            directory: Submission.directory(root: root, id: id), id: id)
        guard submission.masks.contains(where: { $0.file == mask }) else {
            throw CorpusError("\(mask) is not a mask listed in submission.json")
        }
        let parts = mask.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, parts[0] == "masks" else {
            throw CorpusError("\(mask) is not in masks/")
        }
        guard fm.fileExists(atPath: submission.path("review/findings.json")) else {
            throw CorpusError("review/findings.json is missing: the drain has not finished with \(id)")
        }

        func type(_ path: String) -> FileAttributeType? {
            (try? fm.attributesOfItem(atPath: path))?[.type] as? FileAttributeType
        }
        let folder = submission.path(Submission.submittedMasksFolder)
        let backup = (folder as NSString).appendingPathComponent(parts[1])
        if type(folder) != nil, type(folder) != .typeDirectory {
            throw CorpusError("\(folder) is not a folder")
        }
        if type(backup) != nil, type(backup) != .typeRegular {
            throw CorpusError("\(backup) is not a file")
        }

        let maskPath = submission.path(mask)
        let jsonPath = submission.path("submission.json")
        guard let oldMask = fm.contents(atPath: maskPath) else {
            throw CorpusError("Cannot read \(mask)")
        }

        let ext = (mask as NSString).pathExtension
        let unique = UUID().uuidString
        let maskTemp = submission.path("masks/.revise-\(unique).\(ext)")
        let jsonTemp = submission.path(".revise-\(unique).json")
        defer {
            try? fm.removeItem(atPath: maskTemp)
            try? fm.removeItem(atPath: jsonTemp)
        }

        switch source {
        case .image(let image):
            guard losslessExtensions.contains(ext.lowercased()) else {
                throw CorpusError("\(mask) cannot be rewritten without loss: only tif, tiff and png")
            }
            try writeMask(from: image, sizedLike: maskPath, to: maskTemp)
        case .submitted:
            guard let submitted = fm.contents(atPath: backup) else {
                throw CorpusError("\(mask) has no submitted copy: it was not revised")
            }
            try submitted.write(to: URL(fileURLWithPath: maskTemp))
        }

        let sha = try CorpusLoader.sha256Hex(path: maskTemp)
        guard var json = try JSONSerialization.jsonObject(with: submission.json) as? [String: Any],
              var masks = json["masks"] as? [[String: Any]] else {
            throw CorpusError("submission.json is not a JSON object with masks")
        }
        for i in masks.indices where masks[i]["file"] as? String == mask {
            masks[i]["sha256"] = sha
        }
        json["masks"] = masks
        try JSONSerialization.data(
            withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ).write(to: URL(fileURLWithPath: jsonTemp))

        // the submitted mask is copied once; later revisions leave that copy alone
        let madeFolder = type(folder) == nil
        let madeBackup = type(backup) == nil
        do {
            if madeBackup {
                try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
                try oldMask.write(to: URL(fileURLWithPath: backup), options: .atomic)
            }
            try replace(maskTemp, maskPath)
            do {
                try replace(jsonTemp, jsonPath)
            } catch {
                try oldMask.write(to: URL(fileURLWithPath: maskPath), options: .atomic)
                throw error
            }
        } catch {
            // keep the copy if the old mask could not be put back
            if madeBackup, fm.contents(atPath: maskPath) == oldMask {
                try? fm.removeItem(atPath: madeFolder ? folder : backup)
            }
            throw error
        }

        try IngestReview.run(root: root, only: id, log: log)
    }

    /// Writes `source`, which must be the size of the mask at `current`, as an 8-bit mask of 0
    /// (ground) and 255 (sky), thresholded at half its stored range as the checks read it.
    private static func writeMask(from source: String, sizedLike current: String, to path: String) throws {
        guard let present = IngestImage.load(current) else {
            throw CorpusError("Cannot decode the present mask")
        }
        guard let image = IngestImage.load(source) else {
            throw CorpusError("Cannot decode \(source)")
        }
        let w = image.width, h = image.height
        guard w == present.width, h == present.height else {
            throw CorpusError("\(source) is \(w)x\(h), the mask is \(present.width)x\(present.height)")
        }
        var pixels = [UInt8](repeating: 0, count: w * h)
        var sky = 0
        for y in 0..<h {
            for x in 0..<w where IngestImage.level(image, x: x, y: y) > 127 {
                pixels[y * w + x] = 255
                sky += 1
            }
        }
        guard sky > 0, sky < w * h else {
            throw CorpusError("\(source) is all \(sky == 0 ? "ground" : "sky")")
        }
        let written = pixels.withUnsafeMutableBytes { bytes in
            // takeOwnership: true is the variant that copies the buffer
            MatWrapper(
                width: w, height: h,
                cvType: MatWrapper.cvType(forBitsPerComponent: 8, componentsPerPixel: 1),
                bytesPerRow: w, data: bytes.baseAddress!, takeOwnership: true)
        }.write(to: path)
        guard written else { throw CorpusError("Cannot write \(path)") }
    }
}
