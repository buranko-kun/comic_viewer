import SwiftUI
import AppKit

/// A metadata detail popover for a library comic. Loads `ComicInfo.xml` on demand (folder or —
/// cheaply, via the streaming extraction — archive), then shows the credits/publisher/genre rows
/// and the story summary. Nothing is loaded until you open it, so scans stay fast.
struct ComicDetailsView: View {
    let comic: Comic
    @Environment(\.dismiss) private var dismiss
    @State private var info: ComicInfo?
    @State private var cover: CGImage?
    @State private var loading = true
    @State private var refreshing = false
    @State private var showFetch = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Comic Details").font(.system(size: 16, weight: .semibold))
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .controlSize(.large)
            }
            .padding(.horizontal, 24).padding(.vertical, 16)
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    HStack(alignment: .top, spacing: 24) {
                        Group {
                            if let cover {
                                Image(decorative: cover, scale: 1)
                                    .resizable().scaledToFit()
                            } else {
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(.white.opacity(0.05))
                                    .overlay { Image(systemName: "book.closed").font(.largeTitle).foregroundStyle(.secondary) }
                            }
                        }
                        .frame(width: 136, height: 204)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 12) {
                            Text(info?.displayTitle ?? comic.title)
                                .font(.system(size: 27, weight: .bold))
                                .fixedSize(horizontal: false, vertical: true)
                            if let writer = info?.writer, !writer.isEmpty {
                                Text(writer).font(.system(size: 16)).foregroundStyle(.secondary)
                            }
                            if let series = info?.series, !series.isEmpty, series != info?.displayTitle {
                                Text(series).font(.system(size: 15)).foregroundStyle(.secondary)
                            }
                            let pages = info?.pageCount ?? (comic.pageCount > 0 ? comic.pageCount : comic.progress?.count ?? 0)
                            if pages > 0 {
                                Label("\(pages) pages", systemImage: "book.pages")
                                    .font(.system(size: 14)).foregroundStyle(.secondary)
                            }
                            if loading {
                                HStack(spacing: 10) {
                                    ProgressView().controlSize(.small)
                                    Text("Reading metadata…").font(.system(size: 14)).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    metadataSection("Publication", keys: ["Series", "Issue", "Date", "Publisher", "Genre", "Language", "Rating"])
                    metadataSection("Creators", keys: ["Writer", "Pencils", "Inks", "Colors", "Letters", "Editor", "Cover"])
                    metadataSection("Characters & teams", keys: ["Characters", "Teams"], wide: true)

                    if let summary = info?.summary, !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            sectionTitle("Synopsis")
                            Text(summary).font(.system(size: 16)).lineSpacing(5)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    if !loading, info?.metadataRows.isEmpty != false, info?.summary?.isEmpty != false {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("No metadata yet").font(.system(size: 17, weight: .semibold))
                            Text("Find this comic online to add its synopsis, publication details, and credits.")
                                .font(.system(size: 15)).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(20).background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
                    }
                    if let error, !error.isEmpty {
                        Label(error, systemImage: "exclamationmark.circle")
                            .font(.system(size: 14)).foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(24).textSelection(.enabled)
            }
            .scrollIndicators(.visible, axes: .vertical)
            Divider()
            HStack(spacing: 16) {
                if let web = info?.web, let url = URL(string: web),
                   ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                    Link("Metadata source", destination: url).font(.system(size: 14))
                }
                Spacer()
                if !loading {
                    if info?.comicVineVolumeID != nil {
                        Button {
                            Task { await refreshLinkedMetadata() }
                        } label: {
                            Label(refreshing ? "Refreshing…" : "Refresh metadata",
                                  systemImage: "arrow.clockwise")
                        }
                        .disabled(!ComicVine.hasKey || refreshing)
                    } else {
                        Button {
                            showFetch = true
                        } label: {
                            Label(info == nil ? "Fetch metadata online" : "Update metadata online",
                                  systemImage: "arrow.down.doc")
                        }
                    }
                }
            }
            .controlSize(.large)
            .padding(.horizontal, 24).padding(.vertical, 16)
        }
        .frame(width: 760, height: 700)
        .task(id: comic.id) { await reload() }
        .task(id: comic.id + (comic.coverURL?.absoluteString ?? "")) {
            var url = comic.coverURL
            if url == nil, comic.isArchive { url = await ArchiveCover.make(for: comic.url) }
            if let url { cover = await loadLibraryCover(url, local: .shared, maxPixel: 408) }
        }
        .sheet(isPresented: $showFetch) {
            MetadataFetchSheet(comic: comic) { Task { await reload() } }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.system(size: 18, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func metadataSection(_ title: String, keys: [String], wide: Bool = false) -> some View {
        let rows = (info?.metadataRows ?? []).filter { keys.contains($0.key) }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                sectionTitle(title)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .topLeading), count: wide ? 1 : 2),
                          alignment: .leading, spacing: 20) {
                    ForEach(rows, id: \.key) { row in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(row.key).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                            Text(row.value).font(.system(size: 16))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func reload() async {
        loading = true
        error = nil
        let isArchive = comic.isArchive, url = comic.url
        info = await Task.detached {
            ComicInfo.load(forComic: url, isArchive: isArchive)
        }.value
        loading = false
    }

    private func refreshLinkedMetadata() async {
        guard !refreshing else { return }
        refreshing = true
        error = nil
        defer { refreshing = false }

        do {
            _ = try await MetadataRefresh.refresh(comic)
            await reload()
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "Refresh failed."
        }
    }
}

/// Search ComicVine for a comic and save the chosen match as its `ComicInfo.xml`.
private struct MetadataFetchSheet: View {
    let comic: Comic
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var results: [ComicVine.Volume] = []
    @State private var searching = false
    @State private var saving: Int?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Fetch metadata").font(.headline)
            if !ComicVine.hasKey {
                Text("Add a ComicVine API key in Settings → Library first.")
                    .font(.callout).foregroundStyle(.orange)
            }
            HStack {
                TextField("Search title…", text: $query).textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await search() } }
                Button("Search") { Task { await search() } }.disabled(query.isEmpty || searching)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }

            if searching {
                HStack { Spacer(); ProgressView(); Spacer() }.frame(height: 60)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(results) { v in
                            Button { Task { await pick(v) } } label: { row(v) }
                                .buttonStyle(.plain)
                        }
                    }
                }
                .frame(minHeight: 260)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(width: 460, height: 460)
        .onAppear { query = TitleCleaner.clean(comic.title); Task { await search() } }
    }

    private func row(_ v: ComicVine.Volume) -> some View {
        HStack(spacing: 10) {
            AsyncImage(url: v.coverURL) { img in img.resizable().scaledToFill().frame(width: 40, height: 60, alignment: .trailing).contentShape(Rectangle()).clipped() } placeholder: {
                RoundedRectangle(cornerRadius: 4).fill(.quaternary)
            }
            .frame(width: 40, height: 60).clipShape(RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 2) {
                Text(v.name).font(.callout.weight(.medium)).lineLimit(2)
                Text(v.subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if saving == v.id { ProgressView().controlSize(.small) }
            else { Image(systemName: "square.and.arrow.down").foregroundStyle(.secondary) }
        }
        .padding(8).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    private func search() async {
        guard !query.isEmpty else { return }
        error = nil; searching = true
        defer { searching = false }
        do { results = try await ComicVine.searchVolumes(query) }
        catch { self.error = (error as? LocalizedError)?.errorDescription ?? "Search failed." }
    }

    private func pick(_ v: ComicVine.Volume) async {
        saving = v.id; error = nil
        defer { saving = nil }
        do {
            let info = try await ComicVine.comicInfo(forVolume: v.id)
            let url = comic.url, isArchive = comic.isArchive
            try await Task.detached(priority: .utility) { try info.save(forComic: url, isArchive: isArchive) }.value
            onSaved(); dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct SeriesCredits: View {
    let comic: Comic
    @State private var credits = ""
    var body: some View {
        Group {
            if !credits.isEmpty { Text(credits).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
        }
        .task(id: comic.id) {
            credits = ""
            let url = comic.url
            let archive = comic.isArchive
            let value = await Task.detached(priority: .utility) {
                guard let info = ComicInfo.load(forComic: url, isArchive: archive) else { return "" }
                return [info.writer, info.penciller, info.publisher].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            }.value
            guard !Task.isCancelled else { return }
            credits = value
        }
    }
}
