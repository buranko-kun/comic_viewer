import SwiftUI

struct SourcePluginSettingsView: View {
    @Environment(CatalogAggregator.self) private var catalogs
    let plugin: SourcePlugin
    @Environment(\.dismiss) private var dismiss
    @State private var draft: [String: SourcePluginSettingValue] = [:]
    @State private var error: String?

    var body: some View {
        var rows: [NativeSettingsRow] = []
        for setting in plugin.settings ?? [] {
            switch setting.type.lowercased() {
            case "toggle", "bool", "boolean":
                rows.append(.toggle(setting.id, setting.title, Binding(get: { draft[setting.id]?.boolValue ?? false }, set: { draft[setting.id] = .bool($0) })))
            case "select", "picker":
                rows.append(.choice(setting.id, setting.title, stringBinding(for: setting), (setting.options ?? []).map { ($0, $0) }))
            default: rows.append(.field(setting.id, setting.title, stringBinding(for: setting)))
            }
            if let description = setting.description { rows.append(.note(setting.id + ":description", description)) }
        }
        if let error { rows.append(.note("settings-error", error).asError()) }
        return VStack(alignment: .leading, spacing: 12) {
            Text(plugin.name).font(.title2.weight(.semibold))
            NativeSettingsForm(title: "Source settings", rows: rows)
            HStack {
                Button("Reset to Defaults") { draft = Dictionary(uniqueKeysWithValues: (plugin.settings ?? []).map { ($0.id, $0.defaultValue) }) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    do {
                        try SourcePluginSettingsStore.shared.apply(draft, for: plugin)
                        Task { await catalogs.refreshPlugin(plugin.id) }
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 520, height: 420)
        .onAppear { draft = Dictionary(uniqueKeysWithValues: (plugin.settings ?? []).map { ($0.id, SourcePluginSettingsStore.shared.value(for: plugin, key: $0.id)) }) }
    }

    private func stringBinding(for setting: SourcePluginSetting) -> Binding<String> {
        Binding(get: {
            switch draft[setting.id] ?? setting.defaultValue {
            case .string(let value): return value
            case .number(let value): return String(value)
            case .bool(let value): return String(value)
            }
        }, set: { value in
            if setting.type.lowercased() == "number", let number = Double(value) {
                draft[setting.id] = .number(number)
            } else { draft[setting.id] = .string(value) }
        })
    }
}
