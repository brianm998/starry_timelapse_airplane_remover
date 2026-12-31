import Foundation
import logging

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

/// Another star has the sequence open.
public struct SequenceInUse: LocalizedError, CustomStringConvertible, Equatable {
    public let client: SequenceOwnership.Client
    /// The temp folder that was asked for.
    public let folder: String

    public init(client: SequenceOwnership.Client, folder: String) {
        self.client = client
        self.folder = folder
    }

    public var description: String { localized("ui.sequence_in_use", client.displayName) }
    public var errorDescription: String? { description }
}

/// One star process at a time works on a sequence: each owner holds a lock on a file of its own under
/// `<temp folder>/owners/`, with a `.json` beside it saying who it is.  The system drops the lock when the process dies,
/// however it dies, so a file that can be locked is a leftover and is removed.  Where no lock can be had (an unwritable
/// folder, a volume without file locks) nobody is refused.
///
/// Claims are counted per process, so one process can open a sequence it already has open.
public enum SequenceOwnership {

    public enum Client: String, Sendable, Codable {
        case cli, gui, desktop, unknown

        /// The keys are written out in full for i18n/client_parity.py.
        public var displayName: String {
            switch self {
            case .cli: localized("sequence_client.cli")
            case .gui: localized("sequence_client.gui")
            case .desktop: localized("sequence_client.desktop")
            case .unknown: localized("sequence_client.unknown")
            }
        }
    }

    /// Who an owner says it is.  Kept apart from the lock file, which on Windows nobody else can read.
    /// No host name: `ProcessInfo.hostName` looks it up on the network, which can hold up opening a sequence for half a minute.
    struct Record: Codable {
        var client: String
        var pid: Int32
        var startedAt: Date
    }

    public static let folderName = "owners"

    public static func ownersFolder(in folder: String) -> String { "\(key(folder))/\(folderName)" }

    /// One spelling for a folder whether or not it is there yet: symlinks are only followed in what exists, so the part
    /// that does is resolved and the rest put back on the end.
    public static func key(_ folder: String) -> String {
        let url = URL(fileURLWithPath: folder).standardizedFileURL
        let parent = url.deletingLastPathComponent().path
        if FileManager.default.fileExists(atPath: url.path) || parent == url.path { return resolvedPath(url.path) }
        return (key(parent) as NSString).appendingPathComponent(url.lastPathComponent)
    }

    /// The temp folder the sequence of a video's frames will have, known before any of them is extracted: `framesParent` as
    /// `VideoFrameSource.outputFolder` takes it, and the output beside the frames unless `outputPath` says otherwise.
    public static func workingFolder(forVideoAt videoPath: String, framesParent: String? = nil, outputPath: String? = nil) -> String {
        let frames = VideoFrameSource.outputFolder(forVideoAt: videoPath, in: framesParent) as NSString
        let parent = frames.deletingLastPathComponent.isEmpty ? "." : frames.deletingLastPathComponent
        return Config(outputPath: outputPath ?? parent, imageSequenceName: frames.lastPathComponent, imageSequencePath: parent,
                      writeOutlierGroupFiles: false, writeFramePreviewFiles: false,
                      writeFrameProcessedPreviewFiles: false, writeFrameThumbnailFiles: false).tempOutputPath
    }

    /// Takes the sequence whose temp folder is `folder`.  Throws `SequenceInUse` when another process has it, unless
    /// `openAnyway`, which takes it alongside them.
    public static func claim(folder: String, client: Client, openAnyway: Bool = false) throws -> SequenceClaim {
        guard !folder.isEmpty else { return SequenceClaim(key: nil) }
        let key = key(folder)
        registryLock.lock()
        defer { registryLock.unlock() }
        if registry[key] != nil {
            registry[key]!.count += 1
            return SequenceClaim(key: key)
        }
        guard let owned = record(in: key, client: client) else {
            Log.w("cannot lock \(key): not checking whether another star has this sequence open")
            return SequenceClaim(key: nil)
        }
        if let other = scan(key, excluding: owned.id), !openAnyway {
            remove(owned, from: key)
            throw SequenceInUse(client: other, folder: key)
        }
        registry[key] = owned
        return SequenceClaim(key: key)
    }

    /// The client of another live process that has `folder`, nil when there is none.  Removes leftovers on the way.
    public static func otherOwner(folder: String) -> Client? {
        guard !folder.isEmpty else { return nil }
        let key = key(folder)
        registryLock.lock()
        defer { registryLock.unlock() }
        return scan(key, excluding: registry[key]?.id)
    }

    /// Whether this process has claimed `folder`.
    public static func holds(folder: String) -> Bool {
        registryLock.lock()
        defer { registryLock.unlock() }
        return registry[key(folder)] != nil
    }

    /// Gives up everything this process has, for a process that is quitting.
    public static func releaseAll() {
        registryLock.lock()
        defer { registryLock.unlock() }
        for (key, owned) in registry { remove(owned, from: key) }
        registry = [:]
    }

    /// For tests: an owner as another process would be, outside this process's count.  It goes when the result is released.
    public static func holdAsAnotherProcess(folder: String, client: Client) -> ForeignSequenceOwner? {
        let key = key(folder)
        return record(in: key, client: client).map { ForeignSequenceOwner(folder: key, owned: $0) }
    }

    // MARK: - the files

