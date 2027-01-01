/*
 IngestReview.swift — Overlay PNGs and the HTML contact sheet for incoming submissions.

 Writes overlay PNGs in <base>/<id>/review/ and the sheet <base>/review.html, where <base> is <root>/incoming unless
 another output directory is given. Nothing under corpus/ is written.
*/

import Foundation
import StarCore
import StarCppBridge

struct ReviewRow {
    var id: String
    var kind = ""
    var listedFrames = 0
    var sequenceFrames: Int?
    var format = ""
    var sceneGroup = ""
    var precision = ""
    var notes = ""
    var importProblems: [String] = []
    var findings: [String] = []
    /// Relative to the sheet.
    var images: [String] = []
}

enum IngestReview {
    /// Reviews every submission under `<root>/incoming` and returns the rows written to the sheet.
    /// With `only`, reviews that one submission: its overlays are written, its findings and one
    /// `overlay: <path>` line per image are logged, and the sheet is left as it is.
    @discardableResult
    static func run(
        root: String, out: String? = nil, only: String? = nil,
        log: (String) -> Void = { print($0) }
    ) throws -> [ReviewRow] {
        let fm = FileManager.default
        let incoming = (root as NSString).appendingPathComponent("incoming")
        guard Submission.isRealDirectory(incoming) else {
            throw CorpusError("No incoming directory at \(incoming) (\(CorpusLoader.hint))")
        }
        // throws before anything is written when the id is unsafe or unknown
        if let only { _ = try Submission.directory(root: root, id: only) }
        let base = out ?? incoming
        try fm.createDirectory(atPath: base, withIntermediateDirectories: true)
        let ids = try only.map { [$0] } ?? fm.contentsOfDirectory(atPath: incoming).sorted().filter {
            !$0.hasPrefix(".")
                && Submission.isRealDirectory((incoming as NSString).appendingPathComponent($0))
        }
        let corpusHashes = CorpusHashes.load(root: root)
        var rows: [ReviewRow] = []
        for id in ids {
            let row = review(id: id, root: root, base: base, corpusHashes: corpusHashes)
            rows.append(row)
            log("\(id): " + (row.findings.isEmpty ? "ok" : "\n  " + row.findings.joined(separator: "\n  ")))
        }
        if only != nil {
            for image in rows.flatMap(\.images) {
                log("overlay: " + (base as NSString).appendingPathComponent(image))
            }
            return rows
        }
        let sheet = (base as NSString).appendingPathComponent("review.html")
        try Data(html(rows).utf8).write(to: URL(fileURLWithPath: sheet), options: .atomic)
        log("\(rows.count) submission(s); contact sheet: \(sheet)")
        return rows
    }

    /// Never throws: a broken submission becomes a row saying why.
    private static func review(
        id: String, root: String, base: String, corpusHashes: [String: [PerceptualHash]]
    ) -> ReviewRow {
        var row = ReviewRow(id: id)
        do {
            let submission = try Submission.load(
                directory: Submission.directory(root: root, id: id), id: id)
            row.kind = submission.kind
            row.listedFrames = submission.frames.count
            row.sequenceFrames = submission.sequenceFrameCount
            row.sceneGroup = submission.sceneGroup
            row.precision = submission.precision ?? "unreviewed"
            row.notes = submission.notes
            row.importProblems = submission.importProblems

            let folder = ((base as NSString).appendingPathComponent(id) as NSString)
                .appendingPathComponent("review")
            // removes a symlink itself, never its target
            try? FileManager.default.removeItem(atPath: folder)
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

            let wanted = overlayFrames(submission)
            var used = Set<String>()
            let report = try IngestChecks.run(
                submission, precision: submission.precision, requirePrecision: false,
                corpusHashes: corpusHashes
            ) { frame, image, views in
                for view in views {
                    guard wanted[view.maskIndex]?.contains(frame.name) == true else { continue }
                    var name = Submission.stem(frame.file)
                    if used.contains(name) { name += "-mask\(view.maskIndex)" }
                    used.insert(name)
                    name += ".png"
                    try writeOverlay(
                        image: image, view: view,
                        to: (folder as NSString).appendingPathComponent(name))
                    row.images.append("\(id)/review/\(name)")
                }
            }
            row.findings = report.findings.map(\.line)
            // review.py reads this for Horizon Review; the corpus never does
            let findings = try JSONSerialization.data(
                withJSONObject: [
                    "findings": row.findings, "duplicate_of": report.duplicateOf,
                    "first_fit": firstFit(submission),
                ] as [String: Any],
                options: [.prettyPrinted, .sortedKeys])
            try findings.write(
                to: URL(fileURLWithPath: (folder as NSString).appendingPathComponent("findings.json")),
                options: .atomic)
            let formats = Set(submission.frames.compactMap { frame in
                report.frameBits[frame.file].map {
                    "\((frame.file as NSString).pathExtension.lowercased()) \($0)-bit"
                }
            })
            row.format = formats.sorted().joined(separator: ", ")
        } catch {
            row.findings.append("ERROR: \(error)")
        }
        return row
    }

