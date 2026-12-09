import Foundation

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

// Diagnostic logs a user may attach to a help request: the newest of each kind, trimmed, scrubbed and
// gzipped on this machine.  They go to the relay's private repository, never to the public issue.

/// One log file that could be attached.
public struct HelpLogCandidate: Sendable, Equatable {
    /// The file's name, e.g. `stard-2026-12-08-10-00-00.txt`.
    public let name: String
    /// Its size on disk, before trimming.
    public let size: Int
    public let url: URL
    public let modified: Date

    public init(name: String, size: Int, url: URL, modified: Date) {
        self.name = name
        self.size = size
        self.url = url
        self.modified = modified
    }
}

/// A log ready to upload: `<name>.txt.gz`, never larger than the relay's per-file cap.
public struct PreparedHelpLog: Sendable, Equatable {
    public let name: String
    public let data: Data

    public init(name: String, data: Data) {
        self.name = name
        self.data = data
    }
}

public enum HelpLogAttachment {

    /// At most this many logs go with a request (the relay's `MAX_HELP_LOGS`).
    public static let maxFiles = 4
    /// Only the last part of a log is kept.
    public static let maxTextBytes = 4 * 1024 * 1024

    /// Who this log is about, so their details can be taken out.
    public struct Identity: Sendable {
        public var home: String
        public var user: String
        public var host: String

        public init(home: String, user: String, host: String) {
            self.home = home
            self.user = user
            self.host = host
        }

        public static var current: Identity {
            Identity(home: NSHomeDirectory(), user: NSUserName(),
                     host: ProcessInfo.processInfo.hostName)
        }
    }

    // MARK: - Candidates

