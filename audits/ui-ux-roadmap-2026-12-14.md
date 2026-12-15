# UI and UX roadmap

The December 14 review recommended preserving the existing cover-focused visual design while clarifying navigation and organization.

## First implementation

- Home shows Continue Reading, Recently Added and Recently Read, with See All and persistent shelf visibility settings. A Browse Library action replaces the duplicated full library grid.
- Library supports Folders and All Comics. Root searches show matching individual issues directly, using the existing recycling grid.
- Folder cards show issue counts.
- Series folders show completion counts, available writer/artist/publisher credits and Continue Reading or Read Next. Credits come from the first issue and are loaded asynchronously. They are not an aggregation of every issue's contributors.
- Series options expose the existing horizontal preference. Folder title menus provide ancestor navigation.
- Home and Library have history buttons. Shelf search queries are independent from manual collection queries.
- Unread filtering agrees with Home's existing first-page/unknown-length rule.
- Local comic context menus group Reading, Series and Organize actions.
- Settings refresh is limited to panes with an actual refresh/sync operation.

## Online and Settings follow-up

- Online now exposes Discover, Must Read and All Comics as visible sections.
- Each source persists its section and sorting choices. Search text survives section changes.
- Opening a curated series shows all its issues. Back restores the parent section, sorting and shuffle preference.
- Sorting and catalog actions have separate menus. A visible dropdown beside Refresh includes incremental updates and full rebuilding where supported.
- Search names its active catalog, and sources supplying a last successful update time display it.
- Settings categories are grouped into General, Content, Data and Integrations.
- Online Recently Added remains pending. Existing publication dates cannot reliably identify when a title was added to a catalog.

## Follow-up implemented December 15

- Home Up Next and Rediscover shelves, stable shuffle, shelf ordering and visibility controls, plus pinned collections in Home and the expanded sidebar.
- Library Series view groups by existing comic series metadata. Series cards show issue counts, completed count and progress. Selecting a card filters the Library to matching issues.
- Library Downloaded and Not Downloaded filters.
- Pin to Home appears in collection card menus and collection detail options.
- Unified online search now has a source picker while retaining grouped source labels on results.
- Online search now includes a My Library scope and searches local title, series, and ComicInfo credit text off the main actor. Online results can be filtered to hide exact-title matches already in the library.
- Catalog snapshots store first-seen timestamps per comic. Older snapshots get a one-time baseline from their last successful sync, avoiding a false “everything is new” migration. Online has a Recently Added section (last 30 days) that updates as catalog batches arrive.
- Newly observed online cards get a matching “Recently added” sparkle badge for the same 30-day window; local completed issues show a check badge.
- Library → All Comics now has multi-select with visible selection marks/count and batch add to an existing or new collection.
- Cover size is now a global Compact / Standard / Large preference, available in Home, Library, Online, Search, and Collections toolbars. The recycled grid invalidates its geometry and visible cards when width changes.
- Removing an item from a manual collection is now undoable with the system Undo command; undo restores its original position and supports redo.
- Collections now support saved Smart Collections with persistent title/series/ComicInfo-credit text rules and reading-progress rules (Any, Unread, In progress, Completed). Rules evaluate against the current local library and can be edited or deleted.
- The online “hide in library” filter now matches normalized exact titles, plus issue numbers when normalized series identity is also equal; issue zero padding is ignored.
- Library → All Comics supports arrow-key cover navigation with a visible focus outline, scrolls the focused card into view, and Enter opens it. Typing fields retain their normal arrow-key behavior.
- Keyboard-focused Library covers now trigger the same delayed metadata preview as mouse-hovered covers.
- Shared history controls adapt to narrow toolbars: when two navigation buttons do not fit, a compact history menu replaces them.
- Library Series groups normalize case, diacritics, punctuation, and repeated whitespace before grouping. Search uses the same normalization, while retaining a readable series label. Distinct spellings and abbreviations are deliberately left separate to avoid unsafe merges.
- Collection context menus now group open/read actions separately from organization and destructive actions. Reading lists, manual collections, and smart collections use consistent section labels and action ordering. Reader actions already use named Reading mode, Go to, Display, and Reset sections.
- Downloads and Torrents share a Transfers sidebar entry with tabs and a combined activity badge.
- Shared Back/Forward controls are available in Online, Online Search, and Collections. Completed local issues have a check badge.
- The latest signed build is installed and running.

## Status

The scoped December 14 UI/UX roadmap is implemented. Series reconciliation remains intentionally conservative: normalization fixes case, accents, punctuation, and whitespace differences, but does not merge abbreviations, translated titles, or fuzzy spellings. The online-to-local duplicate filter likewise avoids broad fuzzy matches that could hide a different comic.

The final signed desktop build compiled successfully and is installed at `~/Applications/ComicViewer.app`. MCP confirmed the Local Library route, 670 comics, completed scan, and zero recent errors. Builds still report the existing trailing-closure warnings in `Collections.swift` and skipped App Intents metadata extraction.
