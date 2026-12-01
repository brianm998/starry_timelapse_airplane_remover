import Foundation

/// What the app did with a UI test's clicks and drags, for the failure message of a step that saw no effect (decision 1484): the runner
/// puts the newest entries in the `ui state:` line. Under `-StarUITestProbes YES` only; in every other launch `note` does nothing and the
/// message is not even built.
@MainActor
enum UITestTrace {
    /// Written beside the preferences: in the app's `HOME`, which the runner points at its scratch directory.
    static let fileName = "star-ui-trace.log"

    /// A point in whole numbers: the runner's `ui state:` line has little room.
    static func point(_ p: CGPoint) -> String { String(format: "(%.0f,%.0f)", p.x, p.y) }

    /// Appends one line to the trace.  Never throws: a line that cannot be written is dropped.
    /// - Parameters:
    ///   - enabled: for a unit test; nil asks `ViewModel.uiTestProbes`
    ///   - directory: for a unit test; nil is the directory of `UserPreferences.fullPath`, looked up only when enabled
    static func note(_ message: @autoclosure () -> String, enabled: Bool? = nil, directory: String? = nil) {
        guard enabled ?? ViewModel.uiTestProbes else { return }
        let home = directory ?? URL(fileURLWithPath: UserPreferences.fullPath).deletingLastPathComponent().path
        let line = message().replacingOccurrences(of: "\n", with: " ") + "\n"
        let url = URL(fileURLWithPath: home).appendingPathComponent(fileName)
        if !FileManager.default.fileExists(atPath: url.path) {
            _ = FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        do {
            _ = try handle.seekToEnd()
            try handle.write(contentsOf: Data(line.utf8))
        } catch {
            // a trace is evidence only: losing a line must not change what the app does
        }
    }
}
