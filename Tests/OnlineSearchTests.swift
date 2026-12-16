import XCTest
@testable import ComicViewer

final class OnlineSearchTests: XCTestCase {
    private func comic(_ path: String, series: String, tooltip: String? = nil, remote: Bool = false) -> Comic {
        Comic(url: URL(fileURLWithPath: "/fixture/Library/" + path), series: series,
              isArchive: true, coverURL: nil, pageCount: 0, progress: nil,
              chapterCount: 0, metaTitle: nil, tooltip: tooltip,
              remotePages: remote ? [URL(string: "https://fixture.invalid/page")!] : nil)
    }

    func testLocalSearchMatchesTitleSeriesAndMetadataAndExcludesRemoteComics() {
        let comics = [
            comic("Zebra.cbz", series: "Other"),
            comic("Thor 001.cbz", series: "Avengers", tooltip: "Writer: Jane Doe"),
            comic("Other.cbz", series: "Thor Annuals"),
            comic("Remote.cbz", series: "Thor", remote: true)
        ]

        XCTAssertEqual(LocalComicSearch.results(in: comics, query: "thor").map(\.title), ["Other", "Thor 001"])
        XCTAssertEqual(LocalComicSearch.results(in: comics, query: "jane-doe").map(\.title), ["Thor 001"])
        XCTAssertEqual(LocalComicSearch.results(in: comics, query: "  "), [])
    }

    func testLibraryIdentityIndexUsesStableNormalizedTitleAndIssueKeys() {
        let local = comic("Thor Issue 001.cbz", series: "The Mighty Thor")
        let remote = comic("Thor Issue 002.cbz", series: "The Mighty Thor", remote: true)

        let keys = LocalComicSearch.identityKeys(in: [local, remote])

        XCTAssertTrue(keys.contains("title:" + LocalComicSearch.titleKey(local.title)))
        XCTAssertTrue(keys.contains("issue:themightythor#1"))
        XCTAssertFalse(keys.contains("issue:themightythor#2"))
    }
}
