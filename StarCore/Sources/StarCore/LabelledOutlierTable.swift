import Foundation

/// One table of labelled outlier feature rows that keeps where each row came from:
/// sequence, frame and blob id, then label, source and the feature values.
/// The core (header, rows, line) does no I/O; `append` walks a sequence's outliers directory.
public enum LabelledOutlierTable {

    public static let identityColumns = ["sequence", "frame", "group", "label", "source"]

    /// a feature row is the blob id followed by one value per feature
    public static var rowWidth: Int { OutlierGroup.decisionTreeValueTypes.count + 1 }

    public static var header: String {
        (identityColumns + OutlierGroup.decisionTreeValueTypes.map { $0.rawValue })
          .joined(separator: ",")
    }

    public struct Row: Equatable {
        public let sequence: String
        public let frame: Int
        public let group: Int
        public let label: Int
        public let source: String
        public let values: [Double]

        public static func == (lhs: Row, rhs: Row) -> Bool {
            lhs.sequence == rhs.sequence && lhs.frame == rhs.frame && lhs.group == rhs.group
              && lhs.label == rhs.label && lhs.source == rhs.source
              && lhs.values.count == rhs.values.count
              && zip(lhs.values, rhs.values).allSatisfy { $0 == $1 || ($0.isNaN && $1.isNaN) }
        }
    }

    public struct Counts: Equatable {
        public var framesRead = 0
        public var rowsWritten = 0
        public var rowsDropped = 0
        public var framesSkipped = 0
        public init() {}
        public mutating func add(_ other: Counts) {
            framesRead += other.framesRead
            rowsWritten += other.rowsWritten
            rowsDropped += other.rowsDropped
            framesSkipped += other.framesSkipped
        }
    }

    /// Returns the labelled rows, and how many feature rows were dropped for having
    /// the wrong number of values.
    public static func rows(sequence: String,
                            frame: Int,
                            featureRows: [[Double]],
                            decisions: [UInt16: RemoveReason]) -> (rows: [Row], dropped: Int)
    {
        var out: [Row] = []
        var dropped = 0
        for featureRow in featureRows {
            guard featureRow.count == rowWidth else { dropped += 1; continue }
            let idDouble = featureRow[0]
            guard idDouble.isFinite, idDouble >= 0, idDouble <= Double(UInt16.max) else {
                dropped += 1
                continue
            }
            let id = UInt16(idDouble)
            var label = 0
            var source = "none"
            if let reason = decisions[id] {
                label = reason.willRemove ? 1 : 0
                switch reason {
                case .userSelected: source = "user"
                case .fromClassifier: source = "classifier"
                }
            }
            out.append(Row(sequence: sequence, frame: frame, group: Int(id), label: label,
                           source: source, values: Array(featureRow.dropFirst())))
        }
        return (out, dropped)
    }

    public static func line(for row: Row) -> String {
        let head = "\(row.sequence),\(row.frame),\(row.group),\(row.label),\(row.source)"
        return ([head] + row.values.map { "\($0)" }).joined(separator: ",")
    }

    /// Parses a feature file: one row per line, doubles separated by commas.
    /// A trailing newline yields a one-value row, which `rows` drops.
    public static func parseFeatureRows(_ text: String) -> [[Double]] {
        text.components(separatedBy: "\n").map { line in
            line.components(separatedBy: ",").map {
                Double($0.trimmingCharacters(in: .whitespaces)) ?? NSString(string: $0).doubleValue
            }
        }
    }

    /// Walks `<sequenceDirectory>-outliers/<frame>/` in ascending frame order and appends
    /// one line per labelled row to `handle`.
    public static func append(sequenceDirectory: String,
                              lastFrame: Int? = nil,
                              to handle: FileHandle) throws -> Counts
    {
        var counts = Counts()
        let sequence = (sequenceDirectory as NSString).lastPathComponent
        let outliers = "\(sequenceDirectory)-outliers"
        let fm = FileManager.default
        let entries = try fm.contentsOfDirectory(atPath: outliers)
        var frames: [Int] = []
        for entry in entries {
            guard !entry.isEmpty, entry.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let frame = Int(entry) else { continue }
            frames.append(frame)
        }
        frames.sort()
        for frame in frames {
            if let lastFrame, frame > lastFrame { continue }
            let dir = "\(outliers)/\(frame)"
            let featurePath = "\(dir)/\(CondensedOutlierGroupValueMatrix.outlierDataFilename)"
            let paintPath = "\(dir)/\(OutlierGroups.outlierGroupPaintJsonFilename)"
            guard fm.fileExists(atPath: featurePath), fm.fileExists(atPath: paintPath) else {
                counts.framesSkipped += 1
                continue
            }
            let decisions = try JSONDecoder().decode(
              [UInt16: RemoveReason].self, from: Data(contentsOf: URL(fileURLWithPath: paintPath)))
            let text = String(decoding: try Data(contentsOf: URL(fileURLWithPath: featurePath)),
                              as: UTF8.self)
            let result = rows(sequence: sequence, frame: frame,
                              featureRows: parseFeatureRows(text), decisions: decisions)
            var chunk = ""
            for row in result.rows { chunk += line(for: row) + "\n" }
            try handle.write(contentsOf: Data(chunk.utf8))
            counts.framesRead += 1
            counts.rowsWritten += result.rows.count
            counts.rowsDropped += result.dropped
        }
        return counts
    }
}
