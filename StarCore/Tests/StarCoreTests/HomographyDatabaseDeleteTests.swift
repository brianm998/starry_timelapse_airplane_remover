import XCTest
import Foundation
@testable import StarCore

final class HomographyDatabaseDeleteTests: XCTestCase {

    func testAFailedDeleteThrows() async throws {
        let dir = NSTemporaryDirectory() + "hdb-del-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let db = HomographyDatabase(tempOutputPath: dir)
        try await db.write(frameIndex: 1, type: .star, results: HomographyResultsCodable(for: 1, with: []))
        try await db.setQueryOnlyForTesting()
        do { try await db.delete(frameIndex: 1, type: .star); XCTFail("delete should throw") } catch {}
        do { try await db.deleteAll(frameIndex: 1); XCTFail("deleteAll should throw") } catch {}
        await db.close()
    }
}
