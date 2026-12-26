import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking   // URLSession, URLRequest live here on Linux
#endif

/// Why a download did not leave a video behind.  (A link star will not even try is a
/// `VideoDownloadRefusal`.)
public enum VideoDownloadError: Error, Equatable, LocalizedError {
    case httpStatus(Int)
    case webPage(vimeo: Bool)
    case notEnoughSpace(needed: Int64, available: Int64)
    case incomplete
    case notAVideo
    case network(String)
    case tooManyRedirects

    public var errorDescription: String? {
        switch self {
        case .httpStatus(let code): localized("error.download_http_status", code)
        case .webPage(let vimeo):
            localized(vimeo ? "error.download_vimeo_page" : "error.download_web_page")
        case .notEnoughSpace(let needed, let available):
            localized("error.download_not_enough_space", UInt64(max(0, needed)).humanReadableBytes,
                      UInt64(max(0, available)).humanReadableBytes)
        case .incomplete: localized("error.download_incomplete")
        case .notAVideo: localized("error.download_not_a_video")
        case .network(let message): localized("error.download_network", message)
        case .tooManyRedirects: localized("error.download_too_many_redirects")
        }
    }
}

/// Downloads a video from an https link into a folder: a finished, probed file, or nothing.
public enum VideoDownload {

    /// Room to leave on the volume beyond the download itself.
    static let spaceMargin: Int64 = 256 * 1024 * 1024
    static let maxRedirects = 10
    /// How many bytes of a body of unknown length arrive between two looks at the free space.
    static let spaceCheckInterval: Int64 = 100 * 1024 * 1024

    /// Downloads `text` into `dir` and returns the path of the finished file.
    /// `progress` gets the bytes received and the total, when the server said it.
    public static func download(
      from text: String, toDirectory dir: String, allowLoopbackHTTP: Bool = false,
      progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> String {
        try await download(from: text, toDirectory: dir, allowLoopbackHTTP: allowLoopbackHTTP,
                           freeSpace: { DiskSpaceCheck.availableBytes(forPath: $0) },
                           isVimeoHost: { VideoDownloadPolicy.isVimeoHost($0) },
                           progress: progress)
    }

    /// `download` with the free-space and Vimeo-host checks injected, for tests.
    static func download(
      from text: String, toDirectory dir: String, allowLoopbackHTTP: Bool,
      freeSpace: @escaping @Sendable (String) -> UInt64?,
      isVimeoHost: @escaping @Sendable (String?) -> Bool,
      spaceCheckInterval: Int64 = VideoDownload.spaceCheckInterval,
      progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> String {
        let url = try VideoDownloadPolicy.check(text, allowLoopbackHTTP: allowLoopbackHTTP).get()
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // partial files an earlier star left in this folder when it was quit mid-download
        StaleTempFiles.cleanPartialDownloads(in: dir)
        try Task.checkCancellation()

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let state = Delegate(directory: dir, allowLoopbackHTTP: allowLoopbackHTTP,
                             freeSpace: freeSpace, isVimeoHost: isVimeoHost,
                             spaceCheckInterval: spaceCheckInterval, progress: progress)
        let session = URLSession(configuration: configuration, delegate: state, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 60
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        // nothing about the user or the machine
        request.setValue("star/\(Config.latestVersion)", forHTTPHeaderField: "User-Agent")
        // the byte count must match Content-Length
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let task = session.dataTask(with: request)

        let finish: Error?
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                    if state.start(done) { task.resume() }
                }
            } onCancel: {
                state.cancel()
                task.cancel()
            }
            finish = nil
        } catch {
            finish = error
        }
        state.closeFile()
        let partial = state.partialPath

        func discard() { if let partial { try? FileManager.default.removeItem(atPath: partial) } }
        do {
            if let failure = state.failure { throw failure }
            if Task.isCancelled { throw CancellationError() }
            if let finish {
                if (finish as? URLError)?.code == .cancelled { throw CancellationError() }
                throw VideoDownloadError.network(finish.localizedDescription)
            }
            guard let partial, let name = state.name else { throw VideoDownloadError.network("no response") }
            let received = state.received
            if let expected = state.expected, received != expected { throw VideoDownloadError.incomplete }
            progress(received, state.expected)

            guard await probeOffPool(partial) else { throw VideoDownloadError.notAVideo }
            let format = await formatName(partial)
            guard let ext = VideoDownloadNaming.extensionFor(
                    name: name, contentType: state.contentType, ffprobeFormatName: format)
            else { throw VideoDownloadError.notAVideo }
            let base = state.baseName
            try Task.checkCancellation()
            let target = VideoDownloadNaming.uniquePath(directory: dir, baseName: base, fileExtension: ext)
            try FileManager.default.moveItem(atPath: partial, toPath: target)
            return target
        } catch {
            discard()
            throw error
        }
    }

