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

/// An exclusive lock on a file, between processes and between uploaders in one process.  The
/// system drops it if the process dies.
final class HorizonUploadLock {
    #if os(Windows)
    private var handle: HANDLE?

    init?(path: String) {
        // shared with nobody: a second open fails until this handle closes
        let opened = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), 0, nil,
                        DWORD(OPEN_ALWAYS), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard let opened, opened != INVALID_HANDLE_VALUE else { return nil }
        handle = opened
    }

    func release() {
        if let handle { CloseHandle(handle) }
        handle = nil
    }
    #else
    private var descriptor: Int32

    init?(path: String) {
        // not inherited by ffmpeg and the like, which would keep holding it
        let opened = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        guard opened >= 0 else { return nil }
        guard flock(opened, LOCK_EX | LOCK_NB) == 0 else {
            close(opened)
            return nil
        }
        descriptor = opened
    }

    func release() {
        if descriptor >= 0 { close(descriptor) }
        descriptor = -1
    }
    #endif

    deinit { release() }
}
