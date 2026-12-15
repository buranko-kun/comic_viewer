import SwiftUI

struct ConnectView: View {
    @Environment(ServerConnection.self) private var connection
    @State private var browser = BonjourBrowser()
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @FocusState private var focusedField: Field?
    private enum Field { case address, port, code }

    var body: some View {
        @Bindable var conn = connection
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    VStack(alignment: .leading, spacing: 16) {
                        Image(systemName: "books.vertical.fill")
                            .font(.system(size: 32, weight: .medium))
                            .foregroundStyle(MobileStyle.accent)
                            .frame(width: 70, height: 70)
                            .background(MobileStyle.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 22))
                        Text("Your comics.\nA little closer.")
                            .font(.system(.largeTitle, design: .rounded, weight: .bold))
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Connect to Comic Viewer on your Mac and bring your library to your iPhone.")
                            .font(.body).foregroundStyle(.secondary)
                    }
                    .padding(.top, 18)

                    if !browser.servers.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            sectionLabel("NEARBY MACS")
                            ForEach(browser.servers) { server in
                                Button {
                                    conn.host = server.host; conn.port = server.port
                                    focusedField = .code
                                } label: {
                                    HStack(spacing: 14) {
                                        Image(systemName: "desktopcomputer").font(.title2)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(server.name).font(.subheadline.weight(.semibold))
                                            Text("Tap to select").font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Image(systemName: conn.host == server.host ? "checkmark.circle.fill" : "chevron.right")
                                            .foregroundStyle(MobileStyle.accent)
                                    }
                                    .foregroundStyle(.primary).mobilePanel()
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 16) {
                        sectionLabel("CONNECT TO YOUR MAC")
                        VStack(alignment: .leading, spacing: 18) {
                            VStack(alignment: .leading, spacing: 7) {
                                Text("Server address").font(.subheadline.weight(.medium))
                                TextField("192.168.1.8 or your-mac.local", text: $conn.host)
                                    .textContentType(.URL).keyboardType(.URL)
                                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                                    .focused($focusedField, equals: .address).submitLabel(.next)
                                    .onSubmit { focusedField = .code }
                            }
                            Divider().overlay(MobileStyle.edge)
                            (dynamicTypeSize.isAccessibilitySize
                             ? AnyLayout(VStackLayout(alignment: .leading, spacing: 18))
                             : AnyLayout(HStackLayout(alignment: .top, spacing: 20))) {
                                VStack(alignment: .leading, spacing: 7) {
                                    Text("Pairing code").font(.subheadline.weight(.medium))
                                    TextField("6-digit code", text: $conn.code)
                                        .keyboardType(.numberPad).textContentType(.oneTimeCode)
                                        .font(.title3.monospacedDigit())
                                        .focused($focusedField, equals: .code)
                                        .accessibilityLabel("Pairing code")
                                }
                                VStack(alignment: .leading, spacing: 7) {
                                    Text("Port").font(.subheadline.weight(.medium))
                                    TextField("8080", value: $conn.port, format: .number.grouping(.never))
                                        .keyboardType(.numberPad).focused($focusedField, equals: .port)
                                        .accessibilityLabel("Server port")
                                }
                                .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : 90, alignment: .leading)
                            }
                        }
                        .mobilePanel()
                        Text("On your Mac, open Settings → Sharing to find your address and pairing code. Keep both devices on the same Wi-Fi.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }

                    if let fingerprint = connection.certificateToVerify {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Verify your Mac").font(.headline)
                            Text("Compare this fingerprint with Settings → Sharing on your Mac. Continue only if they match.")
                                .font(.footnote).foregroundStyle(.secondary)
                            Text(fingerprint).font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                            Button("Fingerprints match — trust this Mac") {
                                Task { await connection.confirmCertificate() }
                            }.buttonStyle(.borderedProminent)
                        }.mobilePanel()
                    }

                    if let error = connection.lastError {
                        Button("Verify Mac certificate again") { Task { await connection.inspectCertificate() } }
                            .font(.footnote)
                        Label(error, systemImage: "exclamationmark.circle")
                            .font(.subheadline).foregroundStyle(MobileStyle.accent)
                            .accessibilityAddTraits(.updatesFrequently)
                    }
                    Button {
                        focusedField = nil
                        Task { await connection.connect() }
                    } label: {
                        HStack(spacing: 10) {
                            if connection.isConnecting { ProgressView().tint(.white) }
                            Text(connection.isConnecting ? "Connecting…" : "Connect to library").font(.headline)
                            if !connection.isConnecting { Image(systemName: "arrow.right") }
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 17)
                        .background(MobileStyle.accent, in: RoundedRectangle(cornerRadius: 16))
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(connection.isConnecting || conn.host.trimmingCharacters(in: .whitespaces).isEmpty || conn.code.isEmpty)
                    .opacity(conn.host.isEmpty || conn.code.isEmpty ? 0.45 : 1)
                    .padding(.bottom, 16)
                }
                .frame(maxWidth: 520).padding(.horizontal, 24)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(MobileStyle.background.ignoresSafeArea())
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focusedField = nil }
                }
            }
            .onAppear { browser.start() }
            .onDisappear { browser.stop() }
        }
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title).font(.caption2.weight(.semibold)).tracking(1.5).foregroundStyle(.secondary)
    }
}

struct MobileConnectionButton: View {
    @State private var showingConnection = false
    var body: some View {
        Button { showingConnection = true } label: {
            Image(systemName: "desktopcomputer")
        }
        .accessibilityLabel("Mac connection")
        .sheet(isPresented: $showingConnection) { MobileConnectionDetails() }
    }
}

private struct MobileConnectionDetails: View {
    @Environment(ServerConnection.self) private var connection
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDisconnect = false

    var body: some View {
        NavigationStack {
            ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Label("Paired with your Mac", systemImage: "checkmark.shield.fill")
                    .font(.title3.weight(.semibold))
                Text("\(connection.host):\(String(connection.port))")
                    .font(.subheadline.monospaced()).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Text("Your library and reading progress are shared with Comic Viewer on this Mac.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button("Disconnect", role: .destructive) { confirmDisconnect = true }
                    .buttonStyle(.bordered).tint(MobileStyle.accent)
                Spacer(minLength: 0)
            }
            .padding(24).frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(MobileStyle.background)
            .navigationTitle("Connection").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Disconnect from your Mac?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
                Button("Disconnect", role: .destructive) { dismiss(); connection.disconnect() }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
