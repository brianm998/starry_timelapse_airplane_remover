import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking   // URLSession, URLRequest live here on Linux
#endif
import logging

/*

 - fetch releases
 - compare latest release to current version
 - return download url if version is newer
 
 */

public struct ReleaseVersion: CustomStringConvertible {

    let major: Int
    let minor: Int
    let patch: Int

    /// Three numbers, optionally followed by a build number ("1.0.1-2", the form release tags take),
    /// which is dropped: two builds of one version compare as equal.
    init?(_ versionString: String) {
        var components = versionString.components(separatedBy: ".")
        if components.count == 3,
           let dash = components[2].firstIndex(of: "-")
        {
            let build = components[2][components[2].index(after: dash)...]
            guard !build.isEmpty, build.allSatisfy({ "0"..."9" ~= $0 }) else { return nil }
            components[2] = String(components[2][..<dash])
        }
        if components.count == 3,
           let majorVersion = Int(components[0]),
           let minorVersion = Int(components[1]),
           let patchVersion = Int(components[2])
        {
            self.major = majorVersion
            self.minor = minorVersion
            self.patch = patchVersion
        } else {
            return nil
        }
    }

    public var description: String {
        "\(major).\(minor).\(patch)"
    }
    
    public static func > (lhs: ReleaseVersion, rhs: ReleaseVersion) -> Bool {
        if lhs.major > rhs.major { return true }
        if lhs.major < rhs.major { return false }
        // major versions are equal
        if lhs.minor > rhs.minor { return true }
        if lhs.minor < rhs.minor { return false }
        // minor versions are equal
        if lhs.patch > rhs.patch { return true }

        // patch versions are equal or rhs is higher (dev build)
        return false
    }
}

public enum ReleaseType {
    case gui
    case cli
}

public func newRelease() async -> GitHubRelease? {
    do {
        let releases = try await fetchReleases()
        if let release = newerRelease(than: Config.latestVersion, in: releases) {
            Log.i("newer release \(release.tagName)")
            return release
        }
    } catch {
        Log.w("unable to get releases: \(error)")
    }

    return nil                  // no newer release was found
}

/// The highest-versioned published release that is newer than `running`, whatever order `releases` is in.
/// Drafts are not releases yet and prereleases are not offered; tags that are not a version are skipped. Nil if there is none.
func newerRelease(than running: String, in releases: [GitHubRelease]) -> GitHubRelease? {
    guard let current = ReleaseVersion(running) else { return nil }
    var best: (release: GitHubRelease, version: ReleaseVersion)?
    for release in releases where !release.draft && !release.prerelease {
        guard let version = release.version, version > current else { continue }
        if let b = best, !(version > b.version) { continue }
        best = (release, version)
    }
    return best?.release
}

func fetchReleases() async throws -> [GitHubRelease] {
    if let url = URL(string: "https://api.github.com/repos/brianm998/starry_timelapse_airplane_remover/releases") {
        let (data, _) = try await URLSession.shared.data(from: url)
        return try decodeReleases(data)
    } else {
        Log.w("Unable to fetch releases because of an invalid url")
        return []
    }
}

/// Decodes GitHub's release list one element at a time: an element that does not decode is skipped (and counted in the log), so one
/// malformed release does not hide the rest. A body that is not an array throws.
func decodeReleases(_ data: Data) throws -> [GitHubRelease] {
    struct Lossy: Decodable {
        let value: GitHubRelease?
        init(from decoder: Decoder) throws {
            value = try? GitHubRelease(from: decoder)
        }
    }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let elements = try decoder.decode([Lossy].self, from: data)
    let releases = elements.compactMap(\.value)
    if releases.count < elements.count {
        Log.w("skipped \(elements.count - releases.count) release(s) that could not be decoded")
    }
    return releases
}
