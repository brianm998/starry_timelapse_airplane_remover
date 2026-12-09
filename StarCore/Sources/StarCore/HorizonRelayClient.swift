import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking   // URLSession, URLRequest live here on Linux
#endif

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

// The five routes of the horizon submission relay, protocol 1
// (`horizon_test_bench/relay/PROTOCOL.md`).  One request per call: retrying is the uploader's.

/// Where horizon submissions are sent.
public enum HorizonRelay {
    /// The production relay (a Cloudflare Worker, `horizon_test_bench/relay/README.md`).
    /// `environmentKey` overrides it.
    public static let defaultBaseURL = "https://star-horizon-relay.brian-beholden.workers.dev"
    /// Replaces `defaultBaseURL` when set, for tests and the development relay.
    public static let environmentKey = "STAR_HORIZON_RELAY_URL"

    /// The relay to use, or nil when there is none.
    public static func baseURL(
      environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        var text = environment[environmentKey] ?? ""
        if text.isEmpty { text = defaultBaseURL }
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host != nil
        else { return nil }
        return url
    }
}

/// A request the relay refused, or that never got an answer (`status` 0, code `network`).
struct HorizonRelayError: Error, Equatable {
    let status: Int
    let code: String
    var message: String? = nil

    static func network(_ message: String) -> HorizonRelayError {
        HorizonRelayError(status: 0, code: "network", message: message)
    }
}

struct HorizonRelayClient: Sendable {

    struct File: Codable, Sendable, Equatable {
        let path: String
        let size: Int
        let sha256: String
    }

    struct Created: Decodable, Sendable {
        let id: String
        let partSize: Int
        enum CodingKeys: String, CodingKey { case id, partSize = "part_size" }
    }

    struct Parts: Decodable, Sendable {
        struct File: Decodable, Sendable {
            let index: Int
            let size: Int
            let received: [Int]
        }
        let state: String
        let partSize: Int
        let files: [File]
        enum CodingKeys: String, CodingKey { case state, files, partSize = "part_size" }
    }

    struct Completed: Decodable, Sendable {
        let issue: Int
        let url: String
    }

    private struct Refusal: Decodable {
        let error: String
        let message: String?
    }

    private struct Ignored: Decodable {}

    let baseURL: URL
    let session: URLSession

    /// `submission` is the bytes of `submission.json`.
    func create(submission: Data, files: [File]) async throws -> Created {
        let object = try JSONSerialization.jsonObject(with: submission)
        let list = files.map {
            ["path": $0.path, "size": $0.size, "sha256": $0.sha256] as [String: Any]
        }
        let body = try JSONSerialization.data(
          withJSONObject: ["protocol": 1, "submission": object, "files": list] as [String: Any])
        var request = request("POST", "v1/submissions", timeout: 60)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let created: Created = try await send(request, body: body)
        // the id becomes part of later URLs
        guard created.id.count == 16, created.id.allSatisfy(\.isHexDigit), created.partSize > 0
        else { throw HorizonRelayError(status: 502, code: "bad_response") }
        return created
    }

    struct Help: Decodable, Sendable {
        let number: Int
        let url: String
        /// Present when the request declared logs and the relay made room for them.
        let upload: Upload?

        struct Upload: Decodable, Sendable {
            let id: String
            let token: String
        }
    }

    /// `POST /v1/help`; `body` is the request's JSON.
    func postHelp(_ body: Data) async throws -> Help {
        var request = request("POST", "v1/help", timeout: 30)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try await send(request, body: body)
    }

    /// `PUT /v1/help/<id>/logs/<index>`: one gzipped log, once.
    func putHelpLog(id: String, token: String, index: Int, data: Data) async throws {
        guard id.count == 16, id.allSatisfy(\.isHexDigit) else {
            throw HorizonRelayError(status: 502, code: "bad_response")
        }
        var request = request("PUT", "v1/help/\(id)/logs/\(index)", timeout: 60)
        request.setValue("application/gzip", forHTTPHeaderField: "Content-Type")
        request.setValue(token, forHTTPHeaderField: "x-help-token")
        let _: Ignored = try await send(request, body: data)
    }

