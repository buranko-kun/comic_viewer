import XCTest
@testable import ComicViewer

final class SharingContractTests: XCTestCase {
    private func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "json"))
        return try Data(contentsOf: url)
    }

    func testServerResponseFixturesDecodeAndPreserveZeroBasedProgress() throws {
        let decoder = JSONDecoder()
        let library = try decoder.decode(LibraryLevel.self, from: fixture("library-response"))
        XCTAssertEqual(library.groups.first?.count, 2)
        XCTAssertEqual(library.comics[0].progress, Progress(index: 6, count: 24))
        XCTAssertNil(library.comics[1].progress)
        XCTAssertNil(library.comics[0].opensCatalog)

        let pages = try decoder.decode(PagesInfo.self, from: fixture("pages-response"))
        XCTAssertEqual(pages.progress, Progress(index: 6, count: 24))
        XCTAssertEqual(try decoder.decode(CollectionsResponse.self, from: fixture("collections-response")).collections[0].items[0].comicId, "book:one")
        XCTAssertNil(try decoder.decode(CollectionsResponse.self, from: fixture("collections-response")).collections[0].items[2].mustRead)
        XCTAssertEqual(try decoder.decode(PairingResponse.self, from: fixture("pairing-response")).token, "session-token")
    }

    func testProgressRoundTripsWithoutConvertingItsIndex() throws {
        let value = Progress(index: 0, count: 1)
        let roundTrip = try JSONDecoder().decode(Progress.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(roundTrip, value)
    }
}
