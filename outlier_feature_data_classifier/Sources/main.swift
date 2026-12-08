import Foundation
import ArgumentParser
import StarCore

// a utility that takes outlier_data.csv files and categorizes them by paintability
// with a OutlierGroupPaintData.json file
@main
struct Main: AsyncParsableCommand {

    @Option(name: .shortAndLong, help:"""
        The outlier dirname containing a list of numerically named dirs for each frame.
        This utility makes sure that there is a y axis outlier image in each dir that
        has an outliers.tiff
        """)
    var validatedSequenceJsonFilename: String

    @Option(help: """
        A directory to write labelled.csv into: every feature row of every sequence, with its
        sequence, frame, blob id, label and source.
        """)
    var output: String?

    mutating func run() async throws {

        /*
         read the validated sequence json filename

         for each sequence

         for each frame

         if we have both OutlierGroupPaintData.json and outlier_data.csv,

         then rm any existing positive_data.csv and negative_data.csv

         for each outlier group in outlier_data.csv,

         determine paintability with json file, and write to existing csv file
         
         */
        
        if FileManager.default.fileExists(atPath: validatedSequenceJsonFilename) {
            let sequences = try await readRawJson(fromJsonFilename: validatedSequenceJsonFilename)
            if let sequences = sequences as? [String: Any] {
                let ranges = sequences["ranges"] as? [String: Any] ?? [:]
                var all: [(path: String, name: String)] = []
                for (dirname, dirlist) in sequences {
                    if dirname.starts(with: "/") {
                        if let dirlist = dirlist as? [String] {
                            for sequence in dirlist {
                                all.append((path: "\(dirname)/\(sequence)", name: sequence))
                            }
                        }
                    }
                }
                all.sort { $0.name < $1.name }

                var handle: FileHandle? = nil
                if let output {
                    try FileManager.default.createDirectory(atPath: output,
                                                            withIntermediateDirectories: true)
                    let path = "\(output)/labelled.csv"
                    FileManager.default.createFile(
                      atPath: path, contents: Data((LabelledOutlierTable.header + "\n").utf8))
                    let h = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
                    try h.seekToEnd()
                    handle = h
                }
                var total = LabelledOutlierTable.Counts()
                for (path, name) in all {
                    if !FileManager.default.fileExists(atPath: "\(path)-outliers") {
                        print("no outliers directory for \(path), skipping")
                        continue
                    }
                    try await process(sequence: path)
                    if let handle {
                        var lastFrame: Int? = nil
                        if let range = ranges[name] as? [String: Any],
                           let last = range["lastFrame"] as? Int { lastFrame = last }
                        let counts = try LabelledOutlierTable.append(
                          sequenceDirectory: path, lastFrame: lastFrame, to: handle)
                        print("\(name): \(counts.framesRead) frames read, \(counts.rowsWritten) rows written, "
                              + "\(counts.rowsDropped) rows dropped, \(counts.framesSkipped) frames skipped")
                        total.add(counts)
                    }
                }
                if let handle {
                    try handle.close()
                    print("total: \(total.framesRead) frames read, \(total.rowsWritten) rows written, "
                          + "\(total.rowsDropped) rows dropped, \(total.framesSkipped) frames skipped")
                }
            } else {
                print("Unable to parse validated sequences json")
            }
        } else {
            print("no file exists at \(validatedSequenceJsonFilename)")
        }
    }

    func process(sequence dirname: String) async throws {
        print("\(dirname)")

        let outliersDirname = "\(dirname)-outliers"
        let contents = try FileManager.default.contentsOfDirectory(atPath: outliersDirname)

        try await withLimitedThrowingTaskGroup(of: Void.self) { group in
            for frameIndex in contents where Int(frameIndex) != nil {
                try await group.addTask() {
                    let frameOutliersDirname = "\(outliersDirname)/\(frameIndex)"
                    try await process(frame: frameOutliersDirname)
                }
            }
            try await group.waitForAll()
        }
    }

    func process(frame dirname: String) async throws {
        print("categorizing feature data in \(dirname)")

        let paintDataJsonFilename = "\(dirname)/\(OutlierGroups.outlierGroupPaintJsonFilename)"
        let outlierDataCSVFilename = "\(dirname)/\(CondensedOutlierGroupValueMatrix.outlierDataFilename)"
        let positiveOutlierDataCSVFilename = "\(dirname)/positive_data.csv"
        let negativeOutlierDataCSVFilename = "\(dirname)/negative_data.csv"

        if FileManager.default.fileExists(atPath: paintDataJsonFilename) {
            let paintReasonMap: [UInt16:RemoveReason] =
              try await read(fromJsonFilename: paintDataJsonFilename)
            if FileManager.default.fileExists(atPath: outlierDataCSVFilename) {
                let allCSVData = try await readCSV(from: outlierDataCSVFilename)
                
                var positiveRows: [[Double]] = []
                var negativeRows: [[Double]] = []
                
                for csvRow in allCSVData {
                    // here we need to get the outlier id from the first double in the row
                    if csvRow.count == LabelledOutlierTable.rowWidth,
                       let outlierIdDouble = csvRow.first {
                        let outlierFeatureData = Array(csvRow.dropFirst())
                        let outlierId = UInt16(outlierIdDouble)
                        if let paintReason = paintReasonMap[outlierId] {
                            if paintReason.willRemove {
                                positiveRows.append(outlierFeatureData)
                            } else {
                                negativeRows.append(outlierFeatureData)
                            }
                        } else {
                            negativeRows.append(outlierFeatureData)
                        }
                    }
                }
                
                try writeCSV(positiveRows, to: positiveOutlierDataCSVFilename)
                try writeCSV(negativeRows, to: negativeOutlierDataCSVFilename)
            } else {
                print("cannot proceed: no file exists at \(outlierDataCSVFilename)")
            }
        } else {
            print("cannot proceed: no file exists at \(paintDataJsonFilename)")
        }
    }

    public func writeCSV(_ rows: [[Double]], to filename: String) throws {
        var outlierString = ""

        // write out outlier values file
        for values in rows {
            let line = values.map { "\($0)" }.joined(separator: ",")
            outlierString += line
            outlierString += "\n"
        }
        let outlierData = outlierString.data(using: .utf8)
        if FileManager.default.fileExists(atPath: filename) {
            try FileManager.default.removeItem(atPath: filename)
        }
        FileManager.default.createFile(atPath: filename,
                               contents: outlierData,
                               attributes: nil)
    }

    func read<T>(fromJsonFilename filename: String) async throws -> T where T: Decodable {
        let url = NSURL(fileURLWithPath: filename, isDirectory: false) as URL
        let (data, _) = try await URLSession.shared.data(for: URLRequest(url: url))
        return try JSONDecoder().decode(T.self, from: data)
    }

    func readRawJson(fromJsonFilename filename: String) async throws -> Any {
        let url = NSURL(fileURLWithPath: filename, isDirectory: false) as URL
        let (data, _) = try await URLSession.shared.data(for: URLRequest(url: url))
        return try JSONSerialization.jsonObject(with: data)
    }

    func readCSV(from filename: String) async throws -> [[Double]] {
        let url = NSURL(fileURLWithPath: filename, isDirectory: false)

        let (data, _) = try await URLSession.shared.data(for: URLRequest(url: url as URL))
        let allTestString = String(decoding: data, as: UTF8.self)
        return allTestString.components(separatedBy: "\n").map { line in
            return line.components(separatedBy: ",").map { NSString(string: $0).doubleValue }
        }
    }
}


