import SwiftUI
import AppKit

/// A persistent sidebar on desktop; narrow windows open the full sidebar over the content.
struct AppNavigationShell<Content: View>: View {
    @AppStorage("navigation.sidebarExpanded") private var sidebarExpanded = true
    @State private var narrowDrawer = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 900
            let expanded = wide && sidebarExpanded
            HStack(spacing: 0) {
                AppSidebar(expanded: expanded) {
                    if wide { sidebarExpanded.toggle() } else { narrowDrawer.toggle() }
                }
                .frame(width: expanded ? 220 : 56)
                content().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay(alignment: .leading) {
                if !wide && narrowDrawer {
                    ZStack(alignment: .leading) {
                        Color.black.opacity(0.45)
                            .onTapGesture { narrowDrawer = false }
                            .accessibilityLabel("Close sidebar")
                        AppSidebar(expanded: true) { narrowDrawer = false }
                            .frame(width: 220)
                            .shadow(color: .black.opacity(0.4), radius: 18, x: 8)
                    }
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.18), value: expanded)
            .animation(.easeInOut(duration: 0.18), value: narrowDrawer)
            .onChange(of: wide) { _, _ in narrowDrawer = false }
            .onReceive(NotificationCenter.default.publisher(for: .toggleNavigationSidebar)) { _ in
                if wide { sidebarExpanded.toggle() } else { narrowDrawer.toggle() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .sidebarDidNavigate)) { _ in narrowDrawer = false }
        }
    }
}

struct AppSidebar: View {
    @Environment(CollectionStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredRoute: AppRouter.Route?
    let expanded: Bool
    var toggle: () -> Void

    private var active: AppRouter.Route {
        if router.route == .onlineSearch { return .browse }
        if router.route == .library && (!router.path.isEmpty || router.selectedComic != nil) { return .local }
        return router.route
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if expanded {
                    Text("Comic Viewer").font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                Button(action: toggle) { Image(systemName: "sidebar.left").frame(width: 32, height: 32) }
                    .sidebarTooltip(expanded ? "Collapse sidebar" : "Expand sidebar")
                    .accessibilityLabel(expanded ? "Collapse sidebar" : "Expand sidebar")
            }
            .padding(.horizontal, expanded ? 16 : 12)
            .frame(height: 54)

            VStack(spacing: 4) {
                destination("Home", icon: "house", route: .library) { router.showHome() }
                destination("Library", icon: "books.vertical", route: .local) { router.showLocal() }
                destination("Online", icon: "globe", route: .browse) { router.showOnlineRoot() }
                destination("Collections", icon: "rectangle.stack", route: .collections) { router.showCollections() }
            }
            .padding(.horizontal, 8)
            if expanded {
                let pinned = store.collections.filter { $0.pinned == true }
                if !pinned.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("PINNED").font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary).padding(.horizontal, 20)
                        ScrollView {
                            VStack(spacing: 4) {
                                ForEach(pinned) { collection in
                                    Button {
                                        router.openCollection(collection.id)
                                        NotificationCenter.default.post(name: .sidebarDidNavigate, object: nil)
                                    } label: {
                                        Label(collection.name, systemImage: collection.readingOrder == nil ? "rectangle.stack" : "list.number")
                                            .font(.system(size: 13)).lineLimit(1)
                                            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                                            .background(router.route == .collections && router.selectedCollection == collection.id
                                                ? Color.white.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 7))
                                    }
                                    .help(collection.name)
                                    .contextMenu { PinCollectionButton(collection: collection) }
                                }
                            }.padding(.horizontal, 8)
                        }.frame(maxHeight: 200)
                    }.padding(.top, 22)
                }
            }
            Spacer(minLength: 20)
            VStack(alignment: .leading, spacing: 4) {
                TransfersQueueButton(showLabel: expanded)
                    .frame(maxWidth: .infinity, alignment: expanded ? .leading : .center)
                    .padding(.horizontal, expanded ? 12 : 0).frame(height: 38)
                    .sidebarTooltip("Transfers", isEnabled: !expanded)
                Divider().overlay(.white.opacity(0.07)).padding(.vertical, 6)
                SettingsLink {
                    HStack(spacing: 12) {
                        Image(systemName: "gearshape").frame(width: 18)
                        if expanded { Text("Settings"); Spacer(minLength: 0) }
                    }
                    .frame(maxWidth: .infinity, alignment: expanded ? .leading : .center)
                    .padding(.horizontal, expanded ? 12 : 0).frame(height: 38)
                    .contentShape(Rectangle())
                }.sidebarTooltip("Settings", isEnabled: !expanded)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 8).padding(.bottom, 12)
        }
        .buttonStyle(.plain).tint(.white)
        .foregroundStyle(.white.opacity(0.8))
        .frame(maxHeight: .infinity)
        .background(AppSurface(style: .sidebar))
        .overlay(alignment: .trailing) { Rectangle().fill(.white.opacity(0.06)).frame(width: 1) }
    }

    private func destination(_ title: String, icon: String, route: AppRouter.Route, action: @escaping () -> Void) -> some View {
        Button {
            action()
            NotificationCenter.default.post(name: .sidebarDidNavigate, object: nil)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).frame(width: 18)
                if expanded { Text(title).lineLimit(1); Spacer(minLength: 0) }
            }
            .font(.system(size: 13, weight: active == route ? .medium : .regular))
            .frame(maxWidth: .infinity, alignment: expanded ? .leading : .center)
            .padding(.horizontal, expanded ? 12 : 0).frame(height: 40)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(LinearGradient(colors: [.white.opacity(active == route ? 0.13 : 0.07),
                                                  .white.opacity(active == route ? 0.055 : 0.025)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .opacity(active == route || hoveredRoute == route ? 1 : 0)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(AppSurface.edge, lineWidth: 1)
                    .opacity(active == route ? 0.7 : hoveredRoute == route ? 0.4 : 0)
                    .allowsHitTesting(false)
            }
            .foregroundStyle(active == route ? .white : .white.opacity(0.65))
            .contentShape(Rectangle())
        }
        .onHover { hoveredRoute = $0 ? route : nil }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hoveredRoute)
        .sidebarTooltip(title, shortcut: shortcut(for: route), isEnabled: !expanded)
        .dropDestination(for: String.self) { values, _ in
            guard route == .collections else { return false }
            let items = values.compactMap(CollectionItem.fromDrag)
            guard !items.isEmpty, let name = OrganizationPrompt.name(title: "New Collection") else { return false }
            let id = store.create(name: name, items: items)
            guard !id.isEmpty else { return false }
            router.showCollections()
            router.selectedCollection = id
            return true
        }
        .accessibilityLabel(title)
        .accessibilityAddTraits(active == route ? .isSelected : [])
        .pointingHandCursor()
    }

    private func shortcut(for route: AppRouter.Route) -> String? {
        switch route {
        case .library: "⌘1"
        case .local: "⌘L"
        case .browse: "⌘B"
        case .collections: "⌘K"
        default: nil
        }
    }
}

