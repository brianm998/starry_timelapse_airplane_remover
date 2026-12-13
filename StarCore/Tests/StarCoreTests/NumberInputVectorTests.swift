import XCTest
@testable import StarCore

/// `gherkin/ui/vectors/numberInput.json`: how a typed number is read and a stored double shown; the desktop's `NumberInputVectorTest` reads the same file.
final class NumberInputVectorTests: XCTestCase {
    private func vector() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("gherkin/ui/vectors/numberInput.json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    func testParse() throws {
        let cases = try XCTUnwrap(vector()["parse"] as? [[String: Any]])
        XCTAssertGreaterThan(cases.count, 10)
        for c in cases {
            let text = c["text"] as! String
            let decimal = c["decimal"] as! Bool
            let got = NumberInput.normalized(text, allowDecimal: decimal).flatMap { Double($0) }
            XCTAssertEqual(got, (c["expected"] as? NSNumber)?.doubleValue, "\"\(text)\" decimal=\(decimal)")
        }
    }

    func testFormat() throws {
        let cases = try XCTUnwrap(vector()["format"] as? [[String: Any]])
        for c in cases {
            let v = (c["value"] as! NSNumber).doubleValue
            XCTAssertEqual(NumberInput.plain(v), c["expected"] as? String, "\(v)")
        }
    }
}
