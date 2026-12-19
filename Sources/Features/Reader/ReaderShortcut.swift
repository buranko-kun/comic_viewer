import Foundation

enum ReaderShortcutCommand: Equatable {
    case escape, leftArrow, rightArrow, previousPage, nextPage, spaceAdvance
    case previousChapter, nextChapter, firstPage, lastPage
    case chapterGrid, chapterStart, chapterEnd, bookStart, bookEnd
    case toggleChapter, toggleCaption, toggleReadingRotation, toggleDefaultRotation
    case cycleFit, zoomIn, zoomOut, showShortcuts
}

/// Pure key interpretation, kept separate from reader state changes so shortcut behavior can be
/// checked without constructing the reader view or opening a comic.
enum ReaderShortcut {
    static func command(keyCode: UInt16, character: String, shift: Bool,
                        rightArrowAdvances: Bool) -> ReaderShortcutCommand? {
        switch keyCode {
        case 53: return .escape
        case 123: return shift ? (rightArrowAdvances ? .previousChapter : .nextChapter) : .leftArrow
        case 124: return shift ? (rightArrowAdvances ? .nextChapter : .previousChapter) : .rightArrow
        case 126: return shift ? .previousChapter : .previousPage
        case 125: return shift ? .nextChapter : .nextPage
        case 49: return .spaceAdvance
        case 115: return .firstPage
        case 119: return .lastPage
        default: break
        }
        switch character.lowercased() {
        case "t": return .chapterGrid
        case "q": return .chapterStart
        case "w": return .chapterEnd
        case "o": return .bookStart
        case "p": return .bookEnd
        case "c": return .toggleChapter
        case "h": return .toggleCaption
        case "r": return shift ? .toggleDefaultRotation : .toggleReadingRotation
        case "z": return .cycleFit
        case "+", "=": return .zoomIn
        case "-": return .zoomOut
        case "/" where shift: return .showShortcuts
        default: return nil
        }
    }
}
