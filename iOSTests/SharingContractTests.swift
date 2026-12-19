import XCTest
@testable import Comic_Viewer

final class SharingContractTests: XCTestCase {
    func testReadingActivityCountsVisiblePagesAndCapsLongSamples() {
        var activity = ReadingActivity()
        activity.record(seconds: .infinity, page: 7)
        activity.record(seconds: 0, page: 8)
        for _ in 0..<9 { activity.record(seconds: 1, page: 0) }
        activity.record(seconds: 100, page: 1)
        XCTAssertEqual(activity.seconds, 10)
        XCTAssertEqual(activity.distinctPages, 2)
        XCTAssertFalse(activity.qualifies)
        activity.record(seconds: 1, page: 2)
        XCTAssertTrue(activity.qualifies)
        XCTAssertTrue(ReadingActivity.qualifies(seconds: 30, visited: 1))
    }

    func testResumeAndProgressUseZeroBasedBounds() {
        XCTAssertEqual(ReadingPosition.clamped(42, count: 3), 2)
        XCTAssertEqual(ReadingPosition.clamped(-1, count: 3), 0)
        XCTAssertEqual(ReadingPosition.clamped(1, count: 0), 0)
        XCTAssertFalse(ReadingPosition.canSave(index: 3, count: 3, seconds: 1))
        XCTAssertFalse(ReadingPosition.canSave(index: 0, count: 3, seconds: .nan))
        XCTAssertTrue(ReadingPosition.canSave(index: 2, count: 3, seconds: 1))
    }

    private func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "json"))
        return try Data(contentsOf: url)
    }

    func testMacServerFixturesDecodeWithTheIOSClientTypes() throws {
        let decoder = JSONDecoder()
        let library = try decoder.decode(LibraryLevel.self, from: fixture("library-response"))
        XCTAssertEqual(library.comics[0].progress, Progress(index: 6, count: 24))
        XCTAssertNil(library.comics[1].progress)
        XCTAssertNil(library.comics[0].opensCatalog)
        XCTAssertEqual(try decoder.decode(PagesInfo.self, from: fixture("pages-response")).progress,
                       Progress(index: 6, count: 24))
        let collections = try decoder.decode(CollectionsResponse.self, from: fixture("collections-response"))
        XCTAssertTrue(collections.collections[0].items[1].opensCatalog == true)
        XCTAssertNil(collections.collections[0].items[2].mustRead)
        XCTAssertEqual(try decoder.decode(PairingResponse.self, from: fixture("pairing-response")).version, "1.0")
    }

    func testProgressRoundTripsWithoutConvertingItsIndex() throws {
        let value = Progress(index: 0, count: 1)
        let roundTrip = try JSONDecoder().decode(Progress.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(roundTrip, value)
    }
}