    /// The newest log of each kind (gui, daemon) and the one before it, at most four, newest first.
    /// Only files `DiagnosticLog` writes in `directory` (`<kind>-yyyy-MM-dd-HH-mm-ss.txt`) count.
    public static func candidates(in directory: URL = DiagnosticLog.directory()) -> [HelpLogCandidate] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let contents = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: keys) else { return [] }
        var byKind: [String: [HelpLogCandidate]] = [:]
        for url in contents {
            let name = url.lastPathComponent
            guard let kind = kind(of: name) else { continue }
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }
            let size = values.fileSize ?? 0
            if size == 0 { continue }
            byKind[kind, default: []].append(HelpLogCandidate(
                name: name, size: size, url: url,
                modified: values.contentModificationDate ?? .distantPast))
        }
        for kind in byKind.keys {
            byKind[kind]?.sort { ($0.modified, $0.name) > ($1.modified, $1.name) }
        }
        // Each kind's newest first, then the files before them, until four.
        var chosen: [HelpLogCandidate] = []
        for rank in 0..<2 {
            let tier = byKind.values.compactMap { $0.count > rank ? $0[rank] : nil }
                .sorted { ($0.modified, $0.name) > ($1.modified, $1.name) }
            for candidate in tier where chosen.count < maxFiles { chosen.append(candidate) }
        }
        return chosen.sorted { ($0.modified, $0.name) > ($1.modified, $1.name) }
    }

    /// `Star-logs` for `Star-logs-2026-12-08-10-00-00.txt`; nil for anything else.
    static func kind(of fileName: String) -> String? {
        guard fileName.hasSuffix(".txt") else { return nil }
        guard let range = fileName.range(of: #"-\d{4}-\d{2}-\d{2}-\d{2}-\d{2}-\d{2}"#,
                                         options: .regularExpression) else { return nil }
        let kind = String(fileName[..<range.lowerBound])
        return kind.isEmpty ? nil : kind
    }

    // MARK: - Preparing

    /// Each readable candidate, trimmed, scrubbed and gzipped.  One that cannot be read is left out.
    public static func prepare(_ candidates: [HelpLogCandidate],
                               identity: Identity = .current,
                               maxTextBytes: Int = maxTextBytes) -> [PreparedHelpLog] {
        var out: [PreparedHelpLog] = []
        for candidate in candidates.prefix(maxFiles) {
            guard let data = try? Data(contentsOf: candidate.url, options: .mappedIfSafe) else { continue }
            let text = prepareText(data, identity: identity, maxTextBytes: maxTextBytes)
            out.append(PreparedHelpLog(name: uploadName(candidate.name),
                                       data: Gzip.compress(Data(text.utf8))))
        }
        return out
    }

    /// `<file name>.gz`, with anything the relay would refuse in a name replaced.
    public static func uploadName(_ fileName: String) -> String {
        let safe = String(fileName.dropLast(".txt".count).map { c -> Character in
            (c.isASCII && (c.isLetter || c.isNumber)) || c == "." || c == "_" || c == "-" ? c : "_"
        })
        return safe.isEmpty ? "log.txt.gz" : String(safe.prefix(72)) + ".txt.gz"
    }

    /// The last `maxTextBytes` of `data`, cut at a line start with a first line saying how much was
    /// dropped, then scrubbed.
    public static func prepareText(_ data: Data, identity: Identity,
                                   maxTextBytes: Int = maxTextBytes) -> String {
        var kept = data
        var dropped = 0
        if data.count > maxTextBytes {
            var cut = data.count - maxTextBytes
            // Move to just after the next newline, so the first kept line is whole.
            if let newline = data[(data.startIndex + cut)...].firstIndex(of: 0x0A) {
                cut = newline - data.startIndex + 1
            } else {
                cut = data.count
            }
            dropped = cut
            kept = Data(data[(data.startIndex + cut)...])
        }
        var text = String(decoding: kept, as: UTF8.self)
        if dropped > 0 { text = "[star: the first \(dropped) bytes of this log were dropped]\n" + text }
        return scrub(text, identity: identity)
    }

    /// Home directory to `~`, user name to `<user>`, host name to `<host>`, email addresses to `<email>`.
    public static func scrub(_ text: String, identity: Identity) -> String {
        var text = text
        // Emails first, so that a name inside one cannot leave half an address behind.
        text = text.replacingOccurrences(
            of: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9\-]+(?:\.[A-Za-z0-9\-]+)*\.[A-Za-z]{2,}"#,
            with: "<email>", options: .regularExpression)
        if identity.home.count > 1, identity.home != "/" {
            text = text.replacingOccurrences(of: identity.home, with: "~", options: .caseInsensitive)
        }
        var hosts = [identity.host]
        if let short = identity.host.split(separator: ".").first { hosts.append(String(short)) }
        for host in Set(hosts).sorted(by: { $0.count > $1.count })
        where !host.isEmpty && host.lowercased() != "localhost" {
            text = text.replacingOccurrences(of: host, with: "<host>", options: .caseInsensitive)
        }
        if !identity.user.isEmpty {
            let escaped = NSRegularExpression.escapedPattern(for: identity.user)
            text = text.replacingOccurrences(
                of: "(?<![A-Za-z0-9])" + escaped + "(?![A-Za-z0-9])", with: "<user>",
                options: [.regularExpression, .caseInsensitive])
        }
        return text
    }
}

// MARK: - gzip

/// gzip (RFC 1952) of one buffer, in plain Swift: neither Foundation on Linux and Windows nor StarCore
/// links zlib.  DEFLATE with LZ77 matches and the fixed Huffman codes, which shrinks log text a good
/// deal and is read by any gunzip.
enum Gzip {

