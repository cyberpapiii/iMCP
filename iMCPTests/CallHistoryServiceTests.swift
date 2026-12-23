import XCTest

@testable import iMCP

/// A search used to read only the newest rows, five times the limit, and
/// filter those, so anyone who last called a few months ago was never found.
final class CallHistorySearchTests: XCTestCase {
    private var path: String!

    override func setUpWithError() throws {
        path = try makeTemporaryDatabase(
            """
            CREATE TABLE ZCALLRECORD (Z_PK INTEGER PRIMARY KEY, ZDATE REAL, ZDURATION REAL,
              ZADDRESS TEXT, ZANSWERED INTEGER, ZORIGINATED INTEGER, ZSERVICE_PROVIDER TEXT, ZNAME TEXT);
            INSERT INTO ZCALLRECORD (ZDATE, ZADDRESS, ZNAME) VALUES (1000, '+15550000001', 'Old Friend');
            """
                + (0 ..< 1_000).map {
                    "INSERT INTO ZCALLRECORD (ZDATE, ZADDRESS, ZNAME)"
                        + " VALUES (\(2000 + $0), '+15550000002', 'Recent Caller');"
                }.joined()
        )
    }

    func testSearchReachesCallsOlderThanTheNewestRows() throws {
        let db = try CallHistoryService.CallHistoryDatabase(connection: ReadOnlySQLite(path: path))
        let found = try db.fetchCalls(startDate: nil, endDate: nil, direction: nil, limit: 30, matching: "old friend")
        XCTAssertEqual(found.map(\.contactName), ["Old Friend"])
    }

    func testSearchStopsAtTheLimit() throws {
        let db = try CallHistoryService.CallHistoryDatabase(connection: ReadOnlySQLite(path: path))
        let found = try db.fetchCalls(startDate: nil, endDate: nil, direction: nil, limit: 30, matching: "recent")
        XCTAssertEqual(found.count, 30)
    }

    func testNoSearchKeepsTheNewestRows() throws {
        let db = try CallHistoryService.CallHistoryDatabase(connection: ReadOnlySQLite(path: path))
        let found = try db.fetchCalls(startDate: nil, endDate: nil, direction: nil, limit: 5)
        XCTAssertEqual(found.count, 5)
        XCTAssertTrue(found.allSatisfy { $0.contactName == "Recent Caller" })
    }
}
