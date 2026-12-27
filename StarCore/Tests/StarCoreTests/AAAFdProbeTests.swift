// TEMPORARY diagnostic (#3641): removed before submit.
#if os(Linux)
import Foundation
import XCTest
@testable import StarCore

private final class FdProbe: NSObject, XCTestObservation {
    var last = 0

    func testSuiteDidFinish(_ testSuite: XCTestSuite) {
        var kinds: [String: Int] = [:]
        var total = 0
        for fd in 0..<65536 as Range<Int32> {
            var buffer = [CChar](repeating: 0, count: 512)
            let length = readlink("/proc/self/fd/\(fd)", &buffer, 511)
            if length < 0 { continue }
            total += 1
            var target = String(decoding: buffer[0..<length].map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if let colon = target.firstIndex(of: "["), !target.hasPrefix("/") { target = String(target[..<colon]) }
            kinds[String(target.prefix(90)), default: 0] += 1
        }
        guard total > last + 10 || total + 10 < last else { return }
        let top = kinds.sorted { $0.value > $1.value }.prefix(6).map { "\($0.value)x \($0.key)" }
        FileHandle.standardError.write(Data("FDPROBE \(testSuite.name) total=\(total) delta=\(total - last) \(top)\n".utf8))
        last = total
    }
}

final class AAAFdProbeTests: XCTestCase {
    func testInstallProbe() {
        XCTestObservationCenter.shared.addTestObserver(FdProbe())
    }

    private func pipes() -> Int {
        var total = 0
        for fd in 0..<65536 as Range<Int32> {
            var buffer = [CChar](repeating: 0, count: 64)
            if readlink("/proc/self/fd/\(fd)", &buffer, 63) > 5, buffer[0] == 112, buffer[1] == 105 { total += 1 }
        }
        return total
    }

    private func report(_ name: String, _ body: () throws -> Void) rethrows {
        let before = pipes()
        for _ in 0..<20 { try body() }
        Thread.sleep(forTimeInterval: 1)
        FileHandle.standardError.write(Data("FDPROBE experiment \(name): \(pipes() - before) pipe ends left after 20\n".utf8))
    }

    func testWhichPatternLeaks() throws {
        try report("pipe-only") { _ = Pipe() }
        try report("shellOut") { _ = try shellOut(to: "/bin/echo", arguments: ["x"]) }
        report("capabilities") { _ = FFmpegCapabilities.run(executable: "/bin/echo", arguments: ["x"]) }
        weak var lastProcess: Process?
        weak var lastPipe: Pipe?
        for close in [false, true] {
            try report("bare close=\(close)") {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/echo")
                let pipe = Pipe()
                process.standardOutput = pipe
                try process.run()
                process.waitUntilExit()
                _ = try pipe.fileHandleForReading.readToEnd()
                if close { try pipe.fileHandleForReading.close() }
                lastProcess = process
                lastPipe = pipe
            }
            FileHandle.standardError.write(Data("FDPROBE experiment alive process=\(lastProcess != nil) pipe=\(lastPipe != nil)\n".utf8))
        }
    }
}
#endif
