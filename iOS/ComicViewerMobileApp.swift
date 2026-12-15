import SwiftUI

@main
struct ComicViewerMobileApp: App {
    @State private var connection = ServerConnection()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(connection)
                .preferredColorScheme(.dark)
                .tint(MobileStyle.accent)
        }
    }
}

enum MobileStyle {
    static let background = Color(red: 0.035, green: 0.04, blue: 0.05)
    static let surface = Color(red: 0.075, green: 0.085, blue: 0.10)
    static let accent = Color(red: 1, green: 0.30, blue: 0.26)
    static let edge = Color.white.opacity(0.08)
}

extension View {
    func mobilePanel() -> some View {
        padding(18)
            .background(MobileStyle.surface, in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(MobileStyle.edge))
    }
}

private struct RootView: View {
    @Environment(ServerConnection.self) private var connection
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if connection.isConnected {
                TabView {
                    LibraryBrowseView(dir: nil, title: "Library")
                        .tabItem { Label("Library", systemImage: "books.vertical") }
                    MobileCollectionsView()
                        .tabItem { Label("Collections", systemImage: "rectangle.stack") }
                }
            } else {
                ConnectView()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { connection.retryPendingProgress() }
        }
        .task {
            guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
                  NSClassFromString("XCTestCase") == nil else { return }
            if !connection.isConnected, !connection.host.isEmpty, !connection.code.isEmpty {
                await connection.connect()
            }
        }
    }
}
