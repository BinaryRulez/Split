import Cocoa
import Carbon.HIToolbox
import ApplicationServices
import ServiceManagement

// MARK: - Fenêtre de choix (ajouter / retirer une fenêtre)

struct PickerItem {
    let icon: NSImage?
    let app: String
    let title: String
    let badge: String?
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }

final class PositionBadge: NSView {
    private let text: String
    init(_ text: String) {
        self.text = text
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 20).isActive = true
        heightAnchor.constraint(equalToConstant: 20).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.1).setFill()
        NSBezierPath(ovalIn: bounds).fill()
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .bold),
                                                .foregroundColor: NSColor.secondaryLabelColor]
        let s = NSAttributedString(string: text, attributes: a)
        let z = s.size()
        s.draw(at: NSPoint(x: bounds.midX - z.width / 2, y: bounds.midY - z.height / 2))
    }
}

final class PickerRow: NSView {
    let index: Int
    var onClick: (Int, Int) -> Void = { _, _ in }
    var selected = false { didSet { refresh() } }
    private var hovering = false { didSet { needsDisplay = true } }
    private let indicator = NSImageView()

    init(index: Int, item: PickerItem) {
        self.index = index
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 50).isActive = true

        let icon = NSImageView()
        icon.image = item.icon
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 32).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 32).isActive = true

        let name = NSTextField(labelWithString: item.app)
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        name.lineBreakMode = .byTruncatingTail
        let sub = NSTextField(labelWithString: item.title)
        sub.font = .systemFont(ofSize: 11.5)
        sub.textColor = .secondaryLabelColor
        sub.lineBreakMode = .byTruncatingTail
        for t in [name, sub] { t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        let texts = NSStackView(views: [name, sub])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 1
        texts.setContentHuggingPriority(.defaultLow, for: .horizontal)

        indicator.translatesAutoresizingMaskIntoConstraints = false
        indicator.widthAnchor.constraint(equalToConstant: 20).isActive = true
        indicator.heightAnchor.constraint(equalToConstant: 20).isActive = true

        var views: [NSView] = []
        if let b = item.badge { views.append(PositionBadge(b)) }
        views += [icon, texts, indicator]
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        row.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 12)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func refresh() {
        let cfg = NSImage.SymbolConfiguration(pointSize: 17, weight: .regular)
        indicator.image = NSImage(systemSymbolName: selected ? "checkmark.circle.fill" : "circle",
                                  accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        indicator.contentTintColor = selected ? .controlAccentColor : .tertiaryLabelColor
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick(index, event.clickCount) }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 1), xRadius: 9, yRadius: 9)
        if selected {
            NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
            path.fill()
        } else if hovering {
            NSColor.labelColor.withAlphaComponent(0.06).setFill()
            path.fill()
        }
    }
}

final class WindowPicker: NSObject, NSWindowDelegate {
    enum Mode { case add, remove }
    private static var active: WindowPicker?

    private let panel: NSPanel
    private let mode: Mode
    private let required: Int
    private var rows: [PickerRow] = []
    private var selection: [Int]
    private let confirmButton = NSButton(title: "", target: nil, action: nil)
    private let completion: ([Int]?) -> Void
    private var finished = false

    static func present(mode: Mode, required: Int, items: [PickerItem], preselected: [Int],
                        completion: @escaping ([Int]?) -> Void) {
        active?.finish(nil)
        let picker = WindowPicker(mode: mode, required: required, items: items, preselected: preselected, completion: completion)
        active = picker
        picker.show()
    }

