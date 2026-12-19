import SwiftUI
import AppKit

/// Descriptions retain the existing bindings/actions; all scrolling controls are AppKit views.
struct NativeSettingsRow {
    enum Kind {
        case section, note, value(String)
        case toggle(Binding<Bool>)
        case choice(Binding<String>, [(String, String)], Bool)
        case field(Binding<String>, Bool, (() -> Void)?)
        case editor(Binding<String>)
        case button(() -> Void, Bool)
        case actionLine(String, String, () -> Void, Bool)
        case progress(Double?)
        case image(NSImage)
        case custom(CGFloat, () -> NSView, (NSView) -> Void)
        var signature: String {
            switch self {
            case .section: "section"
            case .note: "note"
            case .value: "value"
            case .toggle: "toggle"
            case .choice(_, _, let segmented): segmented ? "segments" : "choice"
            case .field(_, let secure, _): secure ? "secure" : "field"
            case .editor: "editor"
            case .button: "button"
            case .actionLine: "action"
            case .progress: "progress"
            case .image: "image"
            case .custom: "custom"
            }
        }
    }
    var id: String
    var title: String
    var kind: Kind
    var enabled = true
    var error = false
    func disabled(_ disabled: Bool) -> Self { var row = self; row.enabled = !disabled; return row }
    func asError() -> Self { var row = self; row.error = true; return row }
    static func section(_ id: String, _ title: String) -> Self { Self(id: id, title: title, kind: .section) }
    static func note(_ id: String, _ text: String) -> Self { Self(id: id, title: text, kind: .note) }
    static func value(_ id: String, _ title: String, _ value: String) -> Self { Self(id: id, title: title, kind: .value(value)) }
    static func toggle(_ id: String, _ title: String, _ binding: Binding<Bool>) -> Self { Self(id: id, title: title, kind: .toggle(binding)) }
    static func choice(_ id: String, _ title: String, _ binding: Binding<String>, _ options: [(String, String)], segmented: Bool = false) -> Self {
        Self(id: id, title: title, kind: .choice(binding, options, segmented))
    }
    static func choice<T: RawRepresentable>(_ id: String, _ title: String, _ binding: Binding<T>, _ options: [(String, String)], segmented: Bool = false) -> Self where T.RawValue == String {
        choice(id, title, Binding(get: { binding.wrappedValue.rawValue }, set: { if let value = T(rawValue: $0) { binding.wrappedValue = value } }), options, segmented: segmented)
    }
    static func field(_ id: String, _ title: String, _ binding: Binding<String>, secure: Bool = false, submit: (() -> Void)? = nil) -> Self { Self(id: id, title: title, kind: .field(binding, secure, submit)) }
    static func editor(_ id: String, _ title: String, _ binding: Binding<String>) -> Self { Self(id: id, title: title, kind: .editor(binding)) }
    static func button(_ id: String, _ title: String, destructive: Bool = false, _ action: @escaping () -> Void) -> Self { Self(id: id, title: title, kind: .button(action, destructive)) }
    static func action(_ id: String, _ title: String, detail: String, button: String, destructive: Bool = false, _ action: @escaping () -> Void) -> Self { Self(id: id, title: title, kind: .actionLine(detail, button, action, destructive)) }
    static func progress(_ id: String, _ title: String, _ value: Double? = nil) -> Self { Self(id: id, title: title, kind: .progress(value)) }
    static func image(_ id: String, _ title: String, _ image: NSImage) -> Self { Self(id: id, title: title, kind: .image(image)) }
    static func custom(_ id: String, height: CGFloat, make: @escaping () -> NSView, update: @escaping (NSView) -> Void) -> Self { Self(id: id, title: "", kind: .custom(height, make, update)) }
}

