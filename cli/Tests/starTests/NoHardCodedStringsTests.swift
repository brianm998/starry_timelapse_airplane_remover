import XCTest

/// Nothing the cli says is written into its code: every message is a catalogue key looked up with `localized(...)`, so that it follows
/// the user's language.  The counterpart of the clients' `NoHardCodedStringsTest`s.  Unlike them it does not look only at the calls
/// that put text on screen, since the cli's text reaches the user through many (`print`, `writeToStderr`, thrown errors, plain
/// variables): it reads every string literal under `cli/Sources` and fails on one that reads as something said to a person.  Log
/// lines (the arguments of `Log.v/d/i/w/e`) stay in English and are passed over.
final class NoHardCodedStringsTests: XCTestCase {

    /// "file:literal" -> why it may stay.  An interpolated value is written `{}`.
    private static let allowed: [String: String] = [:]

    private static var sourcesDir: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources")
    }

    /// Stands for an interpolated value inside a literal.
    private static let value = "{}"

    /// A small Swift lexer: the code with comments and the text of literals left out, and each literal with the offset in that
    /// code where it stood.  Literals inside an interpolation are listed too.
    private struct Lexer {
        let chars: [Character]
        var i = 0
        var code: [Character] = []
        var literals: [(offset: Int, text: String)] = []

        init(_ source: String) { chars = Array(source) }

        func matches(_ text: String, at index: Int) -> Bool {
            var j = index
            for c in text {
                guard j < chars.count, chars[j] == c else { return false }
                j += 1
            }
            return true
        }

        /// Reads code up to the end, or up to the `)` that closes an interpolation.
        mutating func readCode(inInterpolation: Bool) {
            var depth = 0
            while i < chars.count {
                if matches("//", at: i) {
                    while i < chars.count, chars[i] != "\n" { i += 1 }
                } else if matches("/*", at: i) {
                    while i < chars.count, !matches("*/", at: i) { i += 1 }
                    i += 2
                } else if chars[i] == "\"" || chars[i] == "#" && opensRawString() {
                    readLiteral()
                } else {
                    if chars[i] == "(" { depth += 1 }
                    if chars[i] == ")" {
                        if depth == 0, inInterpolation { i += 1; return }
                        depth -= 1
                    }
                    code.append(chars[i]); i += 1
                }
            }
        }

        func opensRawString() -> Bool {
            var j = i
            while j < chars.count, chars[j] == "#" { j += 1 }
            return j < chars.count && chars[j] == "\""
        }

        mutating func readLiteral() {
            var hashes = ""
            while chars[i] == "#" { hashes.append("#"); i += 1 }
            let quotes = matches("\"\"\"", at: i) ? "\"\"\"" : "\""
            i += quotes.count
            let end = quotes + hashes
            let escape = "\\" + hashes
            let offset = code.count
            code.append("\"")
            var text = ""
            while i < chars.count, !matches(end, at: i) {
                if matches(escape, at: i), i + escape.count < chars.count {
                    i += escape.count
                    if chars[i] == "(" {
                        i += 1
                        text += NoHardCodedStringsTests.value
                        readCode(inInterpolation: true)
                    } else {
                        // an escaped quote or backslash is itself; `\n` and `\t` are space between words
                        text.append("nrt".contains(chars[i]) ? " " : chars[i])
                        i += 1
                    }
                } else {
                    text.append(chars[i]); i += 1
                }
            }
            i += end.count
            code.append("\"")
            literals.append((offset, text))
        }
    }

    /// The parts of `code` that are the arguments of a log call.
    private static func logCalls(in code: [Character]) -> [Range<Int>] {
        let text = String(code)
        let call = try! NSRegularExpression(pattern: #"\bLog\.[vdiwe]\("#)
        return call.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            let open = text.distance(from: text.startIndex, to: range.upperBound) - 1
            var depth = 0
            for j in open..<code.count {
                if code[j] == "(" { depth += 1 }
                if code[j] == ")" {
                    depth -= 1
                    if depth == 0 { return open..<j }
                }
            }
            return open..<code.count
        }
    }

    static func looksLikeProse(_ text: String) -> Bool {
        // a unit written after a value: "{}s", "{} ms"
        if text.range(of: #"\{\} ?(h|m|s|ms|min|sec|KB|MB|GB)(?![A-Za-z0-9_./-])"#, options: .regularExpression) != nil {
            return true
        }
        let words = text.replacingOccurrences(of: value, with: "|")
        guard words.range(of: "[A-Za-z]{2}", options: .regularExpression) != nil else { return false }
        return words.range(of: #"^\s*[A-Z][a-z]"#, options: .regularExpression) != nil
            // two words, whatever punctuation closes the first: "run cancelled", "star: failed"
            || words.range(of: #"[A-Za-z][:;,.!?)]*\s+\(?[A-Za-z]"#, options: .regularExpression) != nil
    }

    static func hardCodedStrings(in source: String) -> [String] {
        var lexer = Lexer(source)
        lexer.readCode(inInterpolation: false)
        let logs = logCalls(in: lexer.code)
        return lexer.literals
            .filter { literal in !logs.contains { $0.contains(literal.offset) } && looksLikeProse(literal.text) }
            .map { $0.text }
    }

    func testTheCliWritesNoMessageInItsCode() throws {
        let files = try XCTUnwrap(FileManager.default.enumerator(at: Self.sourcesDir, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" && !$0.lastPathComponent.hasPrefix(".") }
        XCTAssertTrue(files.contains { $0.lastPathComponent == "StarCli.swift" }, "did not find the cli's sources")
        var problems: [String] = []
        for file in files.sorted(by: { $0.path < $1.path }) {
            let name = file.lastPathComponent
            for text in Self.hardCodedStrings(in: try String(contentsOf: file, encoding: .utf8))
            where Self.allowed["\(name):\(text)"] == nil {
                problems.append("\(name): \"\(text)\"")
            }
        }
        XCTAssertTrue(problems.isEmpty,
                      "text written into the code instead of the catalogue (add a key to every table and call localized):\n"
                      + problems.joined(separator: "\n"))
    }

    // MARK: - the scanner itself

    func testItFindsMessagesHoweverTheyReachTheUser() {
        XCTAssertEqual(Self.hardCodedStrings(in: #"throw ValidationError("need to provide input")"#), ["need to provide input"])
        XCTAssertEqual(Self.hardCodedStrings(in: #"writeToStderr("\nstar: failed: \(error)\n")"#), [" star: failed: {} "])
        XCTAssertEqual(Self.hardCodedStrings(in: #"let message = "Done""#), ["Done"])
        XCTAssertEqual(Self.hardCodedStrings(in: #"return "\(whole / 60)m \(whole % 60)s""#), ["{}m {}s"])
        XCTAssertEqual(Self.hardCodedStrings(in: #"print("\(ok ? "all done" : "")")"#), ["all done"])
        XCTAssertEqual(Self.hardCodedStrings(in: "print(\"\"\"\n  two words\n  \"\"\")").count, 1)
    }

    func testLogLinesKeysPathsAndCommentsPass() {
        XCTAssertEqual(Self.hardCodedStrings(in: #"""
            Log.i("looking for files in \(directory(named: "a b"))")
            Log.e("ERROR: run cancelled")
            print(localized("cli.version", Config.latestVersion))
            let path = "\(folder)/config.json" // "not a literal here"
            /* "nor here" */
            message += "  star \(resumePath)\n"
            """#), [])
    }

    func testALiteralAfterALogCallIsStillRead() {
        XCTAssertEqual(Self.hardCodedStrings(in: #"Log.d("a )( b"); print("not a log")"#), ["not a log"])
    }
}
