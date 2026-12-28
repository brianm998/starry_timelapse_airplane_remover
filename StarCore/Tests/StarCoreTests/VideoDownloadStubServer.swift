import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

#if canImport(Darwin) || canImport(Glibc)

/// A loopback HTTP server for the download tests: each route answers with a fixed response,
/// a redirect, a body that stops halfway, or a body that never finishes.
final class VideoDownloadStubServer: @unchecked Sendable {

    enum Route {
        case response(status: Int, headers: [String: String], body: Data)
        case redirect(to: String)
        /// Promises the whole body, sends `sent` bytes of it and closes.
        case truncated(headers: [String: String], body: Data, sent: Int)
        /// Sends the headers and some of the body, then waits until the client goes away.
        case slow(headers: [String: String], body: Data)
        /// A chunked body: the client is never told how long it is.
        case chunked(headers: [String: String], body: Data, chunk: Int)
    }

    private let lock = NSLock()
    private var routes: [String: Route] = [:]
    private var _requests: [String] = []
    private var listener: Int32 = -1
    /// Signalled when the accept thread will not touch `listener` again.
    private let acceptDone = DispatchSemaphore(value: 0)
    private(set) var port: UInt16 = 0

    var base: String { "http://127.0.0.1:\(port)" }
    var requests: [String] { lock.lock(); defer { lock.unlock() }; return _requests }

    init() throws {
        signal(SIGPIPE, SIG_IGN)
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
                bind(fd, $0, length) == 0 && listen(fd, 64) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        guard fd >= 0, bound else { throw CocoaError(.featureUnsupported) }
        listener = fd
        port = UInt16(bigEndian: address.sin_port)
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

    private var stopping: Bool { lock.lock(); defer { lock.unlock() }; return listener < 0 }

    /// The descriptor is closed only once the accept thread has left it: the next socket opened
    /// gets the same number, and a thread that started late would accept on that one.
    func stop() {
        lock.lock()
        let fd = listener
        listener = -1
        lock.unlock()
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
        address.sin_port = port.bigEndian
        _ = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        close(fd)
    }

    func set(_ path: String, _ route: Route) {
        lock.lock(); routes[path] = route; lock.unlock()
    }

    private func serve(_ fd: Int32) {
        var request = Data()
        var byte: UInt8 = 0
        while !request.suffix(4).elementsEqual([13, 10, 13, 10]) {
            if recv(fd, &byte, 1, 0) <= 0 { return }
            request.append(byte)
        }
        let first = String(decoding: request, as: UTF8.self).components(separatedBy: "\r\n").first ?? ""
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return }
        let path = String(parts[1])
        lock.lock()
        _requests.append(path)
        let route = routes[path]
        lock.unlock()

        switch route {
        case nil:
            send(fd, 404, ["Content-Type": "text/plain"], Data("not found".utf8))
        case .response(let status, let headers, let body)?:
            send(fd, status, headers, body)
        case .redirect(let target)?:
            send(fd, 302, ["Location": target.hasPrefix("/") ? base + target : target], Data())
        case .truncated(let headers, let body, let sent)?:
            send(fd, 200, headers, body, bodyBytes: sent)
        case .slow(let headers, let body)?:
            send(fd, 200, headers, body, bodyBytes: min(body.count, 1000))
            for _ in 0..<300 {
                var probe: UInt8 = 0
                if recv(fd, &probe, 1, Int32(MSG_DONTWAIT)) == 0 { return }
                Thread.sleep(forTimeInterval: 0.1)
            }
        case .chunked(let headers, let body, let chunk)?:
            var head = "HTTP/1.1 200 X\r\n"
            for (key, value) in headers { head += "\(key): \(value)\r\n" }
            head += "Transfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
            write(fd, Data(head.utf8))
            var rest = body[...]
            while !rest.isEmpty {
                let piece = rest.prefix(chunk)
                rest = rest.dropFirst(piece.count)
                write(fd, Data("\(String(piece.count, radix: 16))\r\n".utf8) + piece + Data("\r\n".utf8))
            }
            write(fd, Data("0\r\n\r\n".utf8))
        }
    }

    private func write(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let n = Foundation.send(fd, buffer.baseAddress! + offset, buffer.count - offset, 0)
                if n <= 0 { return }
                offset += n
            }
        }
    }

    private func send(_ fd: Int32, _ status: Int, _ headers: [String: String], _ body: Data,
                      bodyBytes: Int? = nil) {
        var head = "HTTP/1.1 \(status) X\r\n"
        for (key, value) in headers { head += "\(key): \(value)\r\n" }
        if headers["Content-Length"] == nil { head += "Content-Length: \(body.count)\r\n" }
        head += "Connection: close\r\n\r\n"
        write(fd, Data(head.utf8))
        write(fd, body.prefix(bodyBytes ?? body.count))
    }
}

#endif
