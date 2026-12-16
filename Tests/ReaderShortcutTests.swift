import XCTest
@testable import ComicViewer

final class ReaderShortcutTests: XCTestCase {
    func testNavigationKeysResolveToCommandsForBothReadingDirections() {
        XCTAssertEqual(ReaderShortcut.command(keyCode: 123, character: "", shift: false, rightArrowAdvances: true), .leftArrow)
        XCTAssertEqual(ReaderShortcut.command(keyCode: 123, character: "", shift: true, rightArrowAdvances: true), .previousChapter)
        XCTAssertEqual(ReaderShortcut.command(keyCode: 124, character: "", shift: true, rightArrowAdvances: true), .nextChapter)
        XCTAssertEqual(ReaderShortcut.command(keyCode: 123, character: "", shift: true, rightArrowAdvances: false), .nextChapter)
        XCTAssertEqual(ReaderShortcut.command(keyCode: 124, character: "", shift: true, rightArrowAdvances: false), .previousChapter)
        XCTAssertEqual(ReaderShortcut.command(keyCode: 126, character: "", shift: false, rightArrowAdvances: true), .previousPage)
        XCTAssertEqual(ReaderShortcut.command(keyCode: 49, character: " ", shift: false, rightArrowAdvances: true), .spaceAdvance)
    }

    func testPrintableMenuShortcutsResolveToSameReaderCommands() {
        let direction = true
        func command(_ key: String, shift: Bool = false) -> ReaderShortcutCommand? {
            ReaderShortcut.command(keyCode: 0, character: key, shift: shift, rightArrowAdvances: direction)
        }
        XCTAssertEqual(command("t"), .chapterGrid)
        XCTAssertEqual(command("q"), .chapterStart)
        XCTAssertEqual(command("w"), .chapterEnd)
        XCTAssertEqual(command("o"), .bookStart)
        XCTAssertEqual(command("p"), .bookEnd)
        XCTAssertEqual(command("c"), .toggleChapter)
        XCTAssertEqual(command("h"), .toggleCaption)
        XCTAssertEqual(command("r"), .toggleReadingRotation)
        XCTAssertEqual(command("r", shift: true), .toggleDefaultRotation)
        XCTAssertEqual(command("+"), .zoomIn)
        XCTAssertEqual(command("-"), .zoomOut)
        XCTAssertEqual(command("/", shift: true), .showShortcuts)
        XCTAssertNil(command("x"))
        XCTAssertNil(command("/"))
    }
}
