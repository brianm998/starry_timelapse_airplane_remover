import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

#if canImport(Darwin) || canImport(Glibc)

/// The relay's protocol 1 over a socket on 127.0.0.1, holding everything in memory, with faults
/// to inject and a log of what was asked of it.
final class HorizonStubRelay: @unchecked Sendable {

    enum Fault {
        /// Answer with this and do nothing.
        case status(Int, String)
        /// Close the connection and do nothing.
        case drop
        /// Do what was asked, then close the connection without saying so.
        case dropAfter
        /// Answer 200 to a part and keep nothing.
        case forget
        /// Wait for the semaphore, then carry on as usual.
        case hold(DispatchSemaphore)
    }

    struct File {
        let path: String
        let size: Int
        let sha256: String
    }

    struct Submission {
        let json: [String: Any]
        let files: [File]
        var parts: [String: Data] = [:]
        var state = "open"
    }

    private struct Rule {
        let method: String
        /// A regular expression over the whole path.
        let path: String
        let fault: Fault
        var skip: Int
        var times: Int
    }

    private let lock = NSLock()
    private var rules: [Rule] = []
    private var _requests: [String] = []
    private var _stored: [String] = []
    private var _submissions: [String: Submission] = [:]
    private var _order: [String] = []
    private var _helps: [[String: Any]] = []
    private var _helpUploads: [String: (token: String, sizes: [Int])] = [:]
    private var _helpLogs: [String: Data] = [:]
    private var listener: Int32 = -1
    /// Signalled when the accept thread will not touch `listener` again.
    private let acceptDone = DispatchSemaphore(value: 0)

    let partSize: Int
    /// Refuse a create while another submission is open, as the relay does for one address.
    var oneOpenAtATime = false
    private(set) var url = URL(string: "http://127.0.0.1:1")!

