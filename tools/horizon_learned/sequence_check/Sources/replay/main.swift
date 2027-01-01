// Check 1 replay. Rows files: Int32 little-endian, frames x width, -1 = no ground in that column.
//   replay detect  SEQUENCE_DIR FRAMES OUT.rows            star's per-frame detector on image_0001.tiff ...
//   replay combine IN.rows RECORDS.json FRAMES W H OUT.rows  HorizonConsensus on those lines, no painted references
//   replay guide   SEQUENCE_DIR FRAMES IN.rows all|T,T.. OUT.rows  star's guided detector, IN.rows as the prior (check 3); -2 = not computed
//   combine takes an optional last argument T,T..: only those frames are combined, and -2 rows are left out
import Foundation
@testable import StarCore

struct Failure: Error, CustomStringConvertible { let description: String; init(_ s: String) { description = s } }

func write(_ rows: [[Int32]], _ path: String) throws {
    var data = Data()
    for r in rows { r.withUnsafeBytes { data.append(contentsOf: $0) } }
    try data.write(to: URL(fileURLWithPath: path), options: .atomic)
}

let a = CommandLine.arguments
switch a.count > 1 ? a[1] : "" {
case "detect":
    let dir = a[2], n = Int(a[3])!, out = a[4]
    let rows = try await withThrowingTaskGroup(of: (Int, [Int32]).self) { group in
        var next = 0, done = 0
        var result = [[Int32]](repeating: [], count: n)
        func add() {
            guard next < n else { return }
            let i = next; next += 1
            group.addTask {
                let path = dir + String(format: "/image_%04d.tiff", i + 1)
                guard let image = PixelatedImage(filename: path) else { throw Failure("cannot read \(path)") }
                let mask = try await CombinedHorizonDetector.detectAtWorkingSize(image: image, label: "frame \(i)").image
                return (i, CombinedHorizonDetector.extractHorizonY(from: mask).map { Int32($0 ?? -1) })
            }
        }
        for _ in 0..<12 { add() }
        while let (i, r) = try await group.next() {
            result[i] = r; done += 1; add()
            if done % 100 == 0 { print("detected \(done)/\(n)"); fflush(stdout) }
        }
        return result
    }
    try write(rows, out)
case "guide":
    let dir = a[2], n = Int(a[3])!, out = a[6]
    let data = try Data(contentsOf: URL(fileURLWithPath: a[4])), w = data.count / 4 / n
    let all = data.withUnsafeBytes { Array($0.bindMemory(to: Int32.self)) }
    let todo = a[5] == "all" ? Array(0..<n) : a[5].split(separator: ",").map { Int($0)! }
    var result = [[Int32]](repeating: [Int32](repeating: -2, count: w), count: n)
    try await withThrowingTaskGroup(of: (Int, [Int32]).self) { group in
        var next = 0, done = 0
        func add() {
            guard next < todo.count else { return }
            let i = todo[next]; next += 1
            group.addTask {
                let path = dir + String(format: "/image_%04d.tiff", i + 1)
                guard let image = PixelatedImage(filename: path), image.width == w else { throw Failure("cannot read \(path)") }
                // 50 = FrameHorizonProcessor.detectionPrior's radius at the shipped settings
                let prior = CombinedHorizonDetector.Prior(yPerColumn: all[(i * w)..<((i + 1) * w)].map { $0 < 0 ? nil : Int($0) }, searchRadius: 50)
                let mask = try await CombinedHorizonDetector.detect(image: image, prior: prior).image
                return (i, CombinedHorizonDetector.extractHorizonY(from: mask).map { Int32($0 ?? -1) })
            }
        }
        for _ in 0..<12 { add() }
        while let (i, r) = try await group.next() {
            result[i] = r; done += 1; add()
            if done % 50 == 0 { print("guided \(done)/\(todo.count)"); fflush(stdout) }
        }
    }
    try write(result, out)
case "combine":
    let n = Int(a[4])!, w = Int(a[5])!, h = Int(a[6])!
    let data = try Data(contentsOf: URL(fileURLWithPath: a[2]))
    guard data.count == n * w * 4 else { throw Failure("\(a[2]): \(data.count) bytes, expected \(n * w * 4)") }
    let all = data.withUnsafeBytes { Array($0.bindMemory(to: Int32.self)) }
    let p = HorizonConsensus.Parameters()
    var lines: [Int: [Float]] = [:]
    for i in 0..<n where all[i * w] != -2 {
        let columns = all[(i * w)..<((i + 1) * w)].map { $0 < 0 ? nil : Int($0) }
        lines[i] = HorizonConsensus.gridLine(fromColumns: columns, height: h, gridWidth: p.gridWidth)
    }
    let json = try JSONDecoder().decode([String: [String: [Double]]].self, from: Data(contentsOf: URL(fileURLWithPath: a[3])))
    var records: [Int: [Int: [Double]]] = [:]
    for (f, row) in json { records[Int(f)!] = Dictionary(uniqueKeysWithValues: row.map { (Int($0.key)!, $0.value) }) }
    let targets = a.count > 8 ? a[8].split(separator: ",").map { Int($0)! } : Array(0..<n)
    guard let o = HorizonConsensus.run(lines: lines, similarityRecords: records, targets: targets,
                                       width: w, height: h, voterOrigin: 0) else { throw Failure("no focal length") }
    guard o.lines.count == targets.count else { throw Failure("only \(o.lines.count) of \(n) lines") }
    print("focal \(o.calibration.focalLength) overridden \(o.overriddenColumns)/\(o.columns)")
    try write((0..<n).map { i in o.lines[i].map { HorizonConsensus.columnRows($0, width: w, height: h).map { Int32($0) } } ?? [Int32](repeating: -2, count: w) }, a[7])
default:
    throw Failure("usage: see main.swift")
}