    private init(mode: Mode, required: Int, items: [PickerItem], preselected: [Int],
                 completion: @escaping ([Int]?) -> Void) {
        self.mode = mode
        self.required = required
        self.completion = completion
        self.selection = Array(preselected.prefix(required))
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 320),
                        styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()

        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(b)?.isHidden = true
        }

        let fx = NSVisualEffectView()
        fx.material = .popover
        fx.blendingMode = .behindWindow
        fx.state = .active
        panel.contentView = fx

        let symbol = NSImageView()
        symbol.image = NSImage(systemSymbolName: mode == .add ? "rectangle.stack.badge.plus" : "rectangle.stack.badge.minus",
                               accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 30, weight: .regular))
        symbol.contentTintColor = .controlAccentColor

        let plural = required > 1
        let titleText: String
        let subText: String
        switch mode {
        case .add:
            titleText = plural ? tr("Add \(required) windows", "Ajouter \(required) fenêtres") : tr("Add a window", "Ajouter une fenêtre")
            subText = plural ? tr("Choose the windows to place in the split.", "Choisis les fenêtres à placer dans le split.") : tr("Choose the window to place in the split.", "Choisis la fenêtre à placer dans le split.")
        case .remove:
            titleText = plural ? tr("Remove \(required) windows", "Retirer \(required) fenêtres") : tr("Remove a window", "Retirer une fenêtre")
            subText = plural ? tr("They will go back where they were.", "Elles retrouveront leur place d'origine.") : tr("It will go back where it was.", "Elle retrouvera sa place d'origine.")
        }
        let title = NSTextField(labelWithString: titleText)
        title.font = .systemFont(ofSize: 17, weight: .bold)
        title.alignment = .center
        let sub = NSTextField(wrappingLabelWithString: subText)
        sub.font = .systemFont(ofSize: 12)
        sub.textColor = .secondaryLabelColor
        sub.alignment = .center
        sub.preferredMaxLayoutWidth = 340

        let list = NSStackView()
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 2
        list.translatesAutoresizingMaskIntoConstraints = false
        for (i, item) in items.enumerated() {
            let r = PickerRow(index: i, item: item)
            r.onClick = { [weak self] idx, clicks in self?.click(idx, clicks: clicks) }
            list.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
            rows.append(r)
        }
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(list)
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = items.count > 6
        scroll.autohidesScrollers = true
        scroll.documentView = doc
        let listHeight = CGFloat(min(items.count, 6)) * 52
        NSLayoutConstraint.activate([
            list.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            list.topAnchor.constraint(equalTo: doc.topAnchor),
            list.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            scroll.widthAnchor.constraint(equalToConstant: 372),
            scroll.heightAnchor.constraint(equalToConstant: listHeight)
        ])

        let cancel = NSButton(title: tr("Cancel", "Annuler"), target: self, action: #selector(cancelTapped))
        cancel.keyEquivalent = "\u{1b}"
        cancel.bezelStyle = .rounded
        cancel.controlSize = .large
        confirmButton.target = self
        confirmButton.action = #selector(confirmTapped)
        confirmButton.keyEquivalent = "\r"
        confirmButton.bezelStyle = .rounded
        confirmButton.controlSize = .large
        let buttons = NSStackView(views: [cancel, confirmButton])
        buttons.distribution = .fillEqually
        buttons.spacing = 10
        buttons.translatesAutoresizingMaskIntoConstraints = false
        buttons.widthAnchor.constraint(equalToConstant: 372).isActive = true

        let main = NSStackView(views: [symbol, title, sub, scroll, buttons])
        main.orientation = .vertical
        main.alignment = .centerX
        main.spacing = 10
        main.setCustomSpacing(4, after: title)
        main.setCustomSpacing(16, after: sub)
        main.setCustomSpacing(18, after: scroll)
        main.edgeInsets = NSEdgeInsets(top: 30, left: 24, bottom: 22, right: 24)
        main.translatesAutoresizingMaskIntoConstraints = false
        fx.addSubview(main)
        NSLayoutConstraint.activate([
            main.leadingAnchor.constraint(equalTo: fx.leadingAnchor),
            main.trailingAnchor.constraint(equalTo: fx.trailingAnchor),
            main.topAnchor.constraint(equalTo: fx.topAnchor),
            main.bottomAnchor.constraint(equalTo: fx.bottomAnchor)
        ])
        refresh()
        fx.layoutSubtreeIfNeeded()
        panel.setContentSize(main.fittingSize)
    }

    private func click(_ i: Int, clicks: Int) {
        if required == 1 {
            selection = [i]
            refresh()
            if clicks >= 2 { confirmTapped() }
            return
        }
        if let k = selection.firstIndex(of: i) {
            selection.remove(at: k)
        } else {
            if selection.count >= required { selection.removeFirst() }
            selection.append(i)
        }
        refresh()
    }

    private func refresh() {
        for r in rows { r.selected = selection.contains(r.index) }
        let verb = mode == .add ? tr("Add", "Ajouter") : tr("Remove", "Retirer")
        confirmButton.title = required > 1 ? "\(verb) (\(selection.count)/\(required))" : verb
        confirmButton.isEnabled = selection.count == required
    }

    @objc private func confirmTapped() {
        guard selection.count == required else { NSSound.beep(); return }
        finish(selection)
    }
    @objc private func cancelTapped() { finish(nil) }

    private func show() {
        Front.show()
        panel.center()
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        let p = panel
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            p.animator().alphaValue = 1
        }
    }

    private func finish(_ result: [Int]?) {
        guard !finished else { return }
        finished = true
        let p = panel
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            p.animator().alphaValue = 0
        }, completionHandler: { p.orderOut(nil) })
        Front.hide()
        if WindowPicker.active === self { WindowPicker.active = nil }
        completion(result)
    }

    func windowWillClose(_ notification: Notification) { finish(nil) }
}
