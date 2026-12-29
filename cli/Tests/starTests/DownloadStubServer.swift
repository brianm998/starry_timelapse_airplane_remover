import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

#if canImport(Darwin) || canImport(Glibc)

/// Serve one fixed response on loopback for the CLI subprocess.
final class DownloadStubServer: @unchecked Sendable {
    private let body: Data
    private let contentType: String
    private let lock = NSLock()
    private var listener: Int32 = -1
    /// Signalled when the accept thread will not touch `listener` again.
    private let acceptDone = DispatchSemaphore(value: 0)
    private(set) var port: UInt16 = 0

    var base: String { "http://127.0.0.1:\(port)" }

    init(body: Data, contentType: String) throws {
        self.body = body
        self.contentType = contentType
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

    private func serve(_ fd: Int32) {
        var request = Data()
        var byte: UInt8 = 0
        while !request.suffix(4).elementsEqual([13, 10, 13, 10]) {
            if recv(fd, &byte, 1, 0) <= 0 { return }
            request.append(byte)
        }
        let head = "HTTP/1.1 200 OK\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        write(fd, Data(head.utf8))
        write(fd, body)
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

}
#endif