private struct SidebarTooltipModifier: ViewModifier {
    let title: String
    var shortcut: String? = nil
    var isEnabled = true

    @State private var isHovering = false
    @State private var isVisible = false

    func body(content: Content) -> some View {
        content
            .onHover { isHovering = $0 }
            .task(id: isHovering && isEnabled) {
                isVisible = false
                guard isEnabled, isHovering else { return }
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.12)) { isVisible = true }
            }
            .overlay(alignment: .leading) {
                if isEnabled && isVisible {
                    HStack(spacing: 0) {
                        SidebarTooltipArrow()
                            .fill(Color(white: 0.16))
                            .frame(width: 7, height: 12)
                        HStack(spacing: 14) {
                            Text(title)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white.opacity(0.96))
                            if let shortcut {
                                Text(shortcut)
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.58))
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(AppSurface().clipShape(RoundedRectangle(cornerRadius: 8)))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(AppSurface.edge, lineWidth: 1)
                        }
                        .shadow(color: .black.opacity(0.4), radius: 10, x: 0, y: 4)
                    }
                    .fixedSize()
                    .offset(x: 54)
                    .zIndex(1000)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .offset(x: -3)))
                }
            }
    }
}

private struct SidebarTooltipArrow: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

private extension View {
    func sidebarTooltip(
        _ title: String,
        shortcut: String? = nil,
        isEnabled: Bool = true
    ) -> some View {
        modifier(SidebarTooltipModifier(title: title, shortcut: shortcut, isEnabled: isEnabled))
    }
}

// Browser history is distinct from moving up one folder.
struct NavigationHistoryButtons: View {
    @Environment(AppRouter.self) private var router
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                Button { router.goBack() } label: { Image(systemName: "chevron.left") }
                    .disabled(!router.canGoBack).help("Back (⌘[)")
                Button { router.goForward() } label: { Image(systemName: "chevron.right") }
                    .disabled(!router.canGoForward).help("Forward (⌘])")
            }
            Menu {
                Button("Back") { router.goBack() }.disabled(!router.canGoBack)
                Button("Forward") { router.goForward() }.disabled(!router.canGoForward)
            } label: { Image(systemName: "arrow.left.arrow.right") }
                .help("Navigation history")
                .accessibilityLabel("Navigation history")
        }
    }
}