    init(partSize: Int = 1000) throws {
        self.partSize = partSize
        #if canImport(Darwin)
        let stream = SOCK_STREAM
        #else
        let stream = Int32(SOCK_STREAM.rawValue)
        #endif
        let fd = socket(AF_INET, stream, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length) == 0 && listen(fd, 64) == 0
                  && getsockname(fd, $0, &length) == 0
            }
        }
        guard fd >= 0, bound else { throw CocoaError(.featureUnsupported) }
        listener = fd
        url = URL(string: "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))")!
        let done = acceptDone
        Thread.detachNewThread { [weak self] in
            defer { done.signal() }
            while true {
                let connection = accept(fd, nil, nil)
                if connection < 0 { return }
                if self?.stopping ?? true { close(connection); return }
                Thread.detachNewThread { [weak self] in
                    self?.serve(connection)
                    close(connection)
                }
            }
        }
    }

    private var stopping: Bool { locked { listener < 0 } }

    /// The descriptor is closed only once the accept thread has left it: the next socket opened
    /// gets the same number, and a thread that started late would accept on that one.
    func stop() {
        let fd = locked { () -> Int32 in
            defer { listener = -1 }
            rules.removeAll()
            return listener
        }
        guard fd >= 0 else { return }
        wake()
        acceptDone.wait()
        close(fd)
    }

    /// A connection of its own, to bring `accept` back.
    private func wake() {
        #if canImport(Darwin)
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #else
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = UInt16(url.port ?? 0).bigEndian
        _ = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        close(fd)
    }

    // MARK: - What the tests ask

    func inject(_ fault: Fault, _ method: String, _ path: String,
                after skip: Int = 0, times: Int = 1)
    {
        locked { rules.append(Rule(method: method, path: path, fault: fault, skip: skip,
                                   times: times)) }
    }

    func clearFaults() { locked { rules.removeAll() } }

    /// `METHOD /path`, in the order received.
    var requests: [String] { locked { _requests } }
    /// `<id>/<file>/<part>` for every part body the relay kept.
    var stored: [String] { locked { _stored } }
    /// Ids in the order they were created.
    var ids: [String] { locked { _order } }
    /// The JSON body of every `POST /v1/help` that was answered.
    var helps: [[String: Any]] { locked { _helps } }
    /// The bytes of each help log the relay kept, in the order `<upload id>/<index>` sorts.
    var helpLogs: [Data] { locked { _helpLogs.sorted { $0.key < $1.key }.map(\.value) } }
    func submission(_ id: String) -> Submission? { locked { _submissions[id] } }

    func count(_ method: String, _ path: String = ".*") -> Int {
        requests.filter { $0.range(of: "^\(method) \(path)$", options: .regularExpression) != nil }
          .count
    }

    func contents(_ id: String, _ index: Int) -> Data {
        guard let submission = submission(id) else { return Data() }
        var data = Data()
        var part = 0
        while let bytes = submission.parts["\(index)/\(part)"] {
            data.append(bytes)
            part += 1
        }
        return data
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    // MARK: - HTTP

    private func serve(_ connection: Int32) {
        #if canImport(Darwin)
        var on: Int32 = 1
        setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        #endif
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        func more() -> Bool {
            let n = recv(connection, &chunk, chunk.count, 0)
            if n <= 0 { return false }
            buffer.append(contentsOf: chunk[0..<n])
            return true
        }
        var end: Range<Data.Index>?
        while end == nil {
            guard more() else { return }
            end = buffer.range(of: Data("\r\n\r\n".utf8))
        }
        guard let end else { return }
        let head = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self)
        let lines = head.components(separatedBy: "\r\n")
        let first = lines[0].components(separatedBy: " ")
        guard first.count >= 2 else { return }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] =
              line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "") ?? 0
        if headers["expect"] != nil { reply(connection, "HTTP/1.1 100 Continue\r\n\r\n") }
        buffer = Data(buffer[end.upperBound...])
        while buffer.count < length {
            guard more() else { return }
        }
        let method = first[0], path = first[1]

        let fault: Fault? = locked {
            _requests.append("\(method) \(path)")
            for i in rules.indices
            where rules[i].method == method && rules[i].times > 0
              && path.range(of: "^\(rules[i].path)$", options: .regularExpression) != nil
            {
                if rules[i].skip > 0 {
                    rules[i].skip -= 1
                    continue
                }
                rules[i].times -= 1
                return rules[i].fault
            }
            return nil
        }
        switch fault {
        case .status(let status, let code):
            return answer(connection, status, ["error": code])
        case .drop:
            return
        case .forget:
            return answer(connection, 200, [:])
        case .hold(let semaphore):
            _ = semaphore.wait(timeout: .now() + 60)
        case .dropAfter, nil:
            break
        }
        let (status, body) = locked { route(method, path, buffer, headers) }
        if case .dropAfter = fault { return }
        answer(connection, status, body)
    }

    private func answer(_ connection: Int32, _ status: Int, _ body: [String: Any]) {
        let json = (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
        reply(connection, "HTTP/1.1 \(status) X\r\nContent-Type: application/json\r\n"
                + "Content-Length: \(json.count)\r\nConnection: close\r\n\r\n"
                + String(decoding: json, as: UTF8.self))
    }

    private func reply(_ connection: Int32, _ text: String) {
        #if canImport(Darwin)
        let flags: Int32 = 0
        #else
        let flags = Int32(MSG_NOSIGNAL)
        #endif
        var bytes = Array(text.utf8)[...]
        while !bytes.isEmpty {
            let sent = bytes.withUnsafeBytes { send(connection, $0.baseAddress, $0.count, flags) }
            if sent <= 0 { return }
            bytes = bytes.dropFirst(sent)
        }
    }

    // MARK: - Protocol, called with the lock held

    private func route(_ method: String, _ path: String, _ body: Data,
                       _ headers: [String: String] = [:]) -> (Int, [String: Any]) {
        let parts = path.split(separator: "/").map(String.init)
        if method == "POST", parts == ["v1", "help"] {
            guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  json["protocol"] as? Int == 1, json["summary"] is String,
                  json["description"] is String, json["client"] is String
            else { return (400, ["error": "bad_json"]) }
            _helps.append(json)
            let number = 100 + _helps.count
            var answer: [String: Any] = ["number": number, "url": "https://example.invalid/issues/\(number)"]
            if let logs = json["logs"] as? [[String: Any]], !logs.isEmpty {
                let id = String(format: "%016x", _helps.count)
                _helpUploads[id] = (token: "fixture-\(_helps.count)", sizes: logs.map { $0["size"] as? Int ?? -1 }) // mason:allow-secret
                answer["upload"] = ["id": id, "token": _helpUploads[id]!.token]
            }
            return (200, answer)
        }
        if method == "PUT", parts.count == 5, parts[0] == "v1", parts[1] == "help", parts[3] == "logs" {
            guard let upload = _helpUploads[parts[2]], let index = Int(parts[4]),
                  upload.sizes.indices.contains(index) else { return (404, ["error": "not_found"]) }
            guard headers["x-help-token"] == upload.token else { return (403, ["error": "bad_token"]) }
            guard _helpLogs["\(parts[2])/\(index)"] == nil else { return (409, ["error": "already_uploaded"]) }
            guard body.count == upload.sizes[index] else { return (400, ["error": "wrong_length"]) }
            _helpLogs["\(parts[2])/\(index)"] = body
            return (200, ["index": index])
        }
        guard parts.count >= 2, parts[0] == "v1", parts[1] == "submissions" else {
            return (404, ["error": "not_found"])
        }
        if parts.count == 2 { return create(body) }
        let id = parts[2]
        guard var submission = _submissions[id] else { return (404, ["error": "not_found"]) }
        if submission.state == "aborted", method != "DELETE" { return (410, ["error": "aborted"]) }
        defer { _submissions[id] = submission }
        func size(_ file: Int, _ part: Int) -> Int {
            min(partSize, submission.files[file].size - part * partSize)
        }
        func count(_ file: Int) -> Int {
            (submission.files[file].size + partSize - 1) / partSize
        }
        switch (method, parts.count) {
        case ("DELETE", 3):
            if submission.state == "complete" { return (409, ["error": "complete"]) }
            submission.state = "aborted"
            return (200, ["id": id, "state": "aborted"])
        case ("GET", 4):
            let files = submission.files.indices.map { i -> [String: Any] in
                ["index": i, "path": submission.files[i].path, "size": submission.files[i].size,
                 "parts": count(i),
                 "received": (0..<count(i)).filter { submission.parts["\(i)/\($0)"] != nil }]
            }
            return (200, ["id": id, "state": submission.state, "part_size": partSize,
                          "files": files])
        case ("POST", 4):
            if submission.state != "complete" {
                let missing = submission.files.indices.flatMap { i in
                    (0..<count(i)).filter { submission.parts["\(i)/\($0)"] == nil }
                }
                if !missing.isEmpty { return (409, ["error": "incomplete"]) }
                submission.state = "complete"
            }
            return (200, ["id": id, "issue": 7, "url": "https://example.invalid/issues/\(id)"])
        case ("PUT", 7):
            guard submission.state == "open" else { return (409, ["error": "not_open"]) }
            guard let file = Int(parts[4]), let part = Int(parts[6]),
                  submission.files.indices.contains(file), part < count(file)
            else { return (404, ["error": "no_such_part"]) }
            if submission.parts["\(file)/\(part)"] != nil {
                return (200, ["file": file, "part": part, "already": true])
            }
            guard body.count == size(file, part) else { return (400, ["error": "wrong_length"]) }
            submission.parts["\(file)/\(part)"] = body
            _stored.append("\(id)/\(file)/\(part)")
            return (200, ["file": file, "part": part])
        default:
            return (404, ["error": "not_found"])
        }
    }

    private func create(_ body: Data) -> (Int, [String: Any]) {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              json["protocol"] as? Int == 1,
              let submission = json["submission"] as? [String: Any],
              let list = json["files"] as? [[String: Any]]
        else { return (400, ["error": "bad_json"]) }
        if oneOpenAtATime, _submissions.values.contains(where: { $0.state == "open" }) {
            return (429, ["error": "concurrent_limit"])
        }
        let files = list.compactMap { entry -> File? in
            guard let path = entry["path"] as? String, let size = entry["size"] as? Int,
                  let sha = entry["sha256"] as? String
            else { return nil }
            return File(path: path, size: size, sha256: sha)
        }
        guard files.count == list.count else { return (400, ["error": "invalid"]) }
        let id = String(format: "%016x", _order.count + 1)
        _order.append(id)
        _submissions[id] = Submission(json: submission, files: files)
        return (201, ["id": id, "part_size": partSize, "files": [Any]()])
    }
}

#endif
