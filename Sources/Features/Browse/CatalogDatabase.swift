import Foundation
import SQLite3
import os

/// One temporary database per immutable catalog snapshot. SQLite owns the temporary
/// file and deletes it when the last reference closes. A refresh cannot change rows
/// still used by an older grid. Only the importer writes, before publishing the rows.
/// The lock serializes statement reuse and the bounded decoded working set.
final class CatalogDatabase: @unchecked Sendable {
    static let threshold = 5000
    static let capacity = 128
    enum Failure: Error { case storage }
    private let lock = NSLock()
    private let db: OpaquePointer
    private var insert: OpaquePointer?
    private var lookup: OpaquePointer?
    private var recent: [Int64: RemoteComicRecord] = [:]
    private var order: [Int64] = []
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var rows = 0
    private var reads = 0
    private static let counters = OSAllocatedUnfairLock(initialState: (rows: 0, cached: 0, reads: 0))
    static var stats: (rows: Int, cached: Int, reads: Int) { counters.withLock { $0 } }

    init() throws {
        var connection: OpaquePointer?
        guard sqlite3_open("", &connection) == SQLITE_OK, let connection else {
            sqlite3_close(connection)
            throw Failure.storage
        }
        db = connection
        let setup = """
        PRAGMA cache_size = -2048;
        CREATE TABLE comics (ordinal INTEGER PRIMARY KEY, record BLOB NOT NULL);
        BEGIN;
        """
        guard sqlite3_exec(db, setup, nil, nil, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, "INSERT INTO comics(record) VALUES (?)", -1, &insert, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, "SELECT record FROM comics WHERE ordinal=?", -1, &lookup, nil) == SQLITE_OK
        else { throw Failure.storage }
    }

    deinit {
        sqlite3_finalize(insert)
        sqlite3_finalize(lookup)
        sqlite3_close(db)
        Self.counters.withLock { $0.rows -= rows; $0.cached -= recent.count }
    }

    func append(_ record: RemoteComicRecord) throws -> Int64 {
        lock.lock(); defer { lock.unlock() }
        guard let insert else { throw Failure.storage }
        let data = try encoder.encode(record)
        guard data.count <= Int(Int32.max) else { throw Failure.storage }
        let success = data.withUnsafeBytes { raw -> Bool in
            defer { sqlite3_reset(insert); sqlite3_clear_bindings(insert) }
            return sqlite3_bind_blob(insert, 1, raw.baseAddress, Int32(raw.count), nil) == SQLITE_OK
                && sqlite3_step(insert) == SQLITE_DONE
        }
        guard success else { throw Failure.storage }
        rows += 1
        Self.counters.withLock { $0.rows += 1 }
        return sqlite3_last_insert_rowid(db)
    }

    func finish() throws {
        lock.lock(); defer { lock.unlock() }
        sqlite3_finalize(insert)
        insert = nil
        guard sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK else { throw Failure.storage }
    }

    func record(_ row: Int64) -> RemoteComicRecord? {
        lock.lock(); defer { lock.unlock() }
        if let cached = recent[row] { return cached }
        guard let lookup else { return nil }
        defer { sqlite3_reset(lookup) }
        guard sqlite3_bind_int64(lookup, 1, row) == SQLITE_OK, sqlite3_step(lookup) == SQLITE_ROW,
              let bytes = sqlite3_column_blob(lookup, 0) else { return nil }
        let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(lookup, 0)))
        guard let value = try? decoder.decode(RemoteComicRecord.self, from: data) else { return nil }
        reads += 1
        let evict = order.count >= Self.capacity
        if evict { recent[order.removeFirst()] = nil }
        recent[row] = value
        order.append(row)
        Self.counters.withLock { $0.reads += 1; if !evict { $0.cached += 1 } }
        return value
    }

    var metrics: (cached: Int, reads: Int) {
        lock.lock(); defer { lock.unlock() }
        return (recent.count, reads)
    }
}