    func parts(_ id: String) async throws -> Parts {
        try await send(request("GET", "v1/submissions/\(id)/parts", timeout: 60))
    }

    /// `onProgress` is told how many bytes of this part have left, a few times a second; none
    /// of its calls is still running when this returns.
    func putPart(_ id: String, file: Int, part: Int, data: Data,
                 interval: TimeInterval,
                 onProgress: @escaping @Sendable (Int) async -> Void) async throws
    {
        var request = request("PUT", "v1/submissions/\(id)/files/\(file)/parts/\(part)",
                              timeout: 120)
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let _: Ignored = try await send(request, body: data, interval: interval,
                                        onProgress: onProgress)
    }

    func complete(_ id: String) async throws -> Completed {
        try await send(request("POST", "v1/submissions/\(id)/complete", timeout: 120),
                       body: Data())
    }

    func delete(_ id: String) async throws {
        let _: Ignored = try await send(request("DELETE", "v1/submissions/\(id)", timeout: 60))
    }

    // MARK: - Transport

    private func request(_ method: String, _ path: String, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = method
        // how long nothing may move, not how long the whole request may take
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        // nothing about the user or the machine
        request.setValue("star", forHTTPHeaderField: "User-Agent")
        return request
    }

    private func send<T: Decodable>(
      _ request: URLRequest, body: Data? = nil,
      interval: TimeInterval = 0,
      onProgress: (@Sendable (Int) async -> Void)? = nil
    ) async throws -> T {
        let (data, status) = try await exchange(request, body: body, interval: interval,
                                                onProgress: onProgress)
        guard (200..<300).contains(status) else {
            let refusal = try? JSONDecoder().decode(Refusal.self, from: data)
            throw HorizonRelayError(status: status, code: refusal?.error ?? "http_\(status)",
                                    message: refusal?.message)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw HorizonRelayError(status: 502, code: "bad_response")
        }
    }

    /// A completion-handler task, which FoundationNetworking has too, cancelled with the
    /// calling task.
    private func exchange(
      _ request: URLRequest, body: Data?, interval: TimeInterval,
      onProgress: (@Sendable (Int) async -> Void)?
    ) async throws -> (Data, Int) {
        try Task.checkCancellation()
        let (results, continuation) =
          AsyncStream<Result<(Data, Int), HorizonRelayError>>.makeStream()
        let finish: @Sendable (Data?, URLResponse?, Error?) -> Void = { data, response, error in
            if let http = response as? HTTPURLResponse, error == nil {
                continuation.yield(.success((data ?? Data(), http.statusCode)))
            } else {
                continuation.yield(.failure(.network(error?.localizedDescription
                                                       ?? "no response")))
            }
            continuation.finish()
        }
        let task: URLSessionTask
        if let body, !body.isEmpty {
            task = session.uploadTask(with: request, from: body, completionHandler: finish)
        } else {
            var request = request
            request.httpBody = body
            task = session.dataTask(with: request, completionHandler: finish)
        }
        let result = await withTaskCancellationHandler {
            task.resume()
            let poll = onProgress.map { report in
                Task {
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                        if Task.isCancelled { break }
                        await report(Int(task.countOfBytesSent))
                    }
                }
            }
            // a task of its own: a cancelled caller still waits for URLSession to let go
            let result = await Task { () -> Result<(Data, Int), HorizonRelayError>? in
                for await result in results { return result }
                return nil
            }.value
            poll?.cancel()
            await poll?.value
            return result
        } onCancel: {
            task.cancel()
        }
        try Task.checkCancellation()
        guard let result else { throw HorizonRelayError.network("no response") }
        return try result.get()
    }
}