    /// How far the first mask star showed was from the painted one, per interaction record whose
    /// frame has a painted mask. Scored by `CorpusScoring.score`, as corpus-eval's `first-fit` row is,
    /// with the first mask resized to the painted mask's size. A record with an unreadable mask is
    /// left out; the checks report those.
    static func firstFit(_ submission: Submission) -> [[String: Any]] {
        func mask(_ rel: String) -> SkyMask? {
            PixelatedImage(filename: submission.path(rel)).flatMap { try? SkyMask(image: $0) }
        }
        var out: [[String: Any]] = []
        for record in submission.interaction.sorted(by: { $0.frame < $1.frame }) {
            guard let frame = submission.frames.first(where: { $0.name == record.frame }),
                  let entry = submission.masks.first(where: { $0.applies(to: frame) }),
                  let painted = mask(entry.file),
                  let first = mask(record.firstMask.file) else { continue }
            let precision = (entry.precision ?? submission.precision)
                .flatMap(Precision.init(rawValue:)) ?? .unreviewed
            let metrics = CorpusScoring.score(
                detected: first.resized(width: painted.width, height: painted.height),
                painted: painted, precision: precision)
            var row: [String: Any] = [
                "frame": record.frame, "star_version": record.starVersion, "method": record.method,
            ]
            for (key, value) in metrics where key != "signed_mean_pct" && key != "sky_iou" {
                row[key] = value
            }
            out.append(row)
        }
        return out
    }

    /// Frame names to draw, per mask index. Moving: each mask's frame. Stationary: the frame
    /// painted on, plus the first, middle and last.
    static func overlayFrames(_ submission: Submission) -> [Int: Set<String>] {
        var out: [Int: Set<String>] = [:]
        let frames = submission.frames
        for (i, mask) in submission.masks.enumerated() {
            let applicable = frames.filter { mask.applies(to: $0) }
            guard let first = applicable.first, let last = applicable.last else { continue }
            if submission.kind == "moving" {
                out[i] = [first.name]
            } else {
                out[i] = Set(mask.paintedOn + [first.name, applicable[applicable.count / 2].name, last.name])
            }
        }
        return out
    }

