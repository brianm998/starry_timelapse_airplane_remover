import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import StarCoreSQLite
#endif
import logging

// SQLITE_TRANSIENT is not automatically bridged in Swift
private let SQLITE_TRANSIENT_PTR = unsafeBitCast(-1 as Int, to: sqlite3_destructor_type.self)

/// A failed SQLite call, with the result code that says why.
private struct SQLiteFailure: Error, CustomStringConvertible {
    let code: Int32
    let description: String

    /// The file itself is bad. A busy, full or read-only database is not: its rows are good.
    var meansDamaged: Bool {
        let primary = code & 0xff
        return primary == SQLITE_CORRUPT || primary == SQLITE_NOTADB
    }
}

/// Actor that persists neighbor homography results in a per-sequence SQLite database.
///
/// Replaces per-frame JSON files under `aligned/{frameIndex}/neighbor_{star,earth}_homography.json`.
/// WAL mode allows concurrent reads while the single actor serialises all writes.
///
/// A damaged file is renamed aside and replaced with an empty one, once per open. A result
/// that could not be written is held here for the life of this object, so every reader still
/// sees it, and the user is warned once.
public actor HomographyDatabase {

    public enum HomographyType: String, Sendable {
        case star  = "star"
        case earth = "earth"
    }

    // nonisolated(unsafe): only `deinit` reads it off the actor, when no one else can hold a reference.
    private nonisolated(unsafe) var db: OpaquePointer?
    public let dbPath: String

    private struct Key: Hashable {
        let frameIndex: Int
        let type: String
    }

    /// Results whose write failed. Each is newer than whatever row the file has.
    private var unsaved: [Key: HomographyResultsCodable] = [:]
    private var warnedUnsaved = false
    private var replacedDamagedFile = false

    public init(tempOutputPath: String) {
        self.dbPath = "\(tempOutputPath)/homography.db"
    }

    // MARK: - Public API

    public func write(
        frameIndex: Int,
        type: HomographyType,
        results: HomographyResultsCodable
    ) async throws {
        let key = Key(frameIndex: frameIndex, type: type.rawValue)
        do {
            try recoveringIfDamaged {
                try insert(frameIndex: frameIndex, type: type, results: results)
            }
            unsaved[key] = nil
        } catch {
            unsaved[key] = results
            if !warnedUnsaved {
                warnedUnsaved = true
                await StarWarnings.shared.post(
                  .homographySaveFailed(frameIndex: frameIndex, reason: "\(error)"))
            }
            throw error
        }
    }

    /// Stores a whole pass's results in one transaction: all of them land, or none does and
    /// all are held, so the file never has a mix of one pass and the one before it.
    public func write(
        _ results: [HomographyResultsCodable],
        type: HomographyType
    ) async throws {
        guard let first = results.first else { return }
        do {
            try recoveringIfDamaged {
                try runSQL("BEGIN IMMEDIATE")
                do {
                    for result in results {
                        try insert(frameIndex: result.frameIndex, type: type, results: result)
                    }
                    try runSQL("COMMIT")
                } catch {
                    try? runSQL("ROLLBACK")
                    throw error
                }
            }
            for result in results {
                unsaved[Key(frameIndex: result.frameIndex, type: type.rawValue)] = nil
            }
        } catch {
            for result in results {
                unsaved[Key(frameIndex: result.frameIndex, type: type.rawValue)] = result
            }
            if !warnedUnsaved {
                warnedUnsaved = true
                await StarWarnings.shared.post(
                  .homographySaveFailed(frameIndex: first.frameIndex, reason: "\(error)"))
            }
            throw error
        }
    }

    private func insert(
        frameIndex: Int,
        type: HomographyType,
        results: HomographyResultsCodable
    ) throws {
        let data = try JSONEncoder().encode(results)
        let sql = "INSERT OR REPLACE INTO homographies (frame_index, type, data) VALUES (?, ?, ?)"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw failure("prepare failed for write")
        }
        sqlite3_bind_int(stmt, 1, Int32(frameIndex))
        sqlite3_bind_text(stmt, 2, type.rawValue, -1, SQLITE_TRANSIENT_PTR)
        data.withUnsafeBytes { ptr in
            _ = sqlite3_bind_blob(stmt, 3, ptr.baseAddress, Int32(data.count), SQLITE_TRANSIENT_PTR)
        }
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw failure("step failed for write frame \(frameIndex)/\(type.rawValue)")
        }
    }

    public func read(
        frameIndex: Int,
        type: HomographyType
    ) throws -> HomographyResultsCodable? {
        if let held = unsaved[Key(frameIndex: frameIndex, type: type.rawValue)] { return held }
        return try recoveringIfDamaged { try select(frameIndex: frameIndex, type: type) }
    }

    private func select(
        frameIndex: Int,
        type: HomographyType
    ) throws -> HomographyResultsCodable? {
        let sql = "SELECT data FROM homographies WHERE frame_index = ? AND type = ?"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw failure("prepare failed for read")
        }
        sqlite3_bind_int(stmt, 1, Int32(frameIndex))
        sqlite3_bind_text(stmt, 2, type.rawValue, -1, SQLITE_TRANSIENT_PTR)
        let step = sqlite3_step(stmt)
        if step == SQLITE_DONE { return nil }
        guard step == SQLITE_ROW else {
            throw failure("step failed for read frame \(frameIndex)/\(type.rawValue)")
        }
        guard let blob = sqlite3_column_blob(stmt, 0) else { return nil }
        let count = Int(sqlite3_column_bytes(stmt, 0))
        let data = Data(bytes: blob, count: count)
        return try JSONDecoder().decode(HomographyResultsCodable.self, from: data)
    }

    /// Which frames already have a stored homography of `type`.
    ///
    /// For surveying how far a previous run got without reading any of it: one query for
    /// the whole sequence rather than a `read` per frame, and no blob decode — the frame
    /// numbers are the answer, and `HomographyResultsCodable` is the expensive part.
    ///
    /// Answers `[]` for a sequence that has never stored one, rather than creating the
    /// database to find that out.  `ensureOpen` opens for writing and creates the table,
    /// which is right for every other caller here and wrong for this one: this is asked
    /// when a sequence is *opened*, and opening a sequence should leave nothing behind.
    public func storedFrameIndices(type: HomographyType) throws -> Set<Int> {
        guard db != nil || FileManager.default.fileExists(atPath: dbPath) else { return [] }
        return try recoveringIfDamaged { try selectFrameIndices(type: type) }
    }

    private func selectFrameIndices(type: HomographyType) throws -> Set<Int> {
        let sql = "SELECT frame_index FROM homographies WHERE type = ?"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw failure("prepare failed for storedFrameIndices")
        }
        sqlite3_bind_text(stmt, 1, type.rawValue, -1, SQLITE_TRANSIENT_PTR)
        var indices: Set<Int> = []
        var step = sqlite3_step(stmt)
        while step == SQLITE_ROW {
            indices.insert(Int(sqlite3_column_int(stmt, 0)))
            step = sqlite3_step(stmt)
        }
        guard step == SQLITE_DONE else { throw failure("step failed for storedFrameIndices") }
        return indices
    }

    public func delete(frameIndex: Int, type: HomographyType) throws {
        unsaved[Key(frameIndex: frameIndex, type: type.rawValue)] = nil
        try recoveringIfDamaged { try deleteRow(frameIndex: frameIndex, type: type) }
    }

    private func deleteRow(frameIndex: Int, type: HomographyType) throws {
        let sql = "DELETE FROM homographies WHERE frame_index = ? AND type = ?"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw failure("prepare failed for delete")
        }
        sqlite3_bind_int(stmt, 1, Int32(frameIndex))
        sqlite3_bind_text(stmt, 2, type.rawValue, -1, SQLITE_TRANSIENT_PTR)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw failure("step failed for delete frame \(frameIndex)/\(type.rawValue)")
        }
    }

    /// Deletes all homography rows for a frame (both star and earth).
    public func deleteAll(frameIndex: Int) throws {
        unsaved = unsaved.filter { $0.key.frameIndex != frameIndex }
        try recoveringIfDamaged { try deleteRows(frameIndex: frameIndex) }
    }

    private func deleteRows(frameIndex: Int) throws {
        let sql = "DELETE FROM homographies WHERE frame_index = ?"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw failure("prepare failed for deleteAll")
        }
        sqlite3_bind_int(stmt, 1, Int32(frameIndex))
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw failure("step failed for deleteAll frame \(frameIndex)")
        }
    }

    /// Test hook: makes every write fail, as a read-only database would.
    func setQueryOnlyForTesting() throws {
        try runSQL("PRAGMA query_only = ON")
    }

    /// Closes the connection, releasing the descriptors on `homography.db`, `-wal` and `-shm`.
    ///
    /// The WAL is checkpointed first so the data is in the main file. A later call reopens
    /// through `ensureOpen`, so a straggler writing after the close is harmless.
    public func close() {
        replacedDamagedFile = false
        guard let handle = db else { return }
        sqlite3_exec(handle, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil)
        sqlite3_close(handle)
        db = nil
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    // MARK: - Private helpers

    /// Runs `body` on an open database. If the file turns out to be damaged, sets it aside
    /// and runs `body` again on a new one.
    private func recoveringIfDamaged<T>(_ body: () throws -> T) throws -> T {
        do {
            try ensureOpen()
            return try body()
        } catch let error as SQLiteFailure where error.meansDamaged && !replacedDamagedFile {
            replacedDamagedFile = true
            try setAsideDamagedFile(because: error)
            try ensureOpen()
            return try body()
        }
    }

    /// Renames `homography.db`, `-wal` and `-shm` to a dated name. The three keep matching
    /// names, so SQLite tools can still open what was set aside.
    private func setAsideDamagedFile(because error: SQLiteFailure) throws {
        if let handle = db {
            sqlite3_close(handle)
            db = nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let manager = FileManager.default
        let base = "\(dbPath).damaged-\(formatter.string(from: Date()))"
        var aside = base
        var attempt = 1
        while manager.fileExists(atPath: aside) {
            attempt += 1
            aside = "\(base)-\(attempt)"
        }
        for suffix in ["", "-wal", "-shm"] where manager.fileExists(atPath: dbPath + suffix) {
            try manager.moveItem(atPath: dbPath + suffix, toPath: aside + suffix)
        }
        Log.w("\(dbPath) is damaged (\(error)); kept it as \(aside) and started a new one")
    }

    private func failure(_ what: String) -> SQLiteFailure {
        SQLiteFailure(code: sqlite3_errcode(db),
                      description: "HomographyDatabase: \(what): \(String(cString: sqlite3_errmsg(db)))")
    }

    private func ensureOpen() throws {
        guard db == nil else { return }
        // sqlite3_open hands back a handle even when it fails (so the error message can be read).
        // Kept in `db`, that handle made every later call think the database was open and fail in
        // prepare for the rest of the run, whatever had caused the first failure (a directory not
        // created yet, a full disk). Only a handle that opened AND was set up is kept; any other is
        // closed, so the next call tries again.
        var handle: OpaquePointer?
        guard sqlite3_open(dbPath, &handle) == SQLITE_OK else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            sqlite3_close(handle)
            throw "HomographyDatabase: cannot open \(dbPath): \(msg)"
        }
        db = handle
        do {
            // Another process (a second star on the same temp dir, a viewer) may hold the write
            // lock for a moment; wait for it instead of failing at once with SQLITE_BUSY.
            sqlite3_busy_timeout(db, 5000)
            try runSQL("PRAGMA journal_mode=WAL")
            try runSQL("PRAGMA synchronous=NORMAL")
            try runSQL("""
                CREATE TABLE IF NOT EXISTS homographies (
                    frame_index INTEGER NOT NULL,
                    type        TEXT    NOT NULL,
                    data        BLOB    NOT NULL,
                    PRIMARY KEY (frame_index, type)
                )
            """)
        } catch {
            sqlite3_close(db)
            db = nil
            throw error
        }
    }

    private func runSQL(_ sql: String) throws {
        var errmsg: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &errmsg) == SQLITE_OK else {
            let msg = errmsg.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(errmsg)
            throw SQLiteFailure(code: sqlite3_errcode(db),
                                description: "HomographyDatabase SQL error: \(msg)")
        }
    }
}
