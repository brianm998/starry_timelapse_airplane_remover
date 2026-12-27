// TEMPORARY diagnostic (#3641): removed before submit.
#if os(Linux)
import Foundation
import XCTest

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
}
#endif
