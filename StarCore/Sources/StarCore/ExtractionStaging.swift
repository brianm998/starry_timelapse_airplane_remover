import Foundation
// Only `RemoveDirectoryW` is wanted from WinSDK; it declares a `UUID` of its own, so no bare `UUID` in this file.
#if os(Windows)
import WinSDK
#endif

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

/// The staging folders under `<frames folder>/.extracting`, one for each ffmpeg, named `<owner pid>-<run token>-<worker id>`.
/// Another star may be extracting the same video into the same frames folder, so a star removes only its own and those of
/// processes that are gone.
enum ExtractionStaging {

    /// How long a folder that names no owner must have been left alone before it counts as abandoned on Windows, where the
    /// command lines of running ffmpegs cannot be listed cheaply.
    static let unownedMinimumAge: TimeInterval = 15 * 60

    static func folderName(pid: Int32, token: String, worker: Int) -> String { "\(pid)-\(token)-\(worker)" }

    /// The owner named by a staging folder, nil for any other name (an earlier star's `<run token>-<worker id>`, say).
    static func owner(ofFolderName name: String) -> (pid: Int32, token: String)? {
        let fields = name.split(separator: "-", omittingEmptySubsequences: false)
        guard fields.count == 3, let pid = Int32(fields[0]), pid > 0, Int(fields[2]) != nil else { return nil }
        return (pid, String(fields[1]))
    }

    /// Whether a star that is running has a staging folder under `root`, and so is extracting into the folder holding it.  Another
    /// process's folder counts while that process is alive.  One of this process counts only when `ownToken` names the asking
    /// source and the folder is another source's; with a nil token none of this process's count.  Folders that name no owner
    /// are ignored, and a missing `root` has nobody in it.
    static func hasLiveOwner(inRoot root: String,
                             countingOwnProcessExcept ownToken: String?,
                             ownPid: Int32 = ProcessInfo.processInfo.processIdentifier,
                             isAlive: (Int32) -> Bool = { StaleTempFiles.processIsAlive($0) }) -> Bool
    {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root) else { return false }
        return names.contains { name in
            guard let owner = owner(ofFolderName: name) else { return false }
            if owner.pid == ownPid { return ownToken != nil && owner.token != ownToken }
            return isAlive(owner.pid)
        }
    }

    /// Removes what is under `root` that nobody is using, then `root` itself if that emptied it.  A folder with an owner goes
    /// if it is this source's (`ownToken`) or its owner is not running; another source of this process keeps its own.  A
    /// folder without an owner goes unless `isBeingWritten` says so; it is given those names all at once.
    static func removeAbandoned(inRoot root: String,
                                ownToken: String,
                                ownPid: Int32 = ProcessInfo.processInfo.processIdentifier,
                                isAlive: (Int32) -> Bool = { StaleTempFiles.processIsAlive($0) },
                                isBeingWritten: ([String]) -> Set<String>)
    {
        let fileManager = FileManager.default
        guard let names = try? fileManager.contentsOfDirectory(atPath: root) else { return }
        var abandoned: [String] = []
        var unowned: [String] = []
        for name in names {
            if let owner = owner(ofFolderName: name) {
                if owner.token == ownToken || (owner.pid != ownPid && !isAlive(owner.pid)) { abandoned.append(name) }
            } else {
                unowned.append(name)
            }
        }
        if !unowned.isEmpty {
            let written = isBeingWritten(unowned)
            abandoned += unowned.filter { !written.contains($0) }
        }
        for name in abandoned { try? fileManager.removeItem(atPath: "\(root)/\(name)") }
        removeIfEmpty(root)
    }

    /// Not `FileManager.removeItem`, which would take with it a folder another star made after a look had found `root` empty.
    private static func removeIfEmpty(_ directory: String) {
        #if os(Windows)
        _ = directory.withCString(encodedAs: UTF16.self) { RemoveDirectoryW($0) }
        #else
        _ = rmdir(directory)
        #endif
    }
}