    struct Owned {
        let id: String
        let lock: HorizonUploadLock
        /// Whether the temp folder was made to hold the lock, and so goes with it if nothing else was put there.
        var madeFolder = false
        var count = 1
    }

    private static let registryLock = NSLock()
    nonisolated(unsafe) private static var registry: [String: Owned] = [:]

    private static func record(in folder: String, client: Client) -> Owned? {
        let owners = "\(folder)/\(folderName)"
        let madeFolder = !FileManager.default.fileExists(atPath: folder)
        // twice: the last owner leaving may take the folder away between its making and ours
        for _ in 0..<2 {
            try? FileManager.default.createDirectory(atPath: owners, withIntermediateDirectories: true)
            let id = UUID().uuidString
            let path = "\(owners)/\(id).lock"
            #if os(Windows)
            // opened unshared, so it is locked from the moment it is there
            let made = path
            #else
            // locked before it has the name a scanner looks for, which would otherwise find it free and remove it
            let made = "\(owners)/\(id).new"
            #endif
            guard case .locked(let lock) = HorizonUploadLock.attempt(path: made) else { continue }
            if made != path, rename(made, path) != 0 {
                try? FileManager.default.removeItem(atPath: made)
                lock.release()
                continue
            }
            let record = Record(client: client.rawValue, pid: ProcessInfo.processInfo.processIdentifier, startedAt: Date())
            if let data = try? JSONEncoder().encode(record) {
                try? data.write(to: URL(fileURLWithPath: "\(owners)/\(id).json"), options: .atomic)
            }
            return Owned(id: id, lock: lock, madeFolder: madeFolder)
        }
        return nil
    }

    fileprivate static func remove(_ owned: Owned, from folder: String) {
        let owners = "\(folder)/\(folderName)"
        #if os(Windows)
        owned.lock.release()   // an open unshared file cannot be deleted; the name is never used again
        #endif
        try? FileManager.default.removeItem(atPath: "\(owners)/\(owned.id).lock")
        try? FileManager.default.removeItem(atPath: "\(owners)/\(owned.id).json")
        owned.lock.release()
        removeDirectoryIfEmpty(owners)
        // never a folder that was there before and is not star's (a config that names "." as its temp folder, say)
        if owned.madeFolder || (folder as NSString).lastPathComponent.hasPrefix("star_temp_") {
            removeDirectoryIfEmpty(folder)
        }
    }

    private static func scan(_ folder: String, excluding own: String?) -> Client? {
        let fileManager = FileManager.default
        let owners = "\(folder)/\(folderName)"
        guard let names = try? fileManager.contentsOfDirectory(atPath: owners) else { return nil }
        var found: Client?
        for name in names where name.hasSuffix(".lock") {
            let id = String(name.dropLast(".lock".count))
            if id == own { continue }
            let json = "\(owners)/\(id).json"
            switch HorizonUploadLock.attempt(path: "\(owners)/\(name)", create: false) {
            case .held:
                let record = fileManager.contents(atPath: json).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
                found = record.flatMap { Client(rawValue: $0.client) } ?? .unknown
            case .locked(let lock):
                #if os(Windows)
                lock.release()
                #endif
                try? fileManager.removeItem(atPath: "\(owners)/\(name)")
                try? fileManager.removeItem(atPath: json)
                lock.release()
            case .unsupported:
                break
            }
        }
        // a record whose lock is gone; the lock is always there first, so look again rather than trust the listing
        for name in names where name.hasSuffix(".json") {
            let id = String(name.dropLast(".json".count))
            if !fileManager.fileExists(atPath: "\(owners)/\(id).lock") {
                try? fileManager.removeItem(atPath: "\(owners)/\(name)")
            }
        }
        // what a process that died between making its lock and naming it left
        for name in names where name.hasSuffix(".new") {
            let path = "\(owners)/\(name)"
            guard let made = (try? fileManager.attributesOfItem(atPath: path))?[.modificationDate] as? Date,
                  Date().timeIntervalSince(made) > 60,
                  case .locked(let lock) = HorizonUploadLock.attempt(path: path, create: false) else { continue }
            try? fileManager.removeItem(atPath: path)
            lock.release()
        }
        return found
    }

    fileprivate static func release(key: String) {
        registryLock.lock()
        defer { registryLock.unlock() }
        guard let owned = registry[key] else { return }
        if owned.count > 1 {
            registry[key]!.count -= 1
        } else {
            registry[key] = nil
            remove(owned, from: key)
        }
    }
}

/// One claim on a sequence, given up by `release` or by going out of use.
public final class SequenceClaim: @unchecked Sendable {
    private let lock = NSLock()
    private var key: String?

    fileprivate init(key: String?) { self.key = key }

    public func release() {
        lock.lock()
        let held = key
        key = nil
        lock.unlock()
        if let held { SequenceOwnership.release(key: held) }
    }

    deinit { release() }
}

/// See `SequenceOwnership.holdAsAnotherProcess`.
public final class ForeignSequenceOwner {
    private let folder: String
    private var owned: SequenceOwnership.Owned?

    fileprivate init(folder: String, owned: SequenceOwnership.Owned) {
        self.folder = folder
        self.owned = owned
    }

    public func release() {
        if let owned { SequenceOwnership.remove(owned, from: folder) }
        owned = nil
    }

    deinit { release() }
}
