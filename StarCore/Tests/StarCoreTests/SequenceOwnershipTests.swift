import XCTest
@testable import StarCore

/// One star process at a time on a sequence.  `holdAsAnotherProcess` locks as a second process would: the system's locks
/// refuse a second descriptor of one process just as they refuse another process.
final class SequenceOwnershipTests: XCTestCase {

    private var scratch = ""
    private var folder: String { "\(scratch)/star_temp_night" }
    private var owners: String { SequenceOwnership.ownersFolder(in: folder) }
    private let fm = FileManager.default

    override func setUpWithError() throws {
        scratch = fm.temporaryDirectory.appendingPathComponent("star-ownership-\(UUID().uuidString)").path
        try fm.createDirectory(atPath: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? fm.removeItem(atPath: scratch) }

    private func files() -> [String] { (try? fm.contentsOfDirectory(atPath: owners)) ?? [] }

    func testALiveOwnerRefusesASecondAndIsNamed() throws {
        let other = try XCTUnwrap(SequenceOwnership.holdAsAnotherProcess(folder: folder, client: .desktop))
        defer { other.release() }

        XCTAssertThrowsError(try SequenceOwnership.claim(folder: folder, client: .cli)) { error in
            XCTAssertEqual((error as? SequenceInUse)?.client, .desktop)
            XCTAssertEqual("\(error)", localized("ui.sequence_in_use", SequenceOwnership.Client.desktop.displayName))
        }
        XCTAssertFalse(SequenceOwnership.holds(folder: folder))
        XCTAssertEqual(files().filter { $0.hasSuffix(".lock") }.count, 1, "the refused claim left nothing")
        XCTAssertEqual(SequenceOwnership.otherOwner(folder: folder), .desktop)
    }

    func testOpenAnywayTakesItAlongside() throws {
        let other = try XCTUnwrap(SequenceOwnership.holdAsAnotherProcess(folder: folder, client: .gui))
        defer { other.release() }

        let claim = try SequenceOwnership.claim(folder: folder, client: .cli, openAnyway: true)
        defer { claim.release() }

        XCTAssertTrue(SequenceOwnership.holds(folder: folder))
        XCTAssertEqual(SequenceOwnership.otherOwner(folder: folder), .gui)
    }

    func testOneProcessMayOpenASequenceTwice() throws {
        let first = try SequenceOwnership.claim(folder: folder, client: .gui)
        let second = try SequenceOwnership.claim(folder: folder, client: .gui)
        XCTAssertNil(SequenceOwnership.otherOwner(folder: folder), "our own lock is not another owner")

        first.release()
        first.release()   // does nothing the second time
        XCTAssertTrue(SequenceOwnership.holds(folder: folder))
        XCTAssertFalse(files().isEmpty)

        second.release()
        XCTAssertFalse(SequenceOwnership.holds(folder: folder))
        XCTAssertFalse(fm.fileExists(atPath: owners))
        XCTAssertFalse(fm.fileExists(atPath: folder), "made only to hold the lock")
    }

    func testAClaimThatGoesOutOfUseIsGivenUp() throws {
        do { _ = try SequenceOwnership.claim(folder: folder, client: .gui) }
        XCTAssertFalse(SequenceOwnership.holds(folder: folder))
    }

    /// What a process that died leaves: files nobody has locked, with or without the record of who it was.
    func testLeftoversOfAGoneOwnerDoNotBlockAndAreRemoved() throws {
        try fm.createDirectory(atPath: owners, withIntermediateDirectories: true)
        let record = #"{"client":"gui","pid":1,"startedAt":0}"#
        for name in ["gone.lock", "bare.lock"] { try Data().write(to: URL(fileURLWithPath: "\(owners)/\(name)")) }
        for name in ["gone.json", "orphan.json"] { try Data(record.utf8).write(to: URL(fileURLWithPath: "\(owners)/\(name)")) }

        let claim = try SequenceOwnership.claim(folder: folder, client: .cli)
        XCTAssertEqual(files().count, 2, "only our own lock and record: \(files())")

        claim.release()
        XCTAssertFalse(fm.fileExists(atPath: owners), "nothing is left to fix by hand")
    }

    /// Looking up the host name goes to the network, and froze the gui for half a minute on every open.
    func testTheRecordHoldsNothingThatNeedsTheNetwork() throws {
        let claim = try SequenceOwnership.claim(folder: folder, client: .gui)
        defer { claim.release() }
        let name = try XCTUnwrap(files().first { $0.hasSuffix(".json") })
        let data = try XCTUnwrap(fm.contents(atPath: "\(owners)/\(name)"))
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(record.keys), ["client", "pid", "startedAt"])
    }

    func testAFolderThatWasThereStays() throws {
        let kept = "\(scratch)/elsewhere"
        try fm.createDirectory(atPath: kept, withIntermediateDirectories: true)
        try SequenceOwnership.claim(folder: kept, client: .cli).release()
        XCTAssertTrue(fm.fileExists(atPath: kept))
    }

    #if !os(Windows)
    /// The folder is not there when it is claimed and is when it is asked about.
    func testASymlinkedPathIsTheSameSequenceBeforeAndAfterItsFolderIsMade() throws {
        let link = "\(scratch)/link"
        try fm.createDirectory(atPath: "\(scratch)/real", withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: link, withDestinationPath: "\(scratch)/real")

        let claim = try SequenceOwnership.claim(folder: "\(link)/star_temp_x", client: .cli)
        defer { claim.release() }

        XCTAssertTrue(SequenceOwnership.holds(folder: "\(link)/star_temp_x"))
        XCTAssertTrue(SequenceOwnership.holds(folder: "\(scratch)/real/star_temp_x"))
        XCTAssertNil(SequenceOwnership.otherOwner(folder: "\(link)/star_temp_x"))
    }

    func testAFolderThatCannotBeWrittenBlocksNobody() throws {
        try XCTSkipIf(getuid() == 0, "root writes anywhere")
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: scratch)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scratch) }

        let claim = try SequenceOwnership.claim(folder: folder, client: .cli)
        XCTAssertFalse(SequenceOwnership.holds(folder: folder))
        claim.release()
    }
    #endif
}