struct NativeSettingsForm: NSViewRepresentable {
    var title: String
    var rows: [NativeSettingsRow]
    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.makeView() }
    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.update()
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 700, height: proposal.height ?? 600)
    }
    final class Coordinator: NSObject, NSTextFieldDelegate, NSTextViewDelegate {
        var parent: NativeSettingsForm
        private let stack = NSStackView()
        private let heading = NSTextField(labelWithString: "")
        private var cache: [String: Entry] = [:]
        private var order: [String] = []
        private weak var scroll: SettingsScrollView?
        init(parent: NativeSettingsForm) { self.parent = parent }
        final class Entry {
            let kind: String
            let view: NSView
            var control: NSControl?
            var label: NSTextField?
            var detail: NSTextField?
            var textView: NSTextView?
            var progress: NSProgressIndicator?
            var custom: NSView?
            var customHeight: NSLayoutConstraint?
            var options: [(String, String)] = []
            init(kind: String, view: NSView) { self.kind = kind; self.view = view }
        }
        func makeView() -> NSScrollView {
            let scroll = SettingsScrollView()
            self.scroll = scroll
            scroll.clipsToBounds = true
            scroll.contentView.clipsToBounds = true
            stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 14
            stack.setHuggingPriority(.defaultLow, for: .horizontal)
            stack.translatesAutoresizingMaskIntoConstraints = false
            scroll.install(stack, inset: 22)
            heading.font = .systemFont(ofSize: 22, weight: .semibold)
            update()
            return scroll
        }
        func update() {
            heading.stringValue = parent.title
            let offset = scroll?.contentView.bounds.origin ?? .zero
            let ids = parent.rows.map { $0.id + ":" + $0.kind.signature }
            if ids != order {
                for view in stack.arrangedSubviews { stack.removeArrangedSubview(view); view.removeFromSuperview() }
                if !parent.title.isEmpty { append(heading) }
                var kept: [String: Entry] = [:]
                for row in parent.rows {
                    let key = row.id + ":" + row.kind.signature
                    let entry = cache[key] ?? makeEntry(row)
                    kept[key] = entry; append(entry.view)
                }
                cache = kept; order = ids
            }
            for row in parent.rows {
                guard let entry = cache[row.id + ":" + row.kind.signature] else { continue }
                entry.control?.isEnabled = row.enabled
                entry.label?.stringValue = row.title
                entry.label?.textColor = row.error ? .systemRed : (row.enabled ? .labelColor : .secondaryLabelColor)
                switch row.kind {
                case .note: entry.label?.textColor = row.error ? .systemRed : .secondaryLabelColor
                case .value(let value): entry.detail?.stringValue = value
                case .toggle(let binding):
                    (entry.control as? NSButton)?.title = row.title
                    (entry.control as? NSButton)?.state = binding.wrappedValue ? .on : .off
                case .button: (entry.control as? NSButton)?.title = row.title
                case .choice(let binding, let options, let segmented):
                    if entry.options.map(\.0) != options.map(\.0) || entry.options.map(\.1) != options.map(\.1) {
                        if segmented, let control = entry.control as? NSSegmentedControl {
                            control.segmentCount = options.count
                            for (index, option) in options.enumerated() { control.setLabel(option.1, forSegment: index) }
                        } else if let control = entry.control as? NSPopUpButton {
                            control.removeAllItems(); control.addItems(withTitles: options.map(\.1))
                        }
                        entry.options = options
                    }
                    let index = options.firstIndex { $0.0 == binding.wrappedValue } ?? -1
                    if let control = entry.control as? NSSegmentedControl { control.selectedSegment = index }
                    else { (entry.control as? NSPopUpButton)?.selectItem(at: index) }
                case .field(let binding, _, _):
                    if let field = entry.control as? NSTextField, field.stringValue != binding.wrappedValue {
                        field.stringValue = binding.wrappedValue; field.currentEditor()?.string = binding.wrappedValue
                    }
                case .editor(let binding):
                    if let text = entry.textView, text.string != binding.wrappedValue { text.string = binding.wrappedValue }
                    entry.textView?.isEditable = row.enabled
                case .actionLine(let detail, let title, _, _):
                    entry.detail?.stringValue = detail
                    (entry.control as? NSButton)?.title = title
                    entry.control?.setAccessibilityLabel(title + " " + row.title)
                case .progress(let value):
                    let bar = entry.progress!
                    if bar.isIndeterminate != (value == nil) { bar.isIndeterminate = value == nil }
                    if let value { bar.stopAnimation(nil); bar.doubleValue = min(1, max(0, value)) }
                    else { bar.startAnimation(nil) }
                case .image(let image): (entry.custom as? NSImageView)?.image = image
                case .custom(let height, _, let update):
                    entry.customHeight?.constant = height
                    if let custom = entry.custom { update(custom) }
                default: break
                }
            }
            scroll?.pendingOffset = offset
            scroll?.needsLayout = true
        }
        private func append(_ view: NSView) {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        private func column(_ views: [NSView], spacing: CGFloat = 6) -> NSStackView {
            let view = NSStackView(views: views); view.orientation = .vertical; view.alignment = .leading; view.spacing = spacing
            view.translatesAutoresizingMaskIntoConstraints = false; view.setHuggingPriority(.defaultLow, for: .horizontal)
            for child in views { child.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true }
            return view
        }
        private func line(_ views: [NSView]) -> NSStackView {
            let view = NSStackView(views: views); view.orientation = .horizontal; view.alignment = .centerY
            view.distribution = .fill; view.spacing = 14; view.translatesAutoresizingMaskIntoConstraints = false
            return view
        }
        private func label(_ text: String, secondary: Bool = false, wrapping: Bool = false) -> NSTextField {
            let label = wrapping ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: secondary ? 12 : 13)
            label.textColor = secondary ? .secondaryLabelColor : .labelColor
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.setContentHuggingPriority(.defaultLow, for: .horizontal)
            return label
        }
        private func makeEntry(_ row: NativeSettingsRow) -> Entry {
            let title = label(row.title, wrapping: row.kind.signature == "note")
            func entry(_ view: NSView, control: NSControl? = nil, detail: NSTextField? = nil) -> Entry {
                let value = Entry(kind: row.kind.signature, view: view); value.label = title; value.control = control; value.detail = detail
                control?.identifier = NSUserInterfaceItemIdentifier(row.id)
                control?.setAccessibilityLabel(row.title)
                return value
            }
            switch row.kind {
            case .section:
                title.font = .systemFont(ofSize: 15, weight: .semibold)
                let rule = NSBox(); rule.boxType = .separator
                return entry(column([rule, title], spacing: 12))
            case .note: return entry(labelEntry(title, wrappingText: row.title))
            case .value:
                let value = label(""); value.isSelectable = true; value.alignment = .right
                value.setContentHuggingPriority(.defaultHigh, for: .horizontal)
                return entry(line([title, value]), detail: value)
            case .toggle:
                let control = NativeActionButton(checkboxWithTitle: row.title, target: nil, action: nil)
                control.handler = { [weak self] in self?.activate(row.id) }; control.wire()
                let result = entry(control, control: control); result.label = nil
                return result
            case .choice(_, _, let segmented):
                let control: NSControl = segmented ? NSSegmentedControl() : NSPopUpButton(frame: .zero, pullsDown: false)
                control.target = self; control.action = #selector(changed(_:))
                control.setContentHuggingPriority(.defaultHigh, for: .horizontal)
                control.widthAnchor.constraint(lessThanOrEqualToConstant: 400).isActive = true
                return entry(line([title, control]), control: control)
            case .field(_, let secure, _):
                let field: NSTextField = secure ? NSSecureTextField() : NSTextField()
                field.placeholderString = row.title; field.font = .systemFont(ofSize: 13)
                field.delegate = self; field.target = self; field.action = #selector(submit(_:))
                field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                return entry(column([title, field]), control: field)
            case .editor:
                let text = NSTextView()
                text.isRichText = false; text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
                text.isAutomaticQuoteSubstitutionEnabled = false; text.isAutomaticDashSubstitutionEnabled = false
                text.delegate = self; text.identifier = NSUserInterfaceItemIdentifier(row.id)
                text.setAccessibilityLabel(row.title); text.autoresizingMask = [.width]
                text.textContainer?.widthTracksTextView = true; text.isHorizontallyResizable = false
                let scroller = NSScrollView(); scroller.hasVerticalScroller = true; scroller.scrollerStyle = .overlay
                scroller.borderType = .bezelBorder; scroller.documentView = text
                scroller.heightAnchor.constraint(equalToConstant: 150).isActive = true
                let result = entry(column([title, scroller])); result.textView = text
                return result
            case .button(_, let destructive):
                let button = NativeActionButton(frame: .zero); button.title = row.title; button.bezelStyle = .rounded
                button.handler = { [weak self] in self?.activate(row.id) }; button.wire()
                if destructive { button.contentTintColor = .systemRed }
                let result = entry(button, control: button); result.label = nil; return result
            case .actionLine(let detail, let buttonTitle, _, let destructive):
                let subtitle = label(detail, secondary: true)
                subtitle.lineBreakMode = .byTruncatingMiddle; subtitle.isSelectable = true
                let text = column([title, subtitle], spacing: 2)
                let button = NativeActionButton(frame: .zero); button.title = buttonTitle; button.bezelStyle = .rounded
                button.setContentHuggingPriority(.defaultHigh, for: .horizontal)
                button.handler = { [weak self] in self?.activate(row.id) }; button.wire()
                if destructive { button.contentTintColor = .systemRed }
                return entry(line([text, button]), control: button, detail: subtitle)
            case .progress:
                let progress = NSProgressIndicator(); progress.style = .bar; progress.minValue = 0; progress.maxValue = 1
                let result = entry(column([title, progress])); result.progress = progress; return result
            case .image(let image):
                let view = NSView(); let imageView = NSImageView(); imageView.image = image; imageView.imageScaling = .scaleProportionallyUpOrDown
                imageView.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(imageView)
                NSLayoutConstraint.activate([view.heightAnchor.constraint(equalToConstant: 150), imageView.centerXAnchor.constraint(equalTo: view.centerXAnchor), imageView.topAnchor.constraint(equalTo: view.topAnchor), imageView.heightAnchor.constraint(equalToConstant: 150), imageView.widthAnchor.constraint(equalToConstant: 150)])
                let result = entry(view); result.custom = imageView; return result
            case .custom(let height, let make, _):
                let view = make()
                let constraint = view.heightAnchor.constraint(equalToConstant: height); constraint.isActive = true
                let result = entry(view); result.custom = view; result.customHeight = constraint; return result
            }
        }
        private func labelEntry(_ field: NSTextField, wrappingText: String) -> NSView {
            // Keep one label instance for status updates and dynamic wrapping.
            field.isEditable = false; field.isSelectable = true; field.maximumNumberOfLines = 0
            field.cell?.wraps = true; field.cell?.isScrollable = false
            return field
        }
        private func row(_ id: String) -> NativeSettingsRow? { parent.rows.first { $0.id == id } }
        private func activate(_ id: String) {
            guard let row = row(id), row.enabled else { return }
            switch row.kind {
            case .button(let action, _): action()
            case .actionLine(_, _, let action, _): action()
            case .toggle(let binding):
                if let button = cache[id + ":toggle"]?.control as? NSButton { binding.wrappedValue = button.state == .on }
            default: break
            }
        }
        @objc private func changed(_ sender: NSControl) {
            guard let id = sender.identifier?.rawValue, let row = row(id), row.enabled,
                  case .choice(let binding, let options, _) = row.kind else { return }
            let index = (sender as? NSSegmentedControl)?.selectedSegment ?? (sender as? NSPopUpButton)?.indexOfSelectedItem ?? -1
            if options.indices.contains(index) { binding.wrappedValue = options[index].0 }
        }
        @objc private func submit(_ sender: NSTextField) {
            guard let id = sender.identifier?.rawValue, let row = row(id), row.enabled, case .field(_, _, let submit) = row.kind else { return }
            submit?()
        }
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField, let id = field.identifier?.rawValue,
                  let row = row(id), row.enabled, case .field(let binding, _, _) = row.kind else { return }
            binding.wrappedValue = field.stringValue
        }
        func textDidChange(_ notification: Notification) {
            guard let text = notification.object as? NSTextView, let id = text.identifier?.rawValue,
                  let row = row(id), row.enabled, case .editor(let binding) = row.kind else { return }
            binding.wrappedValue = text.string
        }
    }
}