    private static func probeOffPool(_ path: String) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: VideoProbe.probe(videoAt: path) != nil)
            }
        }
    }

    private static func formatName(_ path: String) async -> String? {
        let output = try? await shellOutOffPool(
          to: ToolPaths.ffprobe,
          arguments: ["-v", "error", "-show_entries", "format=format_name",
                      "-of", "default=noprint_wrappers=1:nokey=1", path])
        return output?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Receives the response, the body and the redirects of one download.  Callbacks arrive one
    /// at a time on the session's queue; `lock` covers what the calling task reads.
    final class Delegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let directory: String
        private let allowLoopbackHTTP: Bool
        private let freeSpace: @Sendable (String) -> UInt64?
        private let isVimeoHost: @Sendable (String?) -> Bool
        private let progress: @Sendable (Int64, Int64?) -> Void
        private let spaceCheckInterval: Int64

        private let lock = NSLock()
        private var done: CheckedContinuation<Void, Error>?
        private var cancelled = false
        /// How the task ended, when it did so before there was a continuation to tell.
        private var completion: Result<Void, Error>?
        private var spaceCheckedAt: Int64 = 0
        private var _failure: VideoDownloadError?
        private var _partialPath: String?
        private var _name: String?
        private var _baseName = "video"
        private var _contentType: String?
        private var _expected: Int64?
        private var _received: Int64 = 0
        private var handle: FileHandle?
        private var redirects = 0
        private var lastReport = Date.distantPast

        init(directory: String, allowLoopbackHTTP: Bool,
             freeSpace: @escaping @Sendable (String) -> UInt64?,
             isVimeoHost: @escaping @Sendable (String?) -> Bool,
             spaceCheckInterval: Int64 = VideoDownload.spaceCheckInterval,
             progress: @escaping @Sendable (Int64, Int64?) -> Void) {
            self.directory = directory
            self.allowLoopbackHTTP = allowLoopbackHTTP
            self.freeSpace = freeSpace
            self.isVimeoHost = isVimeoHost
            self.spaceCheckInterval = spaceCheckInterval
            self.progress = progress
        }

        private func locked<T>(_ body: () -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body()
        }

        var failure: VideoDownloadError? { locked { _failure } }
        var partialPath: String? { locked { _partialPath } }
        var name: String? { locked { _name } }
        var baseName: String { locked { _baseName } }
        var contentType: String? { locked { _contentType } }
        var expected: Int64? { locked { _expected } }
        var received: Int64 { locked { _received } }

        /// Takes the continuation that waits for the task to end.  When the download was already
        /// cancelled, or the task has already ended, resumes it at once and returns false: there
        /// is no task to start.
        func start(_ continuation: CheckedContinuation<Void, Error>) -> Bool {
            let now = locked { () -> Result<Void, Error>? in
                if let ended = completion { return ended }
                if cancelled { return .failure(CancellationError()) }
                done = continuation
                return nil
            }
            guard let now else { return true }
            continuation.resume(with: now)
            return false
        }
        func cancel() { locked { cancelled = true } }

        func closeFile() {
            let file = locked { () -> FileHandle? in defer { handle = nil }; return handle }
            try? file?.close()
        }

        private func fail(_ error: VideoDownloadError) {
            locked { if _failure == nil { _failure = error } }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            // Refuse by answering nil only: the task then ends with the redirect response, which
            // `didReceive response` cancels because a failure is recorded.  Do not call
            // `task.cancel()` here: in swift-corelibs-foundation it leaves the "waiting for the
            // redirect handler" state, and the handler call that follows traps
            // (HTTPURLProtocol.swift: "Received callback for HTTP redirection, but we're not
            // waiting for it").
            redirects += 1
            if redirects > VideoDownload.maxRedirects {
                fail(.tooManyRedirects)
                completionHandler(nil)
                return
            }
            guard let next = request.url,
                  case .success = VideoDownloadPolicy.check(next.absoluteString,
                                                            allowLoopbackHTTP: allowLoopbackHTTP)
            else {
                fail(.network(request.url?.host ?? "redirect"))
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                        didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            guard failure == nil else { completionHandler(.cancel); return }
            guard let http = response as? HTTPURLResponse else {
                fail(.network("no response"))
                completionHandler(.cancel)
                return
            }
            guard http.statusCode == 200 else {
                fail(.httpStatus(http.statusCode))
                completionHandler(.cancel)
                return
            }
            let type = http.value(forHTTPHeaderField: "Content-Type")?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let lowered = type?.lowercased() ?? ""
            if lowered.hasPrefix("text/html") || lowered.hasPrefix("application/xhtml") {
                fail(.webPage(vimeo: isVimeoHost((http.url ?? dataTask.originalRequest?.url)?.host)))
                completionHandler(.cancel)
                return
            }
            // Known limit (#3908): swift-corelibs-foundation (seen with Swift 6.0.3 on Linux) converts
            // curl's Double content length with Int64().  A Content-Length from Int64.max - 511 to
            // Int64.max rounds to 2^63 and traps inside Foundation before this delegate is called, so
            // star cannot refuse it.  macOS is not affected.  Windows uses the same corelibs code, so
            // it is presumably affected too, but that is untested.
            let length = http.expectedContentLength
            let total: Int64? = length > 0 ? length : nil
            // an unknown size still needs the margin to start with
            guard hasRoom(for: total ?? 0) else {
                completionHandler(.cancel)
                return
            }
            let finalURL = http.url ?? dataTask.originalRequest?.url ?? URL(fileURLWithPath: "video")
            let name = VideoDownloadNaming.suggestedName(
              contentDisposition: http.value(forHTTPHeaderField: "Content-Disposition"),
              finalURL: finalURL, contentType: type)
            let ext = (name as NSString).pathExtension.lowercased()
            let base = videoFileExtensions.contains(ext)
              ? (name as NSString).deletingPathExtension : name
            let path = (directory as NSString)
              .appendingPathComponent(StaleTempFiles.partialDownloadName(baseName: base))
            guard FileManager.default.createFile(atPath: path, contents: nil),
                  let file = FileHandle(forWritingAtPath: path) else {
                fail(.network(path))
                completionHandler(.cancel)
                return
            }
            locked {
                _partialPath = path
                handle = file
                _name = name
                _baseName = base
                _contentType = type
                _expected = total
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard let file = locked({ handle }), failure == nil else { return }
            do {
                try file.write(contentsOf: data)
            } catch {
                fail(.network(error.localizedDescription))
                dataTask.cancel()
                return
            }
            let (received, total, report) = locked { () -> (Int64, Int64?, Bool) in
                _received += Int64(data.count)
                let now = Date()
                let due = now.timeIntervalSince(lastReport) >= 0.25
                if due { lastReport = now }
                return (_received, _expected, due)
            }
            if report { progress(received, total) }
            // nobody said how big this is, so look again as it grows
            if total == nil, spaceCheckDue(at: received), !hasRoom(for: 0) { dataTask.cancel() }
        }

        private func spaceCheckDue(at received: Int64) -> Bool {
            locked { () -> Bool in
                guard received - spaceCheckedAt >= spaceCheckInterval else { return false }
                spaceCheckedAt = received
                return true
            }
        }

        /// Whether `bytes` more fit on the volume with the margin to spare; records the failure
        /// when they do not.  `bytes` is whatever a server claimed, up to Int64.max (off Apple
        /// platforms the very largest claims never get here: see the known limit at the content length).
        private func hasRoom(for bytes: Int64) -> Bool {
            guard let free = freeSpace(directory) else { return true }
            let available = Int64(clamping: free)
            guard available - VideoDownload.spaceMargin < bytes else { return true }
            let (sum, overflow) = bytes.addingReportingOverflow(VideoDownload.spaceMargin)
            fail(.notEnoughSpace(needed: overflow ? .max : sum, available: available))
            return false
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let result: Result<Void, Error> = error.map { .failure($0) } ?? .success(())
            let continuation = locked { () -> CheckedContinuation<Void, Error>? in
                completion = result
                defer { done = nil }
                return done
            }
            continuation?.resume(with: result)
        }
    }
}
