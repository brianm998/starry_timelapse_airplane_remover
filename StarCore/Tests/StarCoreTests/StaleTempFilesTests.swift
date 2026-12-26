import XCTest
@testable import StarCore

final class StaleTempFilesTests: XCTestCase {

    func testRecognisesTheWritersTempNames() {
        XCTAssertEqual(StaleTempFiles.writerPID(inFileName: "LRT_00080.tmp.4242-17.tif"), 4242)
        XCTAssertEqual(StaleTempFiles.writerPID(inFileName: "frame.tmp.9-0.jpg"), 9)
        XCTAssertEqual(StaleTempFiles.writerPID(inFileName: "keypoints_3.tmp.77-5.yml"), 77)
        XCTAssertEqual(StaleTempFiles.writerPID(inFileName: "noext.tmp.12-3"), 12)
    }

    func testIgnoresEverythingElse() {
        for name in ["LRT_00080.tif", "my.tmp.tif", "a.tmp.12.tif", "a.tmp.x-1.tif", "tmp.12-3.tif",
                     "report.tmp.12-3.tif.bak", "a.tmp.12-3.tif.old"] {
            XCTAssertNil(StaleTempFiles.writerPID(inFileName: name), name)
        }
    }

    private func age(_ path: String, seconds: TimeInterval) {
        try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -seconds)],
                                               ofItemAtPath: path)
    }

    private func plant(_ path: String, age seconds: TimeInterval = 3600) throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: path.pathDeletingLastComponent, withIntermediateDirectories: true)
        XCTAssertTrue(fm.createFile(atPath: path, contents: Data([1])))
        age(path, seconds: seconds)
    }

    private func makeTree() throws -> (String, [String: String]) {
        let root = NSTemporaryDirectory() + "stale-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: root + "/sub", withIntermediateDirectories: true)
        let files = ["dead": "a.tmp.31001-1.tif", "alive": "b.tmp.31002-1.tif", "real": "c.tif",
                     "nested": "sub/d.tmp.31001-9.yml", "own": "e.tmp.\(ProcessInfo.processInfo.processIdentifier)-1.tif"]
        for (_, name) in files {
            XCTAssertTrue(FileManager.default.createFile(atPath: "\(root)/\(name)", contents: Data([1])))
            age("\(root)/\(name)", seconds: 3600)
        }
        return (root, files)
    }

    func testRemovesOnlyFilesWhoseWriterIsGone() throws {
        let (root, files) = try makeTree()
        defer { try? FileManager.default.removeItem(atPath: root) }

        let removed = StaleTempFiles.clean(recursive: [root], isAlive: { pid in pid == 31002 })   // only 31002 is alive

        XCTAssertEqual(removed, 2)
        let fm = FileManager.default
        XCTAssertFalse(fm.fileExists(atPath: "\(root)/\(files["dead"]!)"))
        XCTAssertFalse(fm.fileExists(atPath: "\(root)/\(files["nested"]!)"), "subdirectories are searched")
        XCTAssertTrue(fm.fileExists(atPath: "\(root)/\(files["alive"]!)"), "a live writer's file was removed")
        XCTAssertTrue(fm.fileExists(atPath: "\(root)/\(files["real"]!)"), "a real file was removed")
        XCTAssertTrue(fm.fileExists(atPath: "\(root)/\(files["own"]!)"), "a write of our own may be in flight")
    }

    func testAMissingOrEmptyDirectoryIsFine() {
        XCTAssertEqual(StaleTempFiles.clean(recursive: ["", "/nonexistent-\(UUID().uuidString)"], topLevelOnly: [""]), 0)
    }

    func testTheLivenessCheckKnowsThisProcessAndNotAnImpossibleOne() {
        XCTAssertTrue(StaleTempFiles.processIsAlive(ProcessInfo.processInfo.processIdentifier))
        XCTAssertFalse(StaleTempFiles.processIsAlive(2_000_000_000))
    }

    func testTheSweepNeverLeavesTheSequencesOwnFolders() throws {
        let root = NSTemporaryDirectory() + "stale-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: root) }
        var config = Config()
        config.outputPath = root
        config.tempOutputPath = "\(root)/star_temp_seq"
        config.finalOutputDir = "\(root)/seq-out"
        let sibling = "\(root)/sibling/foo.tmp.999999-1.tif"
        let inTemp = "\(config.tempOutputPath)/deep/er/a.tmp.999999-2.tif"
        let inOutput = "\(config.outputSequenceDirname)/b.tmp.999999-3.tif"
        let inOutputSub = "\(config.outputSequenceDirname)/sub/c.tmp.999999-4.tif"
        for p in [sibling, inTemp, inOutput, inOutputSub] { try plant(p) }

        let removed = StaleTempFiles.clean(recursive: [config.tempOutputPath],
                                           topLevelOnly: [config.outputSequenceDirname],
                                           isAlive: { _ in false })
        XCTAssertEqual(removed, 2)
        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: sibling), "outputPath must not be swept")
        XCTAssertFalse(fm.fileExists(atPath: inTemp))
        XCTAssertFalse(fm.fileExists(atPath: inOutput))
        XCTAssertTrue(fm.fileExists(atPath: inOutputSub), "only the top level of the output folder")

        // the config-driven entry point does the same (real liveness: pid 999999 is not running)
        try plant(inTemp)
        XCTAssertGreaterThanOrEqual(StaleTempFiles.clean(for: config), 1)
        XCTAssertTrue(fm.fileExists(atPath: sibling))
        XCTAssertFalse(fm.fileExists(atPath: inTemp))
    }

    func testAYoungTempFileIsKeptWhateverItsPid() throws {
        let root = NSTemporaryDirectory() + "stale-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: root) }
        let path = "\(root)/a.tmp.999999-1.tif"
        try plant(path, age: 60)
        XCTAssertEqual(StaleTempFiles.clean(recursive: [root], isAlive: { _ in false }), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        age(path, seconds: 16 * 60)
        XCTAssertEqual(StaleTempFiles.clean(recursive: [root], isAlive: { _ in false }), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    func testOldPartialDownloadsAreSweptAndFreshOnesKept() throws {
        let root = NSTemporaryDirectory() + "stale-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: root) }
        let old = ["a.download.tmp.31001-1.partial", "b.download.partial", "b (2).download.partial"]
        let fresh = ["c.download.tmp.31001-2.partial", "d.download.partial"]
        let others = ["e.download.tmp.31002-1.partial",   // its writer is alive
                      "f.download.tmp.\(ProcessInfo.processInfo.processIdentifier)-1.partial",
                      "g.partial", "h.mp4.partial", "i.download", "j.mp4", "k.tmp.31001-1.tif",
                      "sub/l.download.partial"]
        for name in old + others { try plant("\(root)/\(name)") }
        for name in fresh { try plant("\(root)/\(name)", age: 60) }

        let removed = StaleTempFiles.cleanPartialDownloads(in: root, isAlive: { $0 == 31002 })

        XCTAssertEqual(removed, old.count)
        for name in old { XCTAssertFalse(FileManager.default.fileExists(atPath: "\(root)/\(name)"), name) }
        for name in fresh + others {
            XCTAssertTrue(FileManager.default.fileExists(atPath: "\(root)/\(name)"), name)
        }
    }

    func testThePartialDownloadNameCarriesOurPID() {
        let name = StaleTempFiles.partialDownloadName(baseName: "night_sky")
        XCTAssertEqual(StaleTempFiles.writerPID(inFileName: name), ProcessInfo.processInfo.processIdentifier)
        XCTAssertTrue(name.hasPrefix("night_sky.download."))
        XCTAssertTrue(name.hasSuffix(".partial"))

        let long = StaleTempFiles.partialDownloadName(baseName: String(repeating: "é", count: 120))
        XCTAssertLessThanOrEqual(long.utf8.count, 255)
        XCTAssertEqual(StaleTempFiles.writerPID(inFileName: long), ProcessInfo.processInfo.processIdentifier)
    }

    func testTheSwiftTempNamesAreSwept() {
        let pid = ProcessInfo.processInfo.processIdentifier
        let withExt = uniqueTemporaryPath(beside: "/x/LRT_00001.tif")
        XCTAssertEqual(StaleTempFiles.writerPID(inFileName: withExt.pathLastComponent), pid)
        XCTAssertTrue(withExt.hasSuffix(".tif"))
        let noExt = uniqueTemporaryPath(beside: "/x/frame")
        XCTAssertEqual(StaleTempFiles.writerPID(inFileName: noExt.pathLastComponent), pid)
    }
}
