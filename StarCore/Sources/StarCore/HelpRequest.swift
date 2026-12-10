import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

// "Get help with a problem": one `POST /v1/help` to the relay (`horizon_test_bench/relay/PROTOCOL.md`).

/// The body of `POST /v1/help`.  `system` is nil (encoded as `null`) when the user left the
/// machine details out.
public struct HelpRequest: Codable, Sendable, Equatable {
    public var summary: String
    public var description: String
    public var system: [String: String]?
    public var client: String
    /// The logs the request will upload afterwards, declared as `{ name, size }`.  Empty: none, and
    /// the key is left out.
    public var logs: [LogDeclaration]

    public struct LogDeclaration: Codable, Sendable, Equatable {
        public var name: String
        public var size: Int
        public init(name: String, size: Int) {
            self.name = name
            self.size = size
        }
    }

    public init(summary: String, description: String, system: [String: String]?, client: String,
                logs: [LogDeclaration] = []) {
        self.summary = summary
        self.description = description
        self.system = system
        self.client = client
        self.logs = logs
    }

    enum CodingKeys: String, CodingKey { case `protocol`, summary, description, system, client, logs }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        summary = try c.decode(String.self, forKey: .summary)
        description = try c.decode(String.self, forKey: .description)
        system = try c.decodeIfPresent([String: String].self, forKey: .system)
        client = try c.decode(String.self, forKey: .client)
        logs = try c.decodeIfPresent([LogDeclaration].self, forKey: .logs) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(1, forKey: .protocol)
        try c.encode(summary, forKey: .summary)
        try c.encode(description, forKey: .description)
        try c.encode(system, forKey: .system)   // nil encodes as null
        try c.encode(client, forKey: .client)
        if !logs.isEmpty { try c.encode(logs, forKey: .logs) }
    }
}

public struct HelpRequestResult: Codable, Sendable, Equatable {
    public let number: Int
    public let url: String
    /// Logs that were asked for but did not arrive.  The issue is open all the same.  Names are the
    /// uploaded files' (`<name>.txt.gz`).
    public var failedLogs: [String]

    public init(number: Int, url: String, failedLogs: [String] = []) {
        self.number = number
        self.url = url
        self.failedLogs = failedLogs
    }

    enum CodingKeys: String, CodingKey { case number, url, failedLogs }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        number = try c.decode(Int.self, forKey: .number)
        url = try c.decode(String.self, forKey: .url)
        failedLogs = try c.decodeIfPresent([String].self, forKey: .failedLogs) ?? []
    }
}

/// Why a help request did not go through.  Each case names the catalogue key the client shows
/// (the keys are added with the dialog).
public enum HelpRequestError: Error, Equatable, Sendable {
    case rateLimited
    case disabled
    /// The relay refused the request: 400/413 and the code it gave.
    case rejected(String)
    /// 5xx, or an answer that could not be read.
    case server
    case network(String)

    public var messageKey: String {
        switch self {
        case .rateLimited: return "help.error.rate_limited"
        case .disabled: return "help.error.disabled"
        case .rejected: return "help.error.rejected"
        case .server: return "help.error.server"
        case .network: return "help.error.network"
        }
    }

    /// The daemon's `error_code`: `rate_limited|disabled|rejected:<code>|server|network`.
    public var code: String {
        switch self {
        case .rateLimited: return "rate_limited"
        case .disabled: return "disabled"
        case .rejected(let code): return "rejected:\(code)"
        case .server: return "server"
        case .network: return "network"
        }
    }
}

public struct HelpRequestClient: Sendable {
    let baseURL: URL?
    let session: URLSession

    /// `baseURL` defaults to the horizon relay (`STAR_HORIZON_RELAY_URL` overrides it).
    public init(baseURL: URL? = HorizonRelay.baseURL(), session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    public func send(_ help: HelpRequest) async throws -> HelpRequestResult {
        try await send(help, logs: [])
    }

    /// Opens the issue, then uploads each log.  A log that fails does not undo the issue: its name
    /// comes back in `failedLogs`.  `onProgress(done, total)` counts logs uploaded (also tried).
    /// `help.logs` is replaced by the declaration of `logs`.
    public func send(_ help: HelpRequest, logs: [PreparedHelpLog],
                     onProgress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> HelpRequestResult {
        guard let baseURL else { throw HelpRequestError.network("no relay") }
        var help = help
        help.logs = logs.map { HelpRequest.LogDeclaration(name: $0.name, size: $0.data.count) }
        let body: Data
        do { body = try JSONEncoder().encode(help) } catch { throw HelpRequestError.server }
        let client = HorizonRelayClient(baseURL: baseURL, session: session)
        let posted: HorizonRelayClient.Help
        do {
            posted = try await client.postHelp(body)
        } catch let error as HorizonRelayError {
            throw Self.map(error)
        }
        var result = HelpRequestResult(number: posted.number, url: posted.url)
        guard !logs.isEmpty else { return result }
        guard let upload = posted.upload else {
            result.failedLogs = logs.map(\.name)
            return result
        }
        onProgress?(0, logs.count)
        for (index, log) in logs.enumerated() {
            do {
                try await client.putHelpLog(id: upload.id, token: upload.token, index: index, data: log.data)
            } catch {
                result.failedLogs.append(log.name)
            }
            onProgress?(index + 1, logs.count)
        }
        return result
    }

    static func map(_ error: HorizonRelayError) -> HelpRequestError {
        switch (error.status, error.code) {
        case (0, _): return .network(error.message ?? "network")
        case (429, _): return .rateLimited
        case (503, _): return .disabled
        case (400, let code), (413, let code): return .rejected(code)
        default: return .server
        }
    }
}
