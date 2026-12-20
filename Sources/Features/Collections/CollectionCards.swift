import SwiftUI

/// A collection tile with an optional chosen cover, name, and item count.
struct CollectionFolderCard: View {
    let collection: Collection
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                CoverTile { cover }
                    .overlay(alignment: .topTrailing) {
                        if collection.pinned == true { CardCornerBadge(symbol: "pin.fill").padding(7) }
                    }
                    .background {
                        if collection.isWhatsNew {
                            RoundedRectangle(cornerRadius: GridStyle.corner)
                                .fill(Color(red: 1, green: 0.65, blue: 0.15).opacity(0.7))
                                .shadow(color: Color(red: 1, green: 0.65, blue: 0.15).opacity(0.85), radius: 9)
                                .shadow(color: Color(red: 1, green: 0.65, blue: 0.15).opacity(0.5), radius: 20)
                                .padding(2)
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay {
                        if collection.isWhatsNew {
                            RoundedRectangle(cornerRadius: GridStyle.corner)
                                .strokeBorder(Color(red: 1, green: 0.9, blue: 0.65).opacity(0.8), lineWidth: 1)
                                .allowsHitTesting(false)
                        }
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(collection.name).font(.callout.weight(.semibold)).foregroundStyle(.white)
                        .lineLimit(1).cardCaptionAlignment()
                    Text(collection.readingOrder == nil
                         ? "\(collection.items.count) item\(collection.items.count == 1 ? "" : "s")"
                         : "\(collection.entryCount) stories · Reading list")
                        .font(.caption2).foregroundStyle(.white.opacity(0.5))
                        .cardCaptionAlignment()
                }
            }
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
    }

    /// The cover is the collection's first item (its "poster").
    @ViewBuilder private var cover: some View {
        if let custom = collection.customCover {
            CustomCoverImage(filename: custom) {
                if let first = collection.items.first { CollectionCover(item: first) }
                else { Image(systemName: "rectangle.stack").font(.largeTitle) }
            }
        } else if let first = collection.items.first {
            CollectionCover(item: first)
        } else {
            Image(systemName: "rectangle.stack").font(.system(size: 40)).foregroundStyle(.secondary)
        }
    }
}

/// A cover tile for an item inside a collection.
struct CollectionItemCard: View {
    let item: CollectionItem
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                CoverTile(borderColor: item.mustRead ? .orange.opacity(0.9) : GridStyle.hairline,
                          borderWidth: item.mustRead ? 2 : 1) {
                    CollectionCover(item: item)
                }
                .overlay(alignment: .topLeading) { if item.mustRead { star } }
                .overlay { DownloadOverlay(item: item, hovering: hovering) }
                Text(TitleCleaner.clean(item.title)).font(.callout.weight(.medium)).foregroundStyle(.white)
                    .lineLimit(2, reservesSpace: true).cardCaptionAlignment()
            }
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onContinuousHover { phase in
            switch phase {
            case .active: hovering = true; NSCursor.pointingHand.set()
            case .ended: hovering = false; NSCursor.arrow.set()
            }
        }
    }

    private var star: some View {
        CardCornerBadge(symbol: "star.fill", foreground: .black, background: .yellow)
    }
}


struct PinCollectionButton: View {
    @Environment(CollectionStore.self) private var store
    let collection: Collection
    var body: some View {
        Button(collection.pinned == true ? "Unpin from Home" : "Pin to Home",
               systemImage: collection.pinned == true ? "pin.slash" : "pin") {
            OrganizationPrompt.perform {
                try store.setPinned(collection.pinned != true, in: collection.id)
            }
        }
    }
}
