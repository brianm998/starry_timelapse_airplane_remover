import Foundation
import StarCoreC
import StarCppBridge

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

#if canImport(Darwin)
import Darwin
#endif

/// A description of the machine star runs on, sent with a help request.  Ordered key/value
/// entries that obey the relay's rules (`POST /v1/help`, `horizon_test_bench/relay/PROTOCOL.md`).
/// No entry is a path, and the home directory and user name never appear in a value.
public struct SystemReport: Sendable, Equatable {

    public struct Entry: Sendable, Equatable {
        public let key: String
        public let value: String

        public init(key: String, value: String) {
            self.key = key
            self.value = value
        }
    }

    /// The relay's limits on `system`.
    public static let maxEntries = 64
    public static let maxValueLength = 500

    public let entries: [Entry]

    public var dictionary: [String: String] {
        Dictionary(entries.map { ($0.key, $0.value) }, uniquingKeysWith: { _, last in last })
    }

    public init(entries: [Entry]) { self.entries = entries }

    /// Whether the relay accepts this key: `^[a-z0-9_.]{1,48}$`.
    public static func isValidKey(_ key: String) -> Bool {
        let count = key.utf8.count
        return count >= 1 && count <= 48
          && key.utf8.allSatisfy { ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57)
                                   || $0 == 95 || $0 == 46 }
    }

    /// The report for this machine.  `client` is `gui`, `desktop` or `cli`; `extra` entries are
    /// merged in (later wins) and dropped when they break the relay's rules.
    public static func current(client: String, extra: [String: String] = [:]) -> SystemReport {
        var raw: [(String, String)] = []
        func add(_ key: String, _ value: String?) {
            let text = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            raw.append((key, text.isEmpty ? "unknown" : text))
        }
        let info = ProcessInfo.processInfo
        add("star.version", Config.latestVersion)
        add("star.client", client)
        #if DEBUG
        add("star.build", "Debug")
        #else
        add("star.build", "Release")
        #endif
        add("os.name", osName)
        add("os.version", osVersion(info))
        add("os.arch", arch)
        add("os.translated", translated)
        add("cpu.model", cpuModel)
        let physical = star_physical_core_count()
        add("cpu.cores.physical", physical > 0 ? String(physical) : nil)
        add("cpu.cores.logical", String(info.activeProcessorCount))
        add("hw.model", hardwareModel)
        add("memory.total", size(info.physicalMemory))
        add("disk.scratch_free", freeDisk)
        add("gpu.name", GPUCapability.deviceName())
        add("gpu.available", String(GPUCapability.isAvailable()))
        add("gpu.full_acceleration", String(GPUCapability.hasFullAcceleration()))
        add("gpu.merge_forced_off", String(GPUCapability.mergeForcedOff()))
        add("ui.language", StarLocalization.shared.currentCode)
        add("locale", Locale.current.identifier)

        for key in extra.keys.sorted() {
            guard let value = extra[key] else { continue }
            raw.removeAll { $0.0 == key }
            raw.append((key, value))
        }

        var seen = Set<String>()
        var out: [Entry] = []
        for (key, value) in raw {
            guard isValidKey(key) else { continue }
            var clean = scrub(value)
            if clean.looksLikePath { continue }
            if clean.count > maxValueLength { clean = String(clean.prefix(maxValueLength)) }
            if clean.isEmpty || !seen.insert(key).inserted { continue }
            out.append(Entry(key: key, value: clean))
            if out.count == maxEntries { break }
        }
        return SystemReport(entries: out)
    }

    // MARK: - Privacy

    /// The home directory becomes `~` and the user name `<user>`.
    static func scrub(_ text: String) -> String {
        var text = text
        let home = NSHomeDirectory()
        if home.count > 1, home != "/" { text = text.replacingOccurrences(of: home, with: "~") }
        let user = NSUserName()
        if user.count > 0 { text = text.replacingOccurrences(of: user, with: "<user>") }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Probes (a failing one gives nil, never an error)

    static func size(_ bytes: UInt64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var value = Double(bytes)
        var unit = 0
        while value >= 1024, unit < units.count - 1 { value /= 1024; unit += 1 }
        return unit == 0 ? "\(bytes) B" : String(format: "%.1f %@", value, units[unit])
    }

    private static var osName: String {
        #if os(macOS)
        return "macOS"
        #elseif os(Linux)
        return "Linux"
        #elseif os(Windows)
        return "Windows"
        #else
        return "unknown"
        #endif
    }

    private static func osVersion(_ info: ProcessInfo) -> String {
        var text = info.operatingSystemVersionString
        #if os(Linux)
        if let release = (try? String(contentsOfFile: "/etc/os-release", encoding: .utf8))
            ?? (try? String(contentsOfFile: "/usr/lib/os-release", encoding: .utf8))
        {
            for line in release.split(separator: "\n") where line.hasPrefix("PRETTY_NAME=") {
                let name = line.dropFirst("PRETTY_NAME=".count)
                  .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                if !name.isEmpty { text += " (\(name))" }
            }
        }
        #endif
        return text
    }

    private static var arch: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }

    #if canImport(Darwin)
    private static func sysctlString(_ name: String) -> String? {
        var length = 0
        guard sysctlbyname(name, nil, &length, nil, 0) == 0, length > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: length)
        guard sysctlbyname(name, &buffer, &length, nil, 0) == 0 else { return nil }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }
    #endif

    private static var translated: String? {
        #if canImport(Darwin)
        var value: Int32 = 0
        var length = MemoryLayout<Int32>.size
        guard sysctlbyname("sysctl.proc_translated", &value, &length, nil, 0) == 0 else {
            return "false"   // the key is absent on Intel Macs
        }
        return value == 1 ? "true" : "false"
        #else
        return "false"
        #endif
    }

    private static var cpuModel: String? {
        #if canImport(Darwin)
        return sysctlString("machdep.cpu.brand_string")
        #elseif os(Linux)
        guard let text = try? String(contentsOfFile: "/proc/cpuinfo", encoding: .utf8) else {
            return nil
        }
        for line in text.split(separator: "\n") where line.hasPrefix("model name") {
            if let colon = line.firstIndex(of: ":") {
                return String(line[line.index(after: colon)...])
            }
        }
        return nil
        #elseif os(Windows)
        return ProcessInfo.processInfo.environment["PROCESSOR_IDENTIFIER"]
        #else
        return nil
        #endif
    }

    private static var hardwareModel: String? {
        #if canImport(Darwin)
        return sysctlString("hw.model")
        #else
        return "n/a"
        #endif
    }

    /// Free space on the volume holding the working directory: a size, never the path.
    private static var freeDisk: String? {
        let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        if let attributes = try? FileManager.default.attributesOfFileSystem(forPath: url.path),
           let free = attributes[.systemFreeSize] as? NSNumber
        {
            return size(free.uint64Value)
        }
        return nil
    }
}

private extension String {
    /// An absolute path: Unix `/x`, Windows `C:\` or `\\`, or `~/`.
    var looksLikePath: Bool {
        if hasPrefix("/") || hasPrefix("~/") || hasPrefix("\\\\") { return true }
        let chars = Array(prefix(3))
        if chars.count == 3, chars[0].isLetter, chars[1] == ":", chars[2] == "\\" || chars[2] == "/" {
            return true
        }
        return false
    }
}
