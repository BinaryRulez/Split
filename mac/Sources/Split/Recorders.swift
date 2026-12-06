import Cocoa
import Carbon.HIToolbox
import ApplicationServices
import ServiceManagement

// MARK: - Fenêtre d'enregistrement du raccourci

/// Zone qui capte les touches (y compris celles avec ⌘, que macOS réserve d'habitude aux menus).
final class KeyCaptureView: NSView {
    var onKey: (NSEvent) -> Void = { _ in }
    var text = tr("Type your shortcut…", "Tape ton raccourci…") { didSet { needsDisplay = true } }
    var focused = false { didSet { needsDisplay = true } }

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { focused = true; return true }
    override func resignFirstResponder() -> Bool { focused = false; return true }
    override func mouseDown(with event: NSEvent) {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(self)
    }
    override func keyDown(with event: NSEvent) { onKey(event) }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        onKey(event)
        return true
    }
    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10)
        NSColor.controlBackgroundColor.setFill()
        path.fill()
        path.lineWidth = focused ? 2.5 : 1
        (focused ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        path.stroke()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 18, weight: .semibold),
            .foregroundColor: NSColor.labelColor
        ]
        let str = NSAttributedString(string: text, attributes: attrs)
        let sz = str.size()
        str.draw(at: NSPoint(x: bounds.midX - sz.width / 2, y: bounds.midY - sz.height / 2))
    }
}

final class RecorderPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Fenêtre « Personnaliser… » du positionnement rapide : on maintient la ou les touches voulues, puis on relâche.
final class ModifierRecorder: NSObject, NSWindowDelegate {
    private let window: RecorderPanel
    private let capture = KeyCaptureView()
    private var monitors: [Any] = []
    private var peak: NSEvent.ModifierFlags = []
    private var captured = false
    private var finished = false
    private let onClose: () -> Void

    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
        window = RecorderPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 210),
                               styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = tr("Quick placement keys", "Touches du positionnement rapide")
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.delegate = self

        let title = NSTextField(labelWithString: tr("Hold the key or keys you want, then release", "Maintiens la ou les touches voulues, puis relâche"))
        title.font = .boldSystemFont(ofSize: 15)
        title.alignment = .center

        capture.translatesAutoresizingMaskIntoConstraints = false
        capture.widthAnchor.constraint(equalToConstant: 360).isActive = true
        capture.heightAnchor.constraint(equalToConstant: 58).isActive = true
        capture.text = "⌃  ⌥  ⇧  ⌘"
        capture.onKey = { [weak self] e in
            if e.keyCode == UInt16(kVK_Escape) { self?.window.close() } else { NSSound.beep() }
        }

        let current = NSTextField(labelWithString: tr("Currently: \(Prefs.shared.quickSwapLabel)", "Actuellement : \(Prefs.shared.quickSwapLabel)"))
        current.font = .systemFont(ofSize: 12)
        current.textColor = .secondaryLabelColor
        current.alignment = .center
        let hint = NSTextField(labelWithString: tr("Combine ⌃ Control, ⌥ Option, ⇧ Shift and ⌘ Command. Esc to cancel.", "Combine ⌃ Control, ⌥ Option, ⇧ Maj et ⌘ Commande. Échap pour annuler."))
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.alignment = .center

        let stack = NSStackView(views: [title, capture, current, hint])
        stack.orientation = .vertical
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        window.contentView = stack
    }

    func start() {
        SwapOverlay.shared.suspended = true
        SwapOverlay.shared.dismiss()
        Front.show()
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        window.makeFirstResponder(capture)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            NSApp.activate(ignoringOtherApps: true)
            self.window.makeKeyAndOrderFront(nil)
            self.window.makeFirstResponder(self.capture)
        }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown], handler: { [weak self] e in
            guard let self = self else { return e }
            if e.type == .keyDown {
                if e.keyCode == UInt16(kVK_Escape) { self.window.close() } else { NSSound.beep() }
                return nil
            }
            self.flags(e.modifierFlags)
            return e
        }) { monitors.append(l) }
        // Filet de sécurité si la fenêtre n'a pas reçu le focus.
        if let g = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] e in
            DispatchQueue.main.async { self?.flags(e.modifierFlags) }
        }) { monitors.append(g) }
    }

    private func flags(_ raw: NSEvent.ModifierFlags) {
        guard !captured, !finished else { return }
        let f = raw.intersection(swapModMask)
        if f.isEmpty {
            guard !peak.isEmpty else { return }
            captured = true
            Prefs.shared.quickSwapMods = peak
            capture.text = "✓  " + flagSymbols(peak)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { self.window.close() }
        } else {
            peak.formUnion(f)
            capture.text = flagSymbols(peak)
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard !finished else { return }
        finished = true
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        Front.hide()
        // On attend que les touches soient relâchées avant de réactiver le positionnement rapide.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { SwapOverlay.shared.suspended = false }
        if captured, Prefs.shared.showToast {
            Toast.show(tr("Quick placement: ", "Positionnement rapide : ") + Prefs.shared.quickSwapLabel, symbol: "keyboard.fill", color: .systemGreen)
        }
        onClose()
    }
}

