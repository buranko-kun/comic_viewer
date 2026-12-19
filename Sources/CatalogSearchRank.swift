import SwiftUI
import CoreGraphics
import Observation
import AppKit

// MARK: - Search matching & ranking

/// Punctuation/separator-insensitive search shared by every catalog search, so "avengers
/// armageddon" finds "Avengers: Armageddon", "Avengers - Armageddon", "Avengers_Armageddon", etc.
/// Both the title and the query are normalized (runs of non-alphanumerics collapse to one space)
/// before comparing, and relevance is scored so the strongest hits lead.
enum SearchRank {
    /// Lowercase; every run of non-alphanumerics becomes a single space; trimmed.
    static func normalize(_ s: String) -> String {
        var out = ""
        var lastSpace = false
        for ch in s.lowercased() {
            if ch.isLetter || ch.isNumber { out.append(ch); lastSpace = false }
            else if !lastSpace { out.append(" "); lastSpace = true }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// True if the already-normalized `nq` appears in `title` after normalization.
    static func matches(_ title: String, normalizedQuery nq: String) -> Bool {
        !nq.isEmpty && normalize(title).contains(nq)
    }

    /// Relevance of `title` for the already-normalized query (higher = stronger). Convenience that
    /// normalizes the title first.
    static func score(_ title: String, normalizedQuery nq: String) -> Int {
        score(normalizedTitle: normalize(title), normalizedQuery: nq)
    }

    /// Relevance from pre-normalized strings — tiers favor exact / phrase-start / whole-phrase /
    /// word-boundary matches over mid-word substrings, all separator-insensitive.
    static func score(normalizedTitle nt: String, normalizedQuery nq: String) -> Int {
        if nq.isEmpty { return 0 }
        if nt == nq { return 100 }                              // exact title
        if nt.hasPrefix(nq + " ") { return 90 }                // title starts with the query phrase
        if (" " + nt + " ").contains(" " + nq + " ") { return 80 }  // whole phrase on word bounds
        if nt.hasPrefix(nq) { return 70 }                      // starts mid-word ("aveng" → "avengers")
        if (" " + nt).contains(" " + nq) { return 60 }         // query begins some word
        if nt.contains(nq) { return 30 }                       // substring anywhere
        return 10                                              // matched elsewhere (series/desc)
    }
}
