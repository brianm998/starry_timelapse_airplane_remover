import Foundation
// WinSDK declares its own `UUID` (a typedef of `GUID`), which makes a bare `UUID` ambiguous
// with Foundation's.  Keep this import here, apart from code that uses `UUID`.
#if os(Windows)
import WinSDK
#endif

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

/// What came of trying to lock a file.
enum FileLockAttempt {
    case locked(HorizonUploadLock)
    /// Somebody else has it.
    case held
    /// No such file (and none was to be made), no permission, or a volume without file locks.
    case unsupported
}

/// Removes a directory only if nothing is in it; `FileManager.removeItem` would take what another process has just put there.
func removeDirectoryIfEmpty(_ path: String) {
    #if os(Windows)
    _ = path.withCString(encodedAs: UTF16.self) { RemoveDirectoryW($0) }
    #else
    _ = rmdir(path)
    #endif
}

/// An exclusive lock on a file, between processes and between uploaders in one process.  The
/// system drops it if the process dies.
final class HorizonUploadLock {
    #if os(Windows)
    private var handle: HANDLE?

    private init(handle: HANDLE) { self.handle = handle }

    static func attempt(path: String, create: Bool = true) -> FileLockAttempt {
        // shared with nobody: a second open fails until this handle closes
        let opened = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), 0, nil,
                        DWORD(create ? OPEN_ALWAYS : OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard let opened, opened != INVALID_HANDLE_VALUE else {
            return GetLastError() == DWORD(ERROR_SHARING_VIOLATION) ? .held : .unsupported
        }
        return .locked(HorizonUploadLock(handle: opened))
    }

    func release() {
        if let handle { CloseHandle(handle) }
        handle = nil
    }
    #else
    private var descriptor: Int32

    private init(descriptor: Int32) { self.descriptor = descriptor }

    static func attempt(path: String, create: Bool = true) -> FileLockAttempt {
        // not inherited by ffmpeg and the like, which would keep holding it
        let opened = open(path, (create ? O_CREAT : 0) | O_RDWR | O_CLOEXEC, 0o644)
        guard opened >= 0 else { return .unsupported }
        guard flock(opened, LOCK_EX | LOCK_NB) == 0 else {
            let busy = errno == EWOULDBLOCK
            close(opened)
            return busy ? .held : .unsupported
        }
        return .locked(HorizonUploadLock(descriptor: opened))
    }

    func release() {
        if descriptor >= 0 { close(descriptor) }
        descriptor = -1
    }
    #endif

    /// nil unless the lock was taken; the file is made if it is not there.
    convenience init?(path: String) {
        guard case .locked(let taken) = HorizonUploadLock.attempt(path: path) else { return nil }
        #if os(Windows)
        self.init(handle: taken.handle!)
        taken.handle = nil
        #else
        self.init(descriptor: taken.descriptor)
        taken.descriptor = -1
        #endif
    }

    deinit { release() }
}
