import XCTest
@testable import StarCore

final class LabelledOutlierTableTests: XCTestCase {

    private var width: Int { LabelledOutlierTable.rowWidth }

    private func featureRow(id: Double, base: Double = 1) -> [Double] {
        [id] + (0..<(width - 1)).map { base + Double($0) }
    }

    func testHeaderNamesIdentityThenFeaturesInWrittenOrder() {
        let cols = LabelledOutlierTable.header.components(separatedBy: ",")
        XCTAssertEqual(Array(cols.prefix(5)), ["sequence", "frame", "group", "label", "source"])
        XCTAssertEqual(Array(cols.dropFirst(5)),
                       OutlierGroup.decisionTreeValueTypes.map { $0.rawValue })
        XCTAssertEqual(cols.count, 40)
        XCTAssertEqual(cols[5 + 25], "linePixelScore")
    }

    func testEveryFeatureRowComesOutOnceWithItsIdentity() {
        let rows = [featureRow(id: 7, base: 1), featureRow(id: 9, base: 100)]
        let r = LabelledOutlierTable.rows(sequence: "seq", frame: 12, featureRows: rows,
                                          decisions: [7: .userSelected(true)])
        XCTAssertEqual(r.dropped, 0)
        XCTAssertEqual(r.rows.count, 2)
        XCTAssertEqual(r.rows[0].sequence, "seq")
        XCTAssertEqual(r.rows[0].frame, 12)
        XCTAssertEqual(r.rows[0].group, 7)
        XCTAssertEqual(r.rows[0].label, 1)
        XCTAssertEqual(r.rows[0].source, "user")
        XCTAssertEqual(r.rows[0].values, Array(rows[0].dropFirst()))
        XCTAssertEqual(r.rows[1].group, 9)
        XCTAssertEqual(r.rows[1].values, Array(rows[1].dropFirst()))
        XCTAssertEqual(LabelledOutlierTable.line(for: r.rows[0]).components(separatedBy: ",").count, 40)
    }

    func testSourceAndLabelFollowTheDecision() {
        let rows = [featureRow(id: 1), featureRow(id: 2), featureRow(id: 3), featureRow(id: 4)]
        let r = LabelledOutlierTable.rows(
          sequence: "s", frame: 0, featureRows: rows,
          decisions: [1: .fromClassifier(1), 2: .fromClassifier(-1), 3: .userSelected(false)]).rows
        XCTAssertEqual(r.map { $0.source }, ["classifier", "classifier", "user", "none"])
        XCTAssertEqual(r.map { $0.label }, [1, 0, 0, 0])
    }

    func testRowsOfTheWrongWidthAreDroppedAndCounted() {
        let text = (featureRow(id: 5).map { "\($0)" }.joined(separator: ","))
          + "\n1,2,3\n" // short row, then a trailing newline
        let parsed = LabelledOutlierTable.parseFeatureRows(text)
        XCTAssertEqual(parsed.count, 3)
        let r = LabelledOutlierTable.rows(sequence: "s", frame: 0, featureRows: parsed, decisions: [:])
        XCTAssertEqual(r.rows.count, 1)
        XCTAssertEqual(r.dropped, 2)
    }

    func testWalksASequenceDirectoryInFrameOrder() throws {
        let fm = FileManager.default
        let tmp = NSTemporaryDirectory() + "labelled-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: tmp) }
        let seq = "\(tmp)/mySeq"
        let outliers = "\(seq)-outliers"
        func make(_ frame: String, id: Double, features: Bool = true, paint: Bool = true,
                  wrongNames: Bool = false) throws {
            let dir = "\(outliers)/\(frame)"
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            if features {
                let csv = featureRow(id: id).map { "\($0)" }.joined(separator: ",") + "\n"
                try csv.write(toFile: "\(dir)/\(CondensedOutlierGroupValueMatrix.outlierDataFilename)",
                              atomically: true, encoding: .utf8)
            }
            if paint {
                let d: [UInt16: RemoveReason] = [UInt16(id): .userSelected(true)]
                try JSONEncoder().encode(d).write(
                  to: URL(fileURLWithPath: "\(dir)/\(OutlierGroups.outlierGroupPaintJsonFilename)"))
            }
            if wrongNames {
                try "wrong,names\n".write(toFile: "\(dir)/types.csv", atomically: true, encoding: .utf8)
            }
        }
        try make("10", id: 10, wrongNames: true)
        try make("2", id: 2)
        try make("30", id: 30)          // past lastFrame
        try make("4", id: 4, paint: false)
        try make("5", id: 5, features: false)
        try make("notes", id: 6)

        let out = "\(tmp)/out.csv"
        XCTAssertTrue(fm.createFile(atPath: out, contents: nil))
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: out))
        let counts = try LabelledOutlierTable.append(sequenceDirectory: seq, lastFrame: 20, to: handle)
        try handle.close()

        XCTAssertEqual(counts.framesRead, 2)
        XCTAssertEqual(counts.rowsWritten, 2)
        XCTAssertEqual(counts.rowsDropped, 2) // each file's trailing newline is a one-value row
        XCTAssertEqual(counts.framesSkipped, 2)
        let lines = try String(contentsOfFile: out, encoding: .utf8)
          .components(separatedBy: "\n").filter { !$0.isEmpty }
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].hasPrefix("mySeq,2,2,1,user,"), lines[0])
        XCTAssertTrue(lines[1].hasPrefix("mySeq,10,10,1,user,"), lines[1])
    }

    func testNonFiniteValuesSurvive() {
        var values = featureRow(id: 3)
        values[1] = .nan
        values[2] = .infinity
        values[3] = -.infinity
        let r = LabelledOutlierTable.rows(sequence: "s", frame: 1, featureRows: [values], decisions: [:])
        let line = LabelledOutlierTable.line(for: r.rows[0])
        XCTAssertTrue(line.contains("nan"))
        XCTAssertTrue(line.contains("inf"))
        let cells = line.components(separatedBy: ",")
        let parsed = [3.0] + cells.dropFirst(5).map { Double($0)! }
        let reparsed = LabelledOutlierTable.parseFeatureRows(cells.dropFirst(5).joined(separator: ","))[0]
        XCTAssertEqual(reparsed.count, parsed.count - 1)
        XCTAssertTrue(reparsed[0].isNaN)
        XCTAssertEqual(reparsed[1], .infinity)
        XCTAssertEqual(reparsed[2], -.infinity)
        XCTAssertTrue(parsed[1].isNaN)
        XCTAssertEqual(parsed[2], .infinity)
        XCTAssertEqual(parsed[3], -.infinity)
    }
}
