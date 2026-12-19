import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// A single native scrolling form keeps clip-position changes out of SwiftUI's control/focus graph.
struct NativeSourcesSettingsPane: NSViewRepresentable {
    var sources: [CatalogSource]
    var plugins: [SourcePlugin]
    @Binding var newURL: String
    @Binding var newPluginURL: String
    var note: String?
    var add: () -> Void
    var importText: () -> Void
    var removeSource: (CatalogSource) -> Void
    var installURL: () -> Void
    var installFile: () -> Void
    var togglePlugin: (SourcePlugin, Bool) -> Void
    var develop: (SourcePlugin) -> Void
    var session: (SourcePlugin) -> Void
    var configure: (SourcePlugin) -> Void
    var updatePlugin: (SourcePlugin) -> Void
    var removePlugin: (SourcePlugin) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.makeView() }
    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.update()
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 700, height: proposal.height ?? 600)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: NativeSourcesSettingsPane
        private var previousSources: [CatalogSource]?
        private var previousPlugins: [SourcePlugin]?
        private let sourceRows = NSStackView()
        private let pluginRows = NSStackView()
        private let sourceField = NSTextField()
        private let pluginField = NSTextField()
        private let noteLabel = NSTextField(wrappingLabelWithString: "")
        private var addButton: NSButton!
        private var installButton: NSButton!
        private weak var scrollView: SourcesScrollView?

        init(parent: NativeSourcesSettingsPane) { self.parent = parent }

        func makeView() -> NSScrollView {
            let scroll = SourcesScrollView()
            scrollView = scroll
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.scrollerStyle = .overlay
            let document = FlippedView()
            document.autoresizingMask = [.width]
            scroll.documentView = document
            let width = document.widthAnchor.constraint(equalToConstant: scroll.frame.width)
            width.isActive = true
            scroll.documentWidth = width
            configureField(sourceField, placeholder: "https://server.example/catalog.json", label: "Catalog source URL")
            configureField(pluginField, placeholder: "https://github.com/user/repo/blob/main/source.js", label: "Source plugin URL")
            configureStack(sourceRows); configureStack(pluginRows)
            addButton = button("Add") { [weak self] in self?.parent.add() }
            installButton = button("Install") { [weak self] in self?.parent.installURL() }
            let feeds = stack([
                label("Catalog sources", size: 14, weight: .semibold),
                label("Catalog feeds used by the Online section.", secondary: true), sourceRows,
                row([sourceField, addButton]),
                button("Import from .txt…", symbol: "square.and.arrow.down") { [weak self] in self?.parent.importText() },
                label("One URL per line. Use Name | URL for a custom name.", secondary: true)
            ])
            let extensions = stack([
                label("Source plugins", size: 14, weight: .semibold),
                label("Add JavaScript source plugins without rebuilding the app.", secondary: true), pluginRows,
                row([pluginField, installButton]),
                button("Install local .js…", symbol: "doc.badge.plus") { [weak self] in self?.parent.installFile() },
                noteLabel,
                label("Plugins run as JavaScript. Install only from sources you trust.", secondary: true)
            ])
            noteLabel.font = .systemFont(ofSize: 12)
            noteLabel.textColor = .secondaryLabelColor
            let content = stack([label("Sources", size: 22, weight: .semibold), panel(feeds), panel(extensions)], spacing: 18)
            document.addSubview(content)
            scroll.stack = content
            NSLayoutConstraint.activate([
                content.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 20),
                content.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -20),
                content.topAnchor.constraint(equalTo: document.topAnchor, constant: 20)
            ])
            update()
            return scroll
        }

        func update() {
            if previousSources != parent.sources {
                previousSources = parent.sources
                clear(sourceRows)
                if parent.sources.isEmpty { sourceRows.addArrangedSubview(label("No catalog sources yet.", secondary: true)) }
                for source in parent.sources {
                    let text = stack([label(source.name, weight: .medium), label(source.url.absoluteString, size: 11, secondary: true)], spacing: 2)
                    let remove = icon("trash", label: "Remove \(source.name)", destructive: true) { [weak self] in self?.parent.removeSource(source) }
                    let entry = row([text, remove])
                    sourceRows.addArrangedSubview(entry)
                    entry.widthAnchor.constraint(equalTo: sourceRows.widthAnchor).isActive = true
                }
            }
            if previousPlugins != parent.plugins {
                previousPlugins = parent.plugins
                clear(pluginRows)
                if parent.plugins.isEmpty { pluginRows.addArrangedSubview(label("No source plugins installed.", secondary: true)) }
                for plugin in parent.plugins {
                    let enabled = ActionSwitch()
                    enabled.state = plugin.enabled ? .on : .off
                    enabled.setAccessibilityLabel("Enable \(plugin.name)")
                    enabled.handler = { [weak self] value in self?.parent.togglePlugin(plugin, value) }
                    let text = stack([label(plugin.name, weight: .medium), label("\(plugin.id) · v\(plugin.version)", size: 11, secondary: true)], spacing: 2)
                    var controls: [NSView] = [enabled, text,
                        icon("hammer", label: "Develop and test \(plugin.name)") { [weak self] in self?.parent.develop(plugin) },
                        icon("safari", label: "Open browser session for \(plugin.name)") { [weak self] in self?.parent.session(plugin) }]
                    if !(plugin.settings ?? []).isEmpty {
                        controls.append(icon("gearshape", label: "Settings for \(plugin.name)") { [weak self] in self?.parent.configure(plugin) })
                    }
                    controls.append(icon("arrow.clockwise", label: "Update \(plugin.name)") { [weak self] in self?.parent.updatePlugin(plugin) })
                    controls.append(icon("trash", label: "Remove \(plugin.name)", destructive: true) { [weak self] in self?.parent.removePlugin(plugin) })
                    let entry = row(controls)
                    pluginRows.addArrangedSubview(entry)
                    entry.widthAnchor.constraint(equalTo: pluginRows.widthAnchor).isActive = true
                }
            }
            sync(sourceField, value: parent.newURL); sync(pluginField, value: parent.newPluginURL)
            updateValidation()
            noteLabel.stringValue = parent.note ?? ""
            noteLabel.isHidden = parent.note?.isEmpty != false
            scrollView?.needsLayout = true
        }

        func controlTextDidChange(_ notification: Notification) {
            if notification.object as? NSTextField === sourceField { parent.newURL = sourceField.stringValue }
            else if notification.object as? NSTextField === pluginField { parent.newPluginURL = pluginField.stringValue }
            updateValidation()
        }
        @objc private func submit(_ sender: NSTextField) {
            if sender === sourceField, addButton.isEnabled { parent.add() }
            else if sender === pluginField, installButton.isEnabled { parent.installURL() }
        }
        private func updateValidation() {
            addButton.isEnabled = CatalogSourceStore.makeURL(from: sourceField.stringValue) != nil
            installButton.isEnabled = SourcePluginStore.makeURL(from: pluginField.stringValue) != nil
        }
        private func configureField(_ field: NSTextField, placeholder: String, label: String) {
            field.placeholderString = placeholder
            field.setAccessibilityLabel(label)
            field.font = .systemFont(ofSize: 13)
            field.isEditable = true; field.isSelectable = true
            field.delegate = self; field.target = self; field.action = #selector(submit(_:))
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        private func sync(_ field: NSTextField, value: String) {
            guard field.stringValue != value else { return }
            field.stringValue = value
            field.currentEditor()?.string = value
        }
        private func label(_ text: String, size: CGFloat = 13, weight: NSFont.Weight = .regular, secondary: Bool = false) -> NSTextField {
            let view = NSTextField(labelWithString: text)
            view.font = .systemFont(ofSize: size, weight: weight)
            view.textColor = secondary ? .secondaryLabelColor : .labelColor
            view.lineBreakMode = .byTruncatingMiddle
            view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return view
        }
        private func configureStack(_ view: NSStackView, spacing: CGFloat = 10) {
            view.orientation = .vertical; view.alignment = .leading; view.spacing = spacing
            view.setHuggingPriority(.defaultLow, for: .horizontal)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        private func stack(_ views: [NSView], spacing: CGFloat = 10) -> NSStackView {
            let view = NSStackView(views: views); configureStack(view, spacing: spacing)
            for child in views { child.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true }
            return view
        }
        private func row(_ views: [NSView]) -> NSStackView {
            let view = NSStackView(views: views)
            view.orientation = .horizontal; view.alignment = .centerY; view.distribution = .fill; view.spacing = 10
            view.translatesAutoresizingMaskIntoConstraints = false
            return view
        }
        private func panel(_ content: NSView) -> NSView {
            let view = NSView(); view.translatesAutoresizingMaskIntoConstraints = false
            view.wantsLayer = true; view.layer?.cornerRadius = 8
            view.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.035).cgColor
            view.layer?.borderColor = NSColor.white.withAlphaComponent(0.08).cgColor; view.layer?.borderWidth = 1
            view.addSubview(content)
            NSLayoutConstraint.activate([
                content.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
                content.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
                content.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
                content.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -14)
            ])
            return view
        }
        private func button(_ title: String, symbol: String? = nil, handler: @escaping () -> Void) -> NSButton {
            let button = ActionButton(frame: .zero)
            button.title = title
            button.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            button.handler = handler; button.bezelStyle = .rounded
            if let symbol { button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil); button.imagePosition = .imageLeading }
            return button
        }
        private func icon(_ symbol: String, label: String, destructive: Bool = false, handler: @escaping () -> Void) -> NSButton {
            let button = self.button("", symbol: symbol, handler: handler)
            button.isBordered = false; button.imagePosition = .imageOnly
            button.toolTip = label; button.setAccessibilityLabel(label)
            button.contentTintColor = destructive ? .systemRed : .labelColor
            button.widthAnchor.constraint(equalToConstant: 24).isActive = true
            return button
        }
        private func clear(_ stack: NSStackView) {
            for view in stack.arrangedSubviews { stack.removeArrangedSubview(view); view.removeFromSuperview() }
        }
    }
    private final class SourcesScrollView: NSScrollView {
        weak var stack: NSStackView?
        var documentWidth: NSLayoutConstraint?
        var pendingOffset: NSPoint?
        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            documentWidth?.constant = newSize.width
            needsLayout = true
        }
        override func layout() {
            super.layout()
            guard let documentView, let stack else { return }
            let width = frame.width
            documentWidth?.constant = width
            if abs(documentView.frame.width - width) > 0.5 { documentView.setFrameSize(NSSize(width: width, height: documentView.frame.height)) }
            stack.layoutSubtreeIfNeeded()
            let height = max(contentView.bounds.height, stack.fittingSize.height + 40)
            if abs(documentView.frame.height - height) > 0.5 { documentView.setFrameSize(NSSize(width: width, height: height)) }
        }
    }

    private final class FlippedView: NSView { override var isFlipped: Bool { true } }
    private final class ActionButton: NSButton {
        var handler: (() -> Void)?
        override init(frame frameRect: NSRect) { super.init(frame: frameRect); target = self; action = #selector(run) }
        required init?(coder: NSCoder) { super.init(coder: coder); target = self; action = #selector(run) }
        @objc private func run() { handler?() }
    }
    private final class ActionSwitch: NSSwitch {
        var handler: ((Bool) -> Void)?
        override init(frame frameRect: NSRect) { super.init(frame: frameRect); target = self; action = #selector(run) }
        required init?(coder: NSCoder) { super.init(coder: coder); target = self; action = #selector(run) }
        @objc private func run() { handler?(state == .on) }
    }
}
