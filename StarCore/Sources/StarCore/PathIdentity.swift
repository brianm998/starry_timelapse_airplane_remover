import Foundation

/// An absolute path with `.`, `..` and symlinks taken out, for telling whether two paths name the same file.
public func resolvedPath(_ path: String) -> String {
    URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
}

/// Whether two paths name the same file or folder, by any spelling: a symlink, `..`, or a different
/// case on a case-insensitive volume. A path that does not exist is never the same as one that does.
public func isSameFileSystemItem(_ a: String, _ b: String) -> Bool {
    let ra = resolvedPath(a)
    let rb = resolvedPath(b)
    let fm = FileManager.default
    let existsA = fm.fileExists(atPath: ra)
    let existsB = fm.fileExists(atPath: rb)
    if existsA != existsB { return false }
    if existsA, existsB,
       let attrsA = try? fm.attributesOfItem(atPath: ra),
       let attrsB = try? fm.attributesOfItem(atPath: rb),
       let deviceA = attrsA[.systemNumber] as? NSNumber,
       let deviceB = attrsB[.systemNumber] as? NSNumber,
       let inodeA = attrsA[.systemFileNumber] as? NSNumber,
       let inodeB = attrsB[.systemFileNumber] as? NSNumber
    {
        return deviceA == deviceB && inodeA == inodeB
    }
    #if os(Windows) || os(macOS)
    return ra.lowercased() == rb.lowercased()
    #else
    return ra == rb
    #endif
}