final class ShortcutRecorder: NSObject, NSWindowDelegate {
    private let window: RecorderPanel
    private let capture = KeyCaptureView()
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var captured = false
    private var finished = false
    private let onClose: () -> Void

    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
        window = RecorderPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 200),
                               styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = tr("Split shortcut", "Raccourci de Split")
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.delegate = self

        let title = NSTextField(labelWithString: tr("Press your new key combination", "Appuie sur ta nouvelle combinaison"))
        title.font = .boldSystemFont(ofSize: 15)
        title.alignment = .center

        capture.translatesAutoresizingMaskIntoConstraints = false
        capture.widthAnchor.constraint(equalToConstant: 360).isActive = true
        capture.heightAnchor.constraint(equalToConstant: 58).isActive = true
        capture.onKey = { [weak self] e in self?.handle(e) }

        let current = NSTextField(labelWithString: tr("Current shortcut: \(Prefs.shared.shortcutLabel)", "Raccourci actuel : \(Prefs.shared.shortcutLabel)"))
        current.font = .systemFont(ofSize: 12)
        current.textColor = .secondaryLabelColor
        current.alignment = .center
        let hint = NSTextField(labelWithString: tr("With at least ⌃, ⌥, ⇧ or ⌘ (e.g. ⌃⌥S). Esc to cancel.", "Avec au moins ⌃, ⌥, ⇧ ou ⌘ (ex. ⌃⌥S). Échap pour annuler."))
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.alignment = .center

        let stack = NSStackView(views: [title, capture, current, hint])
        stack.orientation = .vertical
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        window.contentView = stack
    }

    func start() {
        HotKey.shared.unregister()
        Front.show()
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        window.makeFirstResponder(capture)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            NSApp.activate(ignoringOtherApps: true)
            self.window.makeKeyAndOrderFront(nil)
            self.window.makeFirstResponder(self.capture)
        }
        // Quand Split a le focus : on capte tout, avant même les menus.
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] e in
            guard let self = self else { return e }
            if e.type == .flagsChanged { self.preview(e); return e }
            self.handle(e)
            return nil
        }
        // Filet de sécurité : si macOS n'a pas donné le focus à la fenêtre, on capte quand même la touche.
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            DispatchQueue.main.async { self?.handle(e) }
        }
    }

    private func preview(_ e: NSEvent) {
        guard !captured else { return }
        let s = modSymbols(carbonMods(e.modifierFlags))
        capture.text = s.isEmpty ? tr("Type your shortcut…", "Tape ton raccourci…") : s + " …"
    }

    private func handle(_ e: NSEvent) {
        guard !captured, !finished else { return }
        if e.keyCode == UInt16(kVK_Escape) { window.close(); return }
        let mods = carbonMods(e.modifierFlags)
        guard mods != 0 else {
            capture.text = tr("Add ⌃, ⌥, ⇧ or ⌘", "Ajoute ⌃, ⌥, ⇧ ou ⌘")
            NSSound.beep()
            return
        }
        captured = true
        let label = keyName(code: Int(e.keyCode), chars: e.charactersIgnoringModifiers)
        Prefs.shared.setShortcut(code: Int(e.keyCode), mods: mods, label: label)
        capture.text = "✓  " + modSymbols(mods) + label
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.window.close() }
    }

    func windowWillClose(_ notification: Notification) {
        guard !finished else { return }
        finished = true
        if let m = localMonitor { NSEvent.removeMonitor(m); localMonitor = nil }
        if let m = globalMonitor { NSEvent.removeMonitor(m); globalMonitor = nil }
        Front.hide()
        if !HotKey.shared.register() { showConflictAlert() }
        onClose()
    }
}
