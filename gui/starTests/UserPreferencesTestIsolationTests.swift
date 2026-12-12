import XCTest
import Observation
import StarCore
// The app target is named `Star`, not `star` — the lowercase name belongs to the .xcodeproj
// and to this test target.  TEST_HOST points at Star.app, so this is what links.
@testable import Star


/// The tests run inside the real app, with the real `$HOME`: `ViewModel()` loads, prunes and saves the preferences, and any preference
/// a test sets is saved again, so all of that has to go to a file that is not the user's.  And what Open Recent needs from them: a
/// sequence is listed as soon as its config.json is on disk, and an entry taken off the list says why in the log.
@MainActor
final class UserPreferencesTestIsolationTests: XCTestCase {

    private var dir: URL!
    private var original: UserPreferences!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("star-recents-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        original = UserPreferencesStore.shared.preferences
    }

    override func tearDown() async throws {
        UserPreferencesStore.shared.preferences = original
        try? FileManager.default.removeItem(at: dir)
    }

    func testTheTestHostsPreferencesAreNotInTheRealHome() {
        let path = URL(fileURLWithPath: UserPreferences.fullPath).standardizedFileURL.path
        XCTAssertEqual((path as NSString).lastPathComponent, UserPreferences.filename)
        for home in [NSHomeDirectory(), FileManager.default.homeDirectoryForCurrentUser.path] {
            XCTAssertFalse(path.hasPrefix(home + "/"), "the tests write the user's preferences: \(path)")
        }
        // the environment's home, which is what an unsandboxed app uses
        let real = UserPreferences.path(environment: ProcessInfo.processInfo.environment, sandboxed: false,
                                        nsHomeDirectory: NSHomeDirectory())
        XCTAssertNotEqual(path, URL(fileURLWithPath: real).standardizedFileURL.path)
        XCTAssertEqual(UserPreferences.fullPath, UserPreferences.fullPath, "one file for the whole run")
    }

    /// Binary PPM frames: a text header and samples, which needs no encoder.
    private func makeSequence(frames: Int) throws -> URL {
        let sequence = dir.appendingPathComponent("seq", isDirectory: true)
        try FileManager.default.createDirectory(at: sequence, withIntermediateDirectories: true)
        let width = 32, height = 24
        for index in 0..<frames {
            var bytes = Data("P6\n\(width) \(height)\n255\n".utf8)
            bytes.append(Data(repeating: UInt8(20 + index), count: width * height * 3))
            try bytes.write(to: sequence.appendingPathComponent("frame_00\(index).ppm"))
        }
        return sequence
    }

    private final class Seen: @unchecked Sendable { var handedOver: Bool?; var framesLoaded: Int? }

    /// Notes how far the load had got at the first change to the preferences.
    private func watchPreferences(of viewModel: ViewModel) -> Seen {
        let seen = Seen()
        withObservationTracking {
            _ = viewModel.userPreferences.recentlyOpenedSequencelist
        } onChange: {
            MainActor.assumeIsolated {
                seen.handedOver = viewModel.imageSequence != nil
                seen.framesLoaded = viewModel.numberLoaded
            }
        }
        return seen
    }

    func testANewSequenceIsListedBeforeItsFramesAreLoaded() async throws {
        let viewModel = ViewModel()
        let sequence = try makeSequence(frames: 3)
        let config = dir.appendingPathComponent("star_temp_seq/config.json").path
        let seen = watchPreferences(of: viewModel)

        try await viewModel.startup(withNewImageSequence: sequence.path)
        defer { viewModel.unloadSequence() }

        XCTAssertEqual(seen.handedOver, false, "listed only once the sequence had been loaded")
        XCTAssertEqual(seen.framesLoaded, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: config))
        XCTAssertNotNil(viewModel.userPreferences.recentlyOpenedSequencelist[config],
                        "\(viewModel.userPreferences.recentlyOpenedSequencelist)")
        XCTAssertEqual(viewModel.userPreferences.recentlyOpenedSequencelist.keys.filter { $0.hasPrefix(dir.path) }.count, 1,
                       "recorded under more than one name")
    }

    /// A load that never finishes (here: the frames are gone) leaves the sequence on the list.
    func testAReopenedConfigIsListedEvenWhenItsLoadFails() async throws {
        let viewModel = ViewModel()
        let config = Config(outputPath: dir.path, imageSequenceName: "gone", imageSequencePath: dir.path,
                            writeOutlierGroupFiles: false, writeFramePreviewFiles: true,
                            writeFrameProcessedPreviewFiles: false, writeFrameThumbnailFiles: false)
        let path = config.jsonPath(named: "config.json")
        try config.writeJson(named: "config.json")

        do {
            try await viewModel.startup(withConfigFile: path)
            XCTFail("a sequence with no frames opened")
        } catch {}
        XCTAssertNotNil(viewModel.userPreferences.recentlyOpenedSequencelist[path])

        viewModel.userPreferences.removeFromRecent(filename: path)
        do {
            try await viewModel.startup(withConfig: try ConfigManager(configFilename: path))
            XCTFail("a sequence with no frames opened")
        } catch {}
        XCTAssertNotNil(viewModel.userPreferences.recentlyOpenedSequencelist[path])
    }

    func testNothingIsListedForAConfigThatIsNotOnDisk() {
        let viewModel = ViewModel()
        let path = dir.appendingPathComponent("config.json").path
        viewModel.recordRecent(ConfigManager(configFilename: path, config: Config()))
        XCTAssertNil(viewModel.userPreferences.recentlyOpenedSequencelist[path])
    }

    func testEachPrunedEntryIsLoggedWithWhy() throws {
        let kept = dir.appendingPathComponent("kept.json").path
        try "{}".write(toFile: kept, atomically: true, encoding: .utf8)
        let gone = dir.appendingPathComponent("gone.json").path
        let unreachable = "/nowhere-\(UUID().uuidString)/seq/config.json"
        let json: [String: Any] = [
            "recentlyOpenedSequencelist": [kept: 1.0, gone: 2.0, unreachable: 3.0],
            // not a bookmark, so it resolves to nothing
            "folderBookmarks": [(unreachable as NSString).deletingLastPathComponent: Data("junk".utf8).base64EncodedString()],
        ]
        var preferences = try JSONDecoder().decode(UserPreferences.self, from: JSONSerialization.data(withJSONObject: json))

        var lines: [String] = []
        preferences.pruneNonExistentFromRecentList(sandboxed: true) { lines.append($0) }

        XCTAssertEqual(Array(preferences.recentlyOpenedSequencelist.keys), [kept])
        XCTAssertEqual(lines.count, 2, "\(lines)")
        XCTAssertTrue(lines.contains { $0.contains(gone) && $0.contains("missing file") }, "\(lines)")
        XCTAssertTrue(lines.contains { $0.contains(unreachable) && $0.contains("unresolvable bookmark") }, "\(lines)")
    }
}
