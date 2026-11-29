import Foundation

/// The `NSString` path questions, safe to ask of any string on Linux.
///
/// swift-corelibs Foundation (seen with Swift 6.0.3) traps in `String._startOfLastPathComponent`, which requires
/// more than one character, so `("a" as NSString).deletingLastPathComponent` kills the process with SIGILL. A
/// directory or file named with one character, given as a relative path, is enough. Darwin answers these, so each
/// property below answers the short strings itself, as Darwin does, and asks Foundation about everything else.
///
/// Use these instead of the `NSString` properties wherever the string comes from a user, a file or a caller.
public extension String {

    /// `NSString.lastPathComponent`.
    var pathLastComponent: String {
        shortPath ?? (self as NSString).lastPathComponent
    }

    /// `NSString.deletingLastPathComponent`.
    var pathDeletingLastComponent: String {
        guard let short = shortPath else { return (self as NSString).deletingLastPathComponent }
        return short == "/" ? short : ""
    }

    /// `NSString.pathExtension`.
    var pathFileExtension: String {
        shortPath == nil ? (self as NSString).pathExtension : ""
    }

    /// `NSString.deletingPathExtension`.
    var pathDeletingExtension: String {
        shortPath ?? (self as NSString).deletingPathExtension
    }

    /// This path without its trailing slashes when that leaves at most one character, otherwise nil.
    private var shortPath: String? {
        var trimmed = self[...]
        while trimmed.hasSuffix("/"), trimmed.dropFirst().isEmpty == false { trimmed = trimmed.dropLast() }
        return trimmed.dropFirst().isEmpty ? String(trimmed) : nil
    }
}
