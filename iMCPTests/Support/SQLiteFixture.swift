import SQLite3
import XCTest

extension XCTestCase {
    /// The path of a new database made by running `sql`, removed when the
    /// current test ends.
    func makeTemporaryDatabase(_ sql: String, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let path = try makeTemporaryDirectory().appendingPathComponent("fixture.db").path
        runSQL(sql, inDatabaseAt: path, file: file, line: line)
        return path
    }

    /// Runs `sql` in one transaction against the database at `path`, making
    /// it if there is none. A statement SQLite refuses fails the test.
    func runSQL(_ sql: String, inDatabaseAt path: String, file: StaticString = #filePath, line: UInt = #line) {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK, file: file, line: line)
        let status = sqlite3_exec(db, "BEGIN; \(sql); COMMIT;", nil, nil, nil)
        XCTAssertEqual(status, SQLITE_OK, String(cString: sqlite3_errmsg(db)), file: file, line: line)
    }
}
