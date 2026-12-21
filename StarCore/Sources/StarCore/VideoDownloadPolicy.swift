import Foundation

public enum VideoDownloadRefusal: Error, Equatable, LocalizedError {
    case notALink(String)
    case notHTTPS(String)
    case youTube

    public var errorDescription: String? {
        switch self {
        case .notALink(let text): localized("error.download_not_a_link", text)
        case .notHTTPS(let text): localized("error.download_not_https", text)
        case .youTube: localized("error.download_youtube")
        }
    }
}

public enum VideoDownloadPolicy {
    public static func looksLikeURL(_ text: String) -> Bool {
        let prefix = text.prefix(8).lowercased()
        return prefix.hasPrefix("http://") || prefix == "https://"
    }

    private static func normalizedHost(_ host: String?) -> String {
        var name = host?.lowercased() ?? ""
        if name.hasSuffix(".") { name.removeLast() }
        return name
    }

    private static func matches(_ host: String, domain: String) -> Bool {
        host == domain || host.hasSuffix("." + domain)
    }

    public static func isVimeoHost(_ host: String?) -> Bool {
        let name = normalizedHost(host)
        return matches(name, domain: "vimeo.com") || matches(name, domain: "vimeocdn.com")
    }

    public static func check(_ text: String, allowLoopbackHTTP: Bool = false)
        -> Result<URL, VideoDownloadRefusal>
    {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: input), let scheme = url.scheme?.lowercased(),
              let host = url.host, !host.isEmpty else { return .failure(.notALink(input)) }
        let name = normalizedHost(host)
        let loopback = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(name)
        guard scheme == "https" || (scheme == "http" && allowLoopbackHTTP && loopback) else {
            return .failure(.notHTTPS(input))
        }
        if matches(name, domain: "youtube.com") || name == "youtu.be"
            || matches(name, domain: "youtube-nocookie.com") {
            return .failure(.youTube)
        }
        guard name == "dropbox.com" || name == "www.dropbox.com",
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .success(url)
        }
        var items = parts.queryItems ?? []
        if !items.contains(where: { $0.name == "dl" }) {
            items.append(URLQueryItem(name: "dl", value: "1"))
        }
        for index in items.indices where items[index].name == "dl" && items[index].value == "0" {
            items[index].value = "1"
        }
        parts.queryItems = items
        guard let download = parts.url else { return .failure(.notALink(input)) }
        return .success(download)
    }
}
