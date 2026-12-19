import Foundation

/// Parses OPDS 1.2 Atom feeds supplied by the catalog provider.
enum OPDSClient {
    static func parse(_ data: Data, feedURL: URL) -> OPDSFeed {
        let parser = FeedParser(feedURL: feedURL)
        _ = parser.parse(data)
        return parser.feed()
    }

    /// Substitute `{searchTerms}` (and drop other OpenSearch `{…}` params) in a URL template.
    static func queryURL(template: String, query: String) -> URL? {
        var s = template
        // Replace {searchTerms} and drop any other optional {…} OpenSearch params.
        s = s.replacingOccurrences(of: "{searchTerms}", with: encoded(query))
        s = s.replacingOccurrences(of: #"\{[^}]*\??\}"#, with: "", options: .regularExpression)
        return URL(string: s)
    }

    private static func encoded(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? s
    }
}

// MARK: - Atom / OPDS feed parser

private final class FeedParser: NSObject, XMLParserDelegate {
    private let feedURL: URL
    private var feedTitle: String?
    private var feedLinks: [OPDSLink] = []
    private var entries: [OPDSEntry] = []

    // Per-entry accumulation.
    private var inEntry = false
    private var entryTitle = "", entryId = "", entrySummary = ""
    private var entryLinks: [OPDSLink] = []
    private var text = ""       // current leaf text buffer

    init(feedURL: URL) { self.feedURL = feedURL }

    func parse(_ data: Data) -> Bool {
        let p = XMLParser(data: data)
        p.delegate = self
        return p.parse()
    }

    func feed() -> OPDSFeed {
        OPDSFeed(title: feedTitle, feedURL: feedURL, links: feedLinks, entries: entries)
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes attrs: [String: String]) {
        text = ""
        switch name {
        case "entry":
            inEntry = true
            entryTitle = ""; entryId = ""; entrySummary = ""; entryLinks = []
        case "link":
            if let link = makeLink(attrs) {
                if inEntry { entryLinks.append(link) } else { feedLinks.append(link) }
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?,
                qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "title":   if inEntry { entryTitle = value } else if feedTitle == nil { feedTitle = value }
        case "id":      if inEntry { entryId = value }
        case "summary", "content": if inEntry, !value.isEmpty { entrySummary = value }
        case "entry":
            let id = entryId.isEmpty ? (entryLinks.first?.href.absoluteString ?? UUID().uuidString) : entryId
            entries.append(OPDSEntry(id: id, title: entryTitle,
                                     summary: entrySummary.isEmpty ? nil : entrySummary,
                                     links: entryLinks))
            inEntry = false
        default:
            break
        }
        text = ""
    }

    /// Build a link from `<link>` attributes, resolving a relative href against the feed URL.
    private func makeLink(_ attrs: [String: String]) -> OPDSLink? {
        guard let hrefStr = attrs["href"],
              let href = URL(string: hrefStr, relativeTo: feedURL)?.absoluteURL else { return nil }
        return OPDSLink(href: href, rel: attrs["rel"], type: attrs["type"], title: attrs["title"])
    }
}