    static func compress(_ input: Data) -> Data {
        var out = Data([0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff])
        out.append(deflate(input))
        var crc = crc32(input).littleEndian
        var size = UInt32(truncatingIfNeeded: input.count).littleEndian
        withUnsafeBytes(of: &crc) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &size) { out.append(contentsOf: $0) }
        return out
    }

    private static let crcTable: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 == 1 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        for byte in data { c = crcTable[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFFFFFF
    }

    private static let lengthBase: [Int] = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
                                            35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lengthExtra: [Int] = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
                                             3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distBase: [Int] = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
                                          257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145,
                                          8193, 12289, 16385, 24577]
    private static let distExtra: [Int] = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
                                           7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

    private struct BitWriter {
        var bytes: [UInt8] = []
        var bits: UInt64 = 0
        var count = 0

        /// `n` bits of `value`, least significant first (extra bits and block headers).
        mutating func put(_ value: Int, _ n: Int) {
            bits |= UInt64(value) << UInt64(count)
            count += n
            while count >= 8 {
                bytes.append(UInt8(truncatingIfNeeded: bits))
                bits >>= 8
                count -= 8
            }
        }

        /// A Huffman code of `n` bits, most significant first.
        mutating func putCode(_ code: Int, _ n: Int) {
            var reversed = 0
            for i in 0..<n where code & (1 << i) != 0 { reversed |= 1 << (n - 1 - i) }
            put(reversed, n)
        }

        mutating func flush() {
            if count > 0 { bytes.append(UInt8(truncatingIfNeeded: bits)) }
            bits = 0
            count = 0
        }
    }

    private static func putSymbol(_ w: inout BitWriter, _ symbol: Int) {
        switch symbol {
        case 0...143: w.putCode(0x30 + symbol, 8)
        case 144...255: w.putCode(0x190 + symbol - 144, 9)
        case 256...279: w.putCode(symbol - 256, 7)
        default: w.putCode(0xC0 + symbol - 280, 8)
        }
    }

    private static func index(of value: Int, in base: [Int]) -> Int {
        var i = base.count - 1
        while base[i] > value { i -= 1 }
        return i
    }

    static func deflate(_ input: Data) -> Data {
        let n = input.count
        var w = BitWriter()
        w.bytes.reserveCapacity(n / 4 + 64)
        w.put(1, 1)   // final block
        w.put(1, 2)   // fixed Huffman
        let hashSize = 1 << 15
        var head = [Int32](repeating: -1, count: hashSize)
        var prev = [Int32](repeating: -1, count: max(n, 1))
        let window = 32768
        let maxChain = 12
        input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let p = raw.bindMemory(to: UInt8.self)
            func hash(_ i: Int) -> Int {
                ((Int(p[i]) << 10) ^ (Int(p[i + 1]) << 5) ^ Int(p[i + 2])) & (hashSize - 1)
            }
            func insert(_ i: Int) {
                guard i + 2 < n else { return }
                let h = hash(i)
                prev[i] = head[h]
                head[h] = Int32(i)
            }
            var i = 0
            while i < n {
                var bestLength = 0
                var bestDistance = 0
                if i + 2 < n {
                    var candidate = Int(head[hash(i)])
                    var chain = 0
                    let limit = min(258, n - i)
                    while candidate >= 0, i - candidate <= window, chain < maxChain {
                        var l = 0
                        while l < limit, p[candidate + l] == p[i + l] { l += 1 }
                        if l > bestLength {
                            bestLength = l
                            bestDistance = i - candidate
                            if l == limit { break }
                        }
                        candidate = Int(prev[candidate])
                        chain += 1
                    }
                }
                if bestLength >= 3 {
                    let li = index(of: bestLength, in: lengthBase)
                    putSymbol(&w, 257 + li)
                    if lengthExtra[li] > 0 { w.put(bestLength - lengthBase[li], lengthExtra[li]) }
                    let di = index(of: bestDistance, in: distBase)
                    w.putCode(di, 5)
                    if distExtra[di] > 0 { w.put(bestDistance - distBase[di], distExtra[di]) }
                    for k in 0..<bestLength { insert(i + k) }
                    i += bestLength
                } else {
                    putSymbol(&w, Int(p[i]))
                    insert(i)
                    i += 1
                }
            }
        }
        putSymbol(&w, 256)
        w.flush()
        return Data(w.bytes)
    }
}
