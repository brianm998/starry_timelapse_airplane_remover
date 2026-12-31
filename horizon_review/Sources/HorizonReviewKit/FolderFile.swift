// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Why a frame or mask could not be shown.
public enum FrameImageError: Error, Equatable, Sendable, LocalizedError {
  case missing(String)
  case notDecodable(String)
  case outsideFolder(String)

  /// What a viewer says in place of the picture.
  public var reason: String {
    switch self {
    case .missing(let path): "\(path) is missing."
    case .notDecodable(let path): "\(path) is not an image that can be decoded."
    case .outsideFolder(let path): "\(path) leads outside its folder, so it was not opened."
    }
  }

  public var errorDescription: String? { reason }
}

/// A file named relative to its submission or sample folder. A submission is untrusted, so the file is
/// only ever opened through `resolved()`.
public struct FolderFile: Hashable, Sendable {
  public let folder: URL
  public let path: String

  public init(folder: URL, path: String) {
    self.folder = folder
    self.path = path
  }

  struct Resolved {
    /// With every link followed.
    let url: URL
    let size: Int
    /// Nanoseconds since 1970.
    let modified: Int
    let inode: UInt64
  }

  /// The real file, which is inside the real folder. Touches the file system: never call on the main thread.
  func resolved() throws -> Resolved {
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    guard !path.utf8.contains(0),
          !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
    else { throw FrameImageError.outsideFolder(path) }

    // The folder itself must be a real directory, not a link to somewhere else.
    var info = stat()
    guard lstat(folder.path, &info) == 0 else { throw FrameImageError.missing(path) }
    guard info.st_mode & S_IFMT == S_IFDIR else { throw FrameImageError.outsideFolder(path) }

    guard let base = Self.realPath(folder.path),
          let full = Self.realPath(folder.path + "/" + path)
    else { throw FrameImageError.missing(path) }
    guard full.hasPrefix(base + "/") else { throw FrameImageError.outsideFolder(path) }
    guard stat(full, &info) == 0 else { throw FrameImageError.missing(path) }
    // a pipe or a device would block or never end
    guard info.st_mode & S_IFMT == S_IFREG else { throw FrameImageError.notDecodable(path) }

    return Resolved(url: URL(filePath: full),
                    size: Int(info.st_size),
                    modified: Int(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int(info.st_mtimespec.tv_nsec),
                    inode: UInt64(info.st_ino))
  }

  private static func realPath(_ path: String) -> String? {
    guard let pointer = realpath(path, nil) else { return nil }
    defer { free(pointer) }
    return String(cString: pointer)
  }

  /// Where the reduced copy of a frame in `frames/` may be: the same stem in `frames-reduced/`.
  var reducedCopies: [FolderFile] {
    var parts = path.split(separator: "/").map(String.init)
    guard parts.count >= 2, parts[parts.count - 2] == "frames" else { return [] }
    let name = parts[parts.count - 1]
    let stem = (name as NSString).deletingPathExtension
    parts[parts.count - 2] = "frames-reduced"
    var names = [name]
    for ext in ["png", "tif", "tiff", "jpg", "jpeg"] where !names.contains("\(stem).\(ext)") {
      names.append("\(stem).\(ext)")
    }
    return names.map {
      parts[parts.count - 1] = $0
      return FolderFile(folder: folder, path: parts.joined(separator: "/"))
    }
  }
}