    /// The frame at long edge 1600, auto-levelled, with the mask boundary drawn in green,
    /// notch columns marked red and dark-sky columns blue.
    static func writeOverlay(image: PixelatedImage, view: FrameMaskView, to path: String) throws {
        let size = IngestImage.fit(
            width: image.width, height: image.height, longEdge: IngestImage.previewLongEdge)
        var mat = image.mat
        if size.width != image.width || size.height != image.height {
            guard let scaled = mat.downScale(to: UInt(size.width), height: UInt(size.height)) else {
                throw CorpusError("Cannot downscale for \(path)")
            }
            mat = scaled
        }
        guard let shown = mat.ensureEightBit(stretched: true).flatMap({ PixelatedImage(mat: $0) }),
              case .eightBit(let source) = shown.imageData else {
            throw CorpusError("Cannot convert for \(path)")
        }
        let w = size.width, h = size.height
        let channels = shown.componentsPerPixel
        var pixels = [UInt8](repeating: 0, count: w * h * 3)  // BGR
        for i in 0..<(w * h) {
            for c in 0..<3 { pixels[i * 3 + c] = source[i * channels + (channels >= 3 ? c : 0)] }
        }

        // a band around the mask edge and a strip along the bottom, so the frame stays visible
        let preview = view.info.preview
        let band = max(4, h / 25), strip = max(2, h / 80)
        func tint(_ columns: [Int], _ colour: [Int]) {
            for x in Set(columns.map { $0 * w / view.info.width }) where x < w {
                let source = min(view.info.width - 1, x * view.info.width / w)
                let edge = view.info.line[source] * h / view.info.height
                for y in 0..<h where abs(y - edge) <= band || y >= h - strip {
                    let o = (y * w + x) * 3
                    for c in 0..<3 { pixels[o + c] = UInt8((2 * Int(pixels[o + c]) + colour[c]) / 3) }
                }
            }
        }
        tint(view.info.notches.flatMap { Array($0) }, [0, 0, 255])
        tint(view.darkColumns, [255, 64, 0])

        // a mask of another size is stretched over the frame, so the mismatch is visible
        func sky(_ x: Int, _ y: Int) -> Bool {
            preview.sky[(y * preview.height / h) * preview.width + x * preview.width / w]
        }
        for y in 0..<h {
            for x in 0..<w {
                let here = sky(x, y)
                if (x + 1 < w && sky(x + 1, y) != here) || (y + 1 < h && sky(x, y + 1) != here) {
                    let o = (y * w + x) * 3
                    pixels[o] = 0
                    pixels[o + 1] = 255
                    pixels[o + 2] = 0
                }
            }
        }

        let written = pixels.withUnsafeMutableBytes { bytes in
            // takeOwnership: true is the variant that copies the buffer
            MatWrapper(
                width: w, height: h,
                cvType: MatWrapper.cvType(forBitsPerComponent: 8, componentsPerPixel: 3),
                bytesPerRow: w * 3, data: bytes.baseAddress!, takeOwnership: true)
        }.write(to: path)
        guard written else { throw CorpusError("Cannot write \(path)") }
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    static func html(_ rows: [ReviewRow]) -> String {
        let allowed = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._/")
        func list(_ items: [String]) -> String {
            items.map { "<div>\(escape($0))</div>" }.joined()
        }
        let body = rows.map { row in
            let images = row.images.map { path -> String in
                let url = path.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
                return "<a href=\"\(url)\"><img src=\"\(url)\" loading=\"lazy\" alt=\"\(escape(path))\"></a>"
            }.joined()
            let frames = "\(row.listedFrames)" + (row.sequenceFrames.map { " of \($0)" } ?? "")
            let cells = [
                escape(row.id), escape(row.kind), escape(frames), escape(row.format),
                escape(row.sceneGroup), escape(row.precision), escape(row.notes),
                list(row.importProblems),
                row.findings.isEmpty ? "ok" : list(row.findings),
            ].map { "<td>\($0)</td>" }.joined()
            return "<tr>\(cells)</tr>\n<tr><td colspan=\"9\" class=\"images\">\(images)</td></tr>"
        }.joined(separator: "\n")
        let headings = ["id", "kind", "frames", "format", "scene group", "precision", "notes",
                        "import problems", "checks"].map { "<th>\($0)</th>" }.joined()
        return """
        <!doctype html>
        <html><head><meta charset="utf-8"><title>horizon corpus: incoming</title>
        <style>
        body { font-family: -apple-system, sans-serif; background: #111; color: #ddd; }
        table { border-collapse: collapse; width: 100%; }
        th, td { border: 1px solid #444; padding: 4px 8px; text-align: left; vertical-align: top; }
        .images img { width: 400px; margin: 2px; }
        </style></head><body>
        <h1>horizon corpus: \(rows.count) incoming</h1>
        <p>green: mask edge; red (at the edge and bottom): rectangular notches; blue: dark pixels in the sky</p>
        <table>
        <tr>\(headings)</tr>
        \(body)
        </table>
        </body></html>

        """
    }
}