final class NativeActionButton: NSButton {
    var handler: (() -> Void)?
    func wire() { target = self; action = #selector(run) }
    @objc private func run() { handler?() }
}

final class SettingsScrollView: NSScrollView {
    private final class FlippedView: NSView { override var isFlipped: Bool { true } }

    private weak var stack: NSStackView?
    private var documentWidth: NSLayoutConstraint?
    private var inset: CGFloat = 0
    var pendingOffset: NSPoint?

    func install(_ stack: NSStackView, inset: CGFloat) {
        self.inset = inset
        self.stack = stack
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        let document = FlippedView()
        document.autoresizingMask = [.width]
        documentView = document
        let width = document.widthAnchor.constraint(equalToConstant: frame.width)
        width.isActive = true
        documentWidth = width
        document.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: inset),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -inset),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: inset)
        ])
    }

    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); documentWidth?.constant = newSize.width; needsLayout = true }
    override func layout() {
        super.layout()
        guard let documentView, let stack else { return }
        documentWidth?.constant = frame.width
        if documentView.frame.width != frame.width { documentView.setFrameSize(NSSize(width: frame.width, height: documentView.frame.height)) }
        stack.layoutSubtreeIfNeeded()
        let height = max(contentView.bounds.height, stack.fittingSize.height + 2 * inset)
        if abs(documentView.frame.height - height) > 0.5 { documentView.setFrameSize(NSSize(width: frame.width, height: height)) }
        if let offset = pendingOffset {
            pendingOffset = nil
            contentView.scroll(to: offset); reflectScrolledClipView(contentView)
        }
    }
}
