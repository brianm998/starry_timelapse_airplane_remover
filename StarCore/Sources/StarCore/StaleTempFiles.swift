import Foundation
import logging
#if os(Windows)
import WinSDK
#endif

/// Leftovers of writes that never finished.
///
/// Every image and feature file star writes goes to a temp name of the form
/// `<name>.tmp.<pid>-<n>[.<ext>]` and is renamed into place, so a crash or a power cut leaves the
/// temp file behind and the real file untouched. Nothing ever removed the temp files; on a long
/// sequence with several crashes they are frame-sized and accumulate in the temp and output
/// directories. This removes the ones whose writer is gone.
public enum StaleTempFiles {

    /// The process id in a temp file's name, nil if `name` is not one of ours.
    public static func writerPID(inFileName name: String) -> Int32? {
        // `.tmp.<pid>-<n>` followed by an optional extension, at the end of the name
        guard let range = name.range(of: #"\.tmp\.(\d+)-\d+(\.[A-Za-z0-9]+)?$"#, options: .regularExpression)
        else { return nil }
        let match = name[range]                      // ".tmp.1234-5.tif"
        let afterTmp = match.dropFirst(5)            // "1234-5.tif"
        let digits = afterTmp.prefix { $0.isNumber }
        return Int32(digits)
    }

    /// Whether a process with this id exists (running, even if it is not ours to signal).
    public static func processIsAlive(_ pid: Int32) -> Bool {
        if pid <= 0 { return true }
        #if os(Windows)
        guard let process = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(pid)) else {
            // no such process is "invalid parameter"; anything else (access denied) means there is one
            return GetLastError() != DWORD(ERROR_INVALID_PARAMETER)
        }
        defer { _ = CloseHandle(process) }
        var exitCode: DWORD = 0
        guard GetExitCodeProcess(process, &exitCode) else { return true }
        return exitCode == 259    // STILL_ACTIVE: a process that has exited can still be opened while a handle is held
        #else
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM     // exists, but belongs to someone else
        #endif
    }

    /// Removes stale temp files; returns how many. A file is stale when it matches the pattern,
    /// its writer is not a live process (our own pid counts as live: a write of ours may be in
    /// flight) and it was last modified more than `minimumAge` ago (a writer on another machine
    /// sharing the storage has a pid we cannot check; its file keeps changing while it is written,
    /// so a file untouched that long is not in flight). A file whose date cannot be read is kept.
    /// `recursive` folders are searched through their subfolders, `topLevelOnly` ones only for the
    /// files directly in them. `isAlive` and `now` are injectable for tests.
    @discardableResult
    public static func clean(recursive: [String],
                             topLevelOnly: [String] = [],
                             minimumAge: TimeInterval = 15 * 60,
                             now: Date = Date(),
                             isAlive: (Int32) -> Bool = { StaleTempFiles.processIsAlive($0) }) -> Int
    {
        var removed = 0
        let fm = FileManager.default
        let cutoff = now.addingTimeInterval(-minimumAge)

        func consider(_ relative: String, in directory: String) {
            let name = relative.pathLastComponent
            guard let pid = writerPID(inFileName: name) else { return }
            if pid == ProcessInfo.processInfo.processIdentifier || isAlive(pid) { return }
            let path = (directory as NSString).appendingPathComponent(relative)
            guard let attributes = try? fm.attributesOfItem(atPath: path),
                  let modified = attributes[.modificationDate] as? Date,
                  modified < cutoff else { return }
            do {
                try fm.removeItem(atPath: path)
                removed += 1
            } catch {
                Log.w("could not remove stale temp file \(path): \(error)")
            }
        }

        for directory in recursive where !directory.isEmpty {
            guard let enumerator = fm.enumerator(atPath: directory) else { continue }
            for case let relative as String in enumerator { consider(relative, in: directory) }
        }
        for directory in topLevelOnly where !directory.isEmpty {
            guard let names = try? fm.contentsOfDirectory(atPath: directory) else { continue }
            for name in names {
                var isDirectory: ObjCBool = false
                let path = (directory as NSString).appendingPathComponent(name)
                if fm.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue { continue }
                consider(name, in: directory)
            }
        }
        if removed > 0 { Log.i("removed \(removed) stale temp file(s) left by an earlier run") }
        return removed
    }

    /// The sweep a build starts with: the sequence's temp folder (recursively) and its output
    /// sequence folder (top level only). Never `outputPath`, which is the folder that contains the
    /// sequence and may be a home directory or a shared volume.
    @discardableResult
    public static func clean(for config: Config) -> Int {
        clean(recursive: [config.tempOutputPath], topLevelOnly: [config.outputSequenceDirname])
    }
}
