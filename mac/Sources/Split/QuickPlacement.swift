import Cocoa
import Carbon.HIToolbox
import ApplicationServices
import ServiceManagement

// MARK: - Positionnement rapide : maintenir ⌃⌥ pendant un split

/// Un bouton « emplacement » : une zone du mini-écran, à la place et à la taille de la zone qu'elle représente.
final class SwapSlotButton: NSView {
    let slot: Int
    /// Zone libre (fenêtre détachée, ou case vide) : contour en pointillés orange, rien à glisser.
    let isVacant: Bool
    private let pid: pid_t
    private let icon: NSImage?
    private var hovering = false { didSet { needsDisplay = true } }
    /// Une icône est glissée au-dessus de cette zone.
    var dropHover = false { didSet { if oldValue != dropHover { needsDisplay = true } } }
    private var start: NSPoint?
    private var dragging = false { didSet { needsDisplay = true } }
    private var ghost: NSPanel?

    init(slot: Int, item: Placed?) {
        self.slot = slot
        let vacant = item == nil || item!.detached
        self.isVacant = vacant
        self.pid = vacant ? 0 : item!.pid
        self.icon = vacant ? nil : NSRunningApplication(processIdentifier: item!.pid)?.icon
        super.init(frame: .zero)
        if vacant {
            toolTip = tr("Free zone: drag a window here", "Zone libre : glisse une fenêtre ici")
        } else {
            toolTip = WindowManager.appLabel(item!.pid) + " — " + shortTitle(WindowManager.windowTitle(item!.element), max: 40)
                + tr("\nDrag it to another zone to swap, or outside the zones to detach it", "\nGlisse-la vers une autre zone pour échanger, ou hors des zones pour la détacher")
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func menu(for event: NSEvent) -> NSMenu? { nil }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    // Glisser l'icône de la zone. ⌃ + clic peut arriver comme un clic droit : on gère les deux.
    override func mouseDown(with event: NSEvent) { begin() }
    override func rightMouseDown(with event: NSEvent) { begin() }
    override func mouseDragged(with event: NSEvent) { moved() }
    override func rightMouseDragged(with event: NSEvent) { moved() }
    override func mouseUp(with event: NSEvent) { end() }
    override func rightMouseUp(with event: NSEvent) { end() }

    private func begin() {
        guard !isVacant else { return }
        start = NSEvent.mouseLocation
        dragging = false
    }
    private func moved() {
        guard let s0 = start else { return }
        let pt = NSEvent.mouseLocation
        if !dragging {
            guard hypot(pt.x - s0.x, pt.y - s0.y) > 4 else { return }
            dragging = true
            showGhost()
        }
        ghost?.setFrameOrigin(NSPoint(x: pt.x - 22, y: pt.y - 22))
        SwapOverlay.shared.dragHover(at: pt, from: slot)
    }
    private func end() {
        let pt = NSEvent.mouseLocation
        let was = dragging
        start = nil
        dragging = false
        ghost?.orderOut(nil)
        ghost = nil
        SwapOverlay.shared.dragHover(at: nil, from: nil)
        guard was else { return }
        let from = slot
        // Après la fin du glisser : la popup va être reconstruite (cette zone disparaît).
        DispatchQueue.main.async { SwapOverlay.shared.dropZone(from, at: pt) }
    }
    private func showGhost() {
        let g = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 44, height: 44),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        g.level = .popUpMenu
        g.isOpaque = false
        g.backgroundColor = .clear
        g.hasShadow = true
        g.ignoresMouseEvents = true
        g.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let iv = NSImageView(frame: NSRect(x: 0, y: 0, width: 44, height: 44))
        iv.image = icon
        iv.imageScaling = .scaleProportionallyUpOrDown
        g.contentView = iv
        g.alphaValue = 0.9
        let pt = NSEvent.mouseLocation
        g.setFrameOrigin(NSPoint(x: pt.x - 22, y: pt.y - 22))
        g.orderFrontRegardless()
        ghost = g
    }

    override func draw(_ dirtyRect: NSRect) {
        let side = min(bounds.width, bounds.height)
        let radius = min(10, side / 4)
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: radius, yRadius: radius)
        if dropHover {
            NSColor.systemGreen.withAlphaComponent(0.35).setFill()
            path.fill()
            path.lineWidth = 2
            NSColor.systemGreen.setStroke()
            path.stroke()
        } else if isVacant {
            NSColor.systemOrange.withAlphaComponent(0.08).setFill()
            path.fill()
            path.lineWidth = 1.4
            path.setLineDash([5, 4], count: 2, phase: 0)
            NSColor.systemOrange.withAlphaComponent(0.85).setStroke()
            path.stroke()
        } else {
            NSColor.labelColor.withAlphaComponent(hovering ? 0.16 : 0.08).setFill()
            path.fill()
        }
        // L'icône de l'app placée dans la zone (à la place de l'ancien numéro).
        if let img = icon {
            let d = max(14, min(56, side * 0.6))
            img.draw(in: NSRect(x: bounds.midX - d / 2, y: bounds.midY - d / 2, width: d, height: d),
                     from: .zero, operation: .sourceOver, fraction: dragging ? 0.35 : 1)
        }
    }
}

/// Mini-écran du positionnement rapide : chaque zone est posée à sa place réelle, avec sa forme et sa taille réelles
/// (disposition choisie + répartition en cours) et l'icône de l'app qui l'occupe.
final class SwapLayoutMap: NSView {
    override var isFlipped: Bool { true }   // origine en haut à gauche, comme les proportions des emplacements
    private var buttons: [SwapSlotButton] = []

    init(size: NSSize, items: [Placed]) {
        super.init(frame: NSRect(origin: .zero, size: size))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: size.width).isActive = true
        heightAnchor.constraint(equalToConstant: size.height).isActive = true
        for (k, it) in items.enumerated() {
            let b = SwapSlotButton(slot: k, item: it)
            addSubview(b)
            buttons.append(b)
        }
        update()
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Zone sous un point de l'écran (coordonnées Cocoa), ou nil.
    func slot(atScreen pt: NSPoint) -> Int? {
        guard let w = window else { return nil }
        let local = w.convertPoint(fromScreen: pt)
        for b in buttons {
            if b.bounds.contains(b.convert(local, from: nil)) { return b.slot }
        }
        return nil
    }

    func setDropHover(_ slot: Int?) {
        for b in buttons { b.dropHover = b.slot == slot }
    }

    /// Replace les zones selon la répartition actuelle (appelé aussi après chaque − / +).
    func update() {
        let rects = WindowManager.slotRects(buttons.count)
        let g: CGFloat = 3   // petit espace entre les zones
        let w = bounds.width, h = bounds.height
        for (b, u) in zip(buttons, rects) {
            let x = (u.minX * w).rounded(), y = (u.minY * h).rounded()
            let r = (u.maxX * w).rounded(), btm = (u.maxY * h).rounded()
            b.frame = NSRect(x: x + g, y: y + g, width: max(4, r - x - 2 * g), height: max(4, btm - y - 2 * g))
            b.needsDisplay = true
        }
    }
}

/// Une fenêtre ouverte, à glisser dans une case du mini-écran.
final class WindowIconChip: NSView {
    /// nil = app ouverte sans fenêtre : la déposer ouvre une fenêtre de l'app dans la case.
    let element: AXUIElement?
    let pid: pid_t
    private let icon: NSImage?
    private let slotBadge: Int?
    /// Fenêtre pas à l'écran (réduite, app masquée, autre bureau…) : icône plus pâle.
    private let minimized: Bool
    private var hovering = false { didSet { needsDisplay = true } }
    private var start: NSPoint?
    private var dragging = false
    private var ghost: NSPanel?

    init(element: AXUIElement?, pid: pid_t, title: String, slot: Int?, minimized: Bool) {
        self.element = element
        self.pid = pid
        self.icon = NSRunningApplication(processIdentifier: pid)?.icon
        self.slotBadge = slot
        self.minimized = minimized
        super.init(frame: NSRect(x: 0, y: 0, width: 34, height: 34))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 34).isActive = true
        heightAnchor.constraint(equalToConstant: 34).isActive = true
        let app = WindowManager.appLabel(pid)
        toolTip = app + " — " + title + (slot.map { tr(" · zone \($0 + 1)", " · emplacement \($0 + 1)") } ?? "")
    }
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func menu(for event: NSEvent) -> NSMenu? { nil }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    // ⌃ + clic peut arriver comme un clic droit : on gère les deux.
    override func mouseDown(with event: NSEvent) { begin() }
    override func rightMouseDown(with event: NSEvent) { begin() }
    override func mouseDragged(with event: NSEvent) { moved() }
    override func rightMouseDragged(with event: NSEvent) { moved() }
    override func mouseUp(with event: NSEvent) { end() }
    override func rightMouseUp(with event: NSEvent) { end() }

    private func begin() {
        start = NSEvent.mouseLocation
        dragging = false
    }

    private func moved() {
        guard let s0 = start else { return }
        let pt = NSEvent.mouseLocation
        if !dragging {
            guard hypot(pt.x - s0.x, pt.y - s0.y) > 4 else { return }
            dragging = true
            showGhost()
        }
        ghost?.setFrameOrigin(NSPoint(x: pt.x - 22, y: pt.y - 22))
        SwapOverlay.shared.dragHover(at: pt)
    }

    private func end() {
        let pt = NSEvent.mouseLocation
        let wasDragging = dragging
        start = nil
        dragging = false
        ghost?.orderOut(nil)
        ghost = nil
        SwapOverlay.shared.dragHover(at: nil)
        guard wasDragging else { return }
        let el = element, p = pid
        // Après la fin du glisser : les étiquettes vont être reconstruites (cette icône disparaît).
        DispatchQueue.main.async { SwapOverlay.shared.drop(el, pid: p, at: pt) }
    }

    private func showGhost() {
        let g = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 44, height: 44),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        g.level = .popUpMenu
        g.isOpaque = false
        g.backgroundColor = .clear
        g.hasShadow = true
        g.ignoresMouseEvents = true
        g.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let iv = NSImageView(frame: NSRect(x: 0, y: 0, width: 44, height: 44))
        iv.image = icon
        iv.imageScaling = .scaleProportionallyUpOrDown
        g.contentView = iv
        g.alphaValue = 0.9
        let pt = NSEvent.mouseLocation
        g.setFrameOrigin(NSPoint(x: pt.x - 22, y: pt.y - 22))
        g.orderFrontRegardless()
        ghost = g
    }

    override func draw(_ dirtyRect: NSRect) {
        if hovering || dragging {
            NSColor.labelColor.withAlphaComponent(0.14).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8).fill()
        }
        icon?.draw(in: bounds.insetBy(dx: 4, dy: 4), from: .zero, operation: .sourceOver,
                   fraction: minimized ? 0.45 : (dragging ? 0.4 : 1))
        if element == nil {
            // App sans fenêtre : petit « + » (une fenêtre sera ouverte)
            let d: CGFloat = 14
            let r = NSRect(x: bounds.maxX - d - 1, y: 1, width: d, height: d)
            NSColor.systemGray.setFill()
            NSBezierPath(ovalIn: r).fill()
            let t = NSAttributedString(string: "+", attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: NSColor.white])
            let z = t.size()
            t.draw(at: NSPoint(x: r.midX - z.width / 2, y: r.midY - z.height / 2))
        }
        if let s = slotBadge {
            let d: CGFloat = 14
            let r = NSRect(x: bounds.maxX - d - 1, y: 1, width: d, height: d)
            NSColor.controlAccentColor.setFill()
            NSBezierPath(ovalIn: r).fill()
            let t = NSAttributedString(string: "\(s + 1)", attributes: [
                .font: NSFont.systemFont(ofSize: 9, weight: .bold), .foregroundColor: NSColor.white])
            let z = t.size()
            t.draw(at: NSPoint(x: r.midX - z.width / 2, y: r.midY - z.height / 2))
        }
    }
}

/// Petit bouton rond (−/+) utilisable même en tenant ⌃⌥.
/// Un clic = un pas. Rester appuyé = un pas répété au rythme réglé (Prefs.stepRate, en pas par seconde).
/// `action` renvoie false quand on a atteint la limite : la répétition s'arrête.
final class OverlayIconButton: NSView {
    private let symbol: String
    private let action: () -> Bool
    private var hovering = false { didSet { needsDisplay = true } }
    private var repeatTimer: Timer?

    init(symbol: String, action: @escaping () -> Bool) {
        self.symbol = symbol
        self.action = action
        super.init(frame: NSRect(x: 0, y: 0, width: 30, height: 26))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 30).isActive = true
        heightAnchor.constraint(equalToConstant: 26).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseDown(with event: NSEvent) { press() }
    override func rightMouseDown(with event: NSEvent) { press() }
    override func mouseUp(with event: NSEvent) { stopRepeat() }
    override func rightMouseUp(with event: NSEvent) { stopRepeat() }
    override func menu(for event: NSEvent) -> NSMenu? { nil }
    deinit { repeatTimer?.invalidate() }

    private func press() {
        stopRepeat()
        guard action() else { return }
        // Petit délai avant de répéter : un clic simple fait exactement un pas.
        let wait = Timer(timeInterval: 0.35, repeats: false) { [weak self] _ in self?.startRepeat() }
        RunLoop.main.add(wait, forMode: .common)
        repeatTimer = wait
    }

    private func startRepeat() {
        let interval = 1.0 / Double(Prefs.shared.stepRate)
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        repeatTimer = t
        tick()
    }

    private func tick() {
        // Bouton relâché (même si on n'a pas reçu l'événement), ou étiquettes fermées : on arrête.
        guard NSEvent.pressedMouseButtons != 0, window?.isVisible == true, SwapOverlay.shared.visible else {
            stopRepeat()
            return
        }
        if !action() { stopRepeat() }
    }

    private func stopRepeat() {
        repeatTimer?.invalidate()
        repeatTimer = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8)
        NSColor.labelColor.withAlphaComponent(hovering ? 0.2 : 0.09).setFill()
        path.fill()
        let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor.labelColor]))
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
            let z = img.size
            img.draw(in: NSRect(x: bounds.midX - z.width / 2, y: bounds.midY - z.height / 2, width: z.width, height: z.height))
        }
    }
}

final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Maintenir ⌃⌥ pendant un split : une étiquette apparaît au centre de chaque fenêtre,
/// avec les emplacements. Un clic échange instantanément les deux fenêtres.
/// Les autres fenêtres visibles (détachées ou hors du split) ont aussi une étiquette : un clic sur une zone les y place.
final class SwapOverlay {
    static let shared = SwapOverlay()
    private var panels: [NSPanel] = []
    /// Popups affichées : la popup principale (avec le mini-écran `map`) et une mini-popup − / + par zone occupée
    /// (`element` : la fenêtre de la zone, `index` : la zone, `pct` : son pourcentage).
    private var tracked: [(panel: NSPanel, element: AXUIElement?, index: Int?, pct: NSTextField?, map: SwapLayoutMap?)] = []
    private var pending: DispatchWorkItem?
    private var monitors: [Any] = []
    private(set) var visible = false
    /// Pendant qu'on choisit de nouvelles touches, le positionnement rapide ne doit pas se déclencher.
    var suspended = false

    func install() {
        guard monitors.isEmpty else { return }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown], handler: { [weak self] e in
            self?.handle(e)
        }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown], handler: { [weak self] e in
            self?.handle(e)
            return e
        }) { monitors.append(l) }
    }

    private func handle(_ e: NSEvent) {
        if e.type == .keyDown { dismiss(); return }   // touches + une autre touche = un raccourci, pas l'échange
        guard !suspended else { dismiss(); return }
        let f = e.modifierFlags.intersection(swapModMask)
        guard f == Prefs.shared.quickSwapMods else { dismiss(); return }
        guard !visible, pending == nil, Prefs.shared.quickSwap, WindowManager.canRestore() else { return }
        // Petit délai : évite d'afficher les étiquettes quand on tape juste un raccourci ⌃⌥…
        let w = DispatchWorkItem { [weak self] in
            self?.pending = nil
            self?.show()
        }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
    }

    func dismiss() {
        pending?.cancel()
        pending = nil
        guard visible || !panels.isEmpty else { return }
        visible = false
        let old = panels
        panels = []
        tracked = []
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            old.forEach { $0.animator().alphaValue = 0 }
        }, completionHandler: { old.forEach { $0.orderOut(nil) } })
    }

    private func show() {
        let f = NSEvent.modifierFlags.intersection(swapModMask)
        guard !suspended, f == Prefs.shared.quickSwapMods, WindowManager.canRestore() else { return }
        // Sur un bureau en plein écran : rien, juste un petit message.
        if WindowManager.focusedFullScreenWindow() != nil {
            Toast.show(tr("No quick placement in full screen", "Pas de positionnement rapide disponible en plein écran"),
                       symbol: "arrow.up.left.and.arrow.down.right", color: .systemOrange)
            return
        }
        visible = true
        build(animated: true)
    }

    /// Un placement différé (sortie du plein écran) vient de se terminer : les étiquettes suivent.
    func refreshIfVisible() {
        guard visible else { return }
        rebuild()
    }

    private func rebuild() {
        panels.forEach { $0.orderOut(nil) }
        panels = []
        tracked = []
        guard visible else { return }
        build(animated: false)
    }

    /// Changement de disposition depuis les étiquettes (branché sur le même réglage que le menu).
    var onPickLayout: ((LayoutChoice) -> Void)?

    /// Les vignettes « Organiser », comme dans le menu.
    private func makeTiles() -> NSView {
        let t = LayoutTilesView()
        t.translatesAutoresizingMaskIntoConstraints = false
        t.widthAnchor.constraint(equalToConstant: t.frame.width).isActive = true
        t.heightAnchor.constraint(equalToConstant: t.frame.height).isActive = true
        t.onPick = { [weak self] c in self?.pickLayout(c) }
        return t
    }

    /// Changement de disposition depuis les étiquettes : appliqué tout de suite, sans fenêtre « Ajouter / Retirer »,
    /// et les étiquettes restent affichées.
    private func pickLayout(_ c: LayoutChoice) {
        let p = Prefs.shared
        guard !c.isCurrent(p) else { return }
        p.count = c.count
        if let l = c.l2 { p.layout2 = l }
        if let l = c.l3 { p.layout3 = l }
        if let l = c.l4 { p.layout4 = l }
        WindowManager.changeLayoutQuick()
        rebuild()
    }

    /// Après un pas de − / + : on met à jour les pourcentages et on recentre chaque étiquette sur sa fenêtre,
    /// sans recréer les étiquettes (sinon le bouton maintenu disparaîtrait sous le doigt).
    private func refreshShares(_ n: Int, clicked: Int) {
        let share = WindowManager.shares(n)
        var moved: (old: NSRect, dx: CGFloat, dy: CGFloat)?
        for t in tracked {
            t.map?.update()   // les zones du mini-écran suivent la nouvelle répartition
            guard let ix = t.index, let el = t.element else { continue }   // popup principale : elle ne bouge pas
            if ix < share.count, let pct = t.pct { pct.stringValue = "\(Int((share[ix] * 100).rounded())) %" }
            guard let ax = WindowManager.frame(of: el) else { continue }
            let size = t.panel.frame.size
            let midX = ax.midX, midY = WindowManager.primaryHeight - ax.midY
            let old = t.panel.frame
            t.panel.setFrameOrigin(NSPoint(x: (midX - size.width / 2).rounded(), y: (midY - size.height / 2).rounded()))
            if t.index == clicked {
                moved = (old, t.panel.frame.minX - old.minX, t.panel.frame.minY - old.minY)
            }
        }
        // Le curseur suit le bouton − / + qu'on vient d'utiliser (s'il était bien sur cette étiquette).
        guard Prefs.shared.cursorFollowsButtons, let m = moved, m.dx != 0 || m.dy != 0 else { return }
        let mouse = NSEvent.mouseLocation
        guard m.old.contains(mouse) else { return }
        // Cocoa : origine en bas à gauche · CGWarp… : origine en haut à gauche de l'écran principal.
        let target = CGPoint(x: mouse.x + m.dx, y: WindowManager.primaryHeight - (mouse.y + m.dy))
        CGWarpMouseCursorPosition(target)
        CGAssociateMouseAndMouseCursorPosition(1)   // pas de petit « gel » de la souris après le déplacement
    }

    private func build(animated: Bool) {
        let items = WindowManager.aliveSplit()
        guard WindowManager.canRestore(), !items.isEmpty else { visible = false; return }
        let n = items.count
        // Écran du split, et ses proportions pour le mini-écran (espace réellement disponible pour les fenêtres).
        let ref = items.first { !$0.detached } ?? items[0]
        let firstAX = WindowManager.frame(of: ref.element) ?? ref.original
        let avail = WindowManager.availableFrame(WindowManager.screenFor(firstAX))
        let mapW: CGFloat = 340
        let mapH = avail.width > 0 ? min(240, max(130, (mapW * avail.height / avail.width).rounded())) : 200
        var placedFrames: [NSRect] = []

        // 1) La popup principale, au centre de l'écran : dispositions, mini-écran, fenêtres à glisser.
        let map = SwapLayoutMap(size: NSSize(width: mapW, height: mapH), items: items)
        let chips = chipWindows(items)
        var views: [NSView] = [makeTiles(), map]
        if chips.isEmpty {
            views.append(makeHint(tr("No other open window", "Aucune autre fenêtre ouverte")))
        } else {
            views.append(makeChips(chips))
        }
        views.append(makeHint(tr("Drag an icon into a zone · outside the zones to detach it", "Glisse une icône dans une zone · hors des zones pour la détacher")))
        let main = makePanel(views, centeredOn: WindowManager.toAX(avail), avoiding: &placedFrames, animated: animated)
        tracked.append((panel: main, element: nil, index: nil, pct: nil, map: map))

        // 2) Une mini-popup « − 50 % + » au centre de chaque zone occupée.
        let share = WindowManager.shares(n)
        for (i, item) in items.enumerated() where !item.detached {
            guard let ax = WindowManager.frame(of: item.element) else { continue }
            let icon = NSImageView()
            icon.image = NSRunningApplication(processIdentifier: item.pid)?.icon
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 20).isActive = true
            let minus = OverlayIconButton(symbol: "minus") { [weak self] in
                guard WindowManager.stepShare(i, -1, n: n) else { return false }
                self?.refreshShares(n, clicked: i)
                return true
            }
            let pct = NSTextField(labelWithString: "\(i < share.count ? Int((share[i] * 100).rounded()) : 0) %")
            pct.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
            pct.alignment = .center
            pct.translatesAutoresizingMaskIntoConstraints = false
            pct.widthAnchor.constraint(equalToConstant: 52).isActive = true
            let plus = OverlayIconButton(symbol: "plus") { [weak self] in
                guard WindowManager.stepShare(i, 1, n: n) else { return false }
                self?.refreshShares(n, clicked: i)
                return true
            }
            let row = NSStackView(views: [icon, minus, pct, plus])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 6
            row.setCustomSpacing(10, after: icon)
            let panel = makePanel([row], centeredOn: ax, avoiding: &placedFrames, animated: animated, compact: true)
            tracked.append((panel: panel, element: item.element, index: i, pct: pct, map: nil))
        }

        if animated {
            let ps = panels
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                ps.forEach { $0.animator().alphaValue = 1 }
            }
        }
    }

    typealias ChipItem = (el: AXUIElement?, pid: pid_t, title: String, slot: Int?, faded: Bool)

    /// Toutes les fenêtres ouvertes sur le Mac, celles du split en premier :
    /// à l'écran, puis en arrière-plan (réduites, apps masquées, autres bureaux…), puis les apps ouvertes sans fenêtre.
    private func chipWindows(_ items: [Placed]) -> [ChipItem] {
        var out: [ChipItem] = []
        func slotOf(_ el: AXUIElement) -> Int? { items.firstIndex { !$0.detached && CFEqual($0.element, el) } }
        func known(_ el: AXUIElement) -> Bool {
            out.contains { item in
                guard let e = item.el else { return false }
                return CFEqual(e, el)
            }
        }

        // 1) À l'écran (de la plus récente à la plus ancienne)
        for w in WindowManager.orderedWindows() {
            out.append((el: w.element, pid: w.pid, title: WindowManager.windowTitle(w.element),
                        slot: slotOf(w.element), faded: false))
        }
        // 2) En arrière-plan, app par app (l'app active d'abord)
        let me = ProcessInfo.processInfo.processIdentifier
        var apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != me
        }
        apps.sort { $0.isActive && !$1.isActive }
        let hiddenPids = WindowManager.pidsWithHiddenWindows()
        for app in apps {
            let wins = WindowManager.standardWindows(pid: app.processIdentifier)
            if wins.isEmpty {
                // Certaines apps ne montrent pas leurs fenêtres réduites dans le Dock à l'Accessibilité.
                // Si macOS en connaît une (hors écran), on propose l'app : la déposer la fait ressortir du Dock.
                // Les apps vraiment sans fenêtre ne sont pas proposées (elles donnaient « aucune fenêtre trouvée »).
                if hiddenPids.contains(app.processIdentifier) {
                    out.append((el: nil, pid: app.processIdentifier, title: tr("window minimized in the Dock", "fenêtre réduite dans le Dock"),
                                slot: nil, faded: true))
                }
                continue
            }
            for el in wins where !known(el) && !WindowManager.inFullScreen(el) {   // plein écran sur un autre bureau : non
                var title = WindowManager.windowTitle(el)
                if WindowManager.isMinimized(el) { title += tr(" (minimized)", " (réduite)") }
                else if app.isHidden { title += tr(" (app hidden)", " (app masquée)") }
                else { title += tr(" (in the background)", " (en arrière-plan)") }
                out.append((el: el, pid: app.processIdentifier, title: title, slot: slotOf(el), faded: true))
            }
        }

        // Les fenêtres déjà placées sont dans leurs zones : ici, seulement les autres (détachées, hors du split…).
        return Array(out.filter { $0.slot == nil }.prefix(35))
    }

    /// Rangée d'icônes des fenêtres ouvertes, à glisser dans une case (6 par ligne au maximum… puis à la ligne).
    private func makeChips(_ list: [ChipItem]) -> NSView {
        var rows: [NSView] = []
        var cur: [NSView] = []
        func flush() {
            guard !cur.isEmpty else { return }
            let r = NSStackView(views: cur)
            r.orientation = .horizontal
            r.spacing = 4
            rows.append(r)
            cur = []
        }
        for w in list {
            cur.append(WindowIconChip(element: w.el, pid: w.pid, title: w.title, slot: w.slot, minimized: w.faded))
            if cur.count == 7 { flush() }
        }
        flush()
        let v = NSStackView(views: rows)
        v.orientation = .vertical
        v.alignment = .centerX
        v.spacing = 4
        return v
    }

    /// Pendant un glisser : la case sous le curseur s'allume (sur toutes les étiquettes).
    func dragHover(at pt: NSPoint?, from: Int? = nil) {
        for t in tracked {
            guard let m = t.map else { continue }
            let s = pt.flatMap { m.slot(atScreen: $0) }
            m.setDropHover(s == from ? nil : s)   // la zone d'où l'on part ne s'allume pas
        }
    }

    /// Fin du glisser de l'icône d'une zone :
    /// - sur une autre zone : les deux échangent (une zone libre devient celle d'où l'on part) ;
    /// - hors des zones : la fenêtre est détachée (elle reste où elle est, sa zone devient libre).
    func dropZone(_ from: Int, at pt: NSPoint) {
        let target = tracked.lazy.compactMap { $0.map?.slot(atScreen: pt) }.first
        if let t = target {
            guard t != from else { return }
            WindowManager.swapPositions(from, t)
        } else {
            WindowManager.detachSlot(from)
        }
        rebuild()
    }

    /// Fin du glisser : la fenêtre prend la case visée.
    func drop(_ el: AXUIElement?, pid: pid_t, at pt: NSPoint) {
        guard let slot = tracked.lazy.compactMap({ $0.map?.slot(atScreen: pt) }).first else { return }
        let app = NSRunningApplication(processIdentifier: pid)
        guard let el = el else {
            // Fenêtre réduite que l'Accessibilité ne voit pas : on la fait ressortir du Dock, puis on la place.
            WindowManager.bringBack(pid: pid, into: slot) { [weak self] in self?.rebuild() }
            return
        }
        // Laisse le temps à la fenêtre de réapparaître (sortie du Dock, app démasquée) avant de la placer.
        let wasBack = app?.isHidden == true || WindowManager.isMinimized(el)
        if app?.isHidden == true { app?.unhide() }
        if WindowManager.isMinimized(el) { WindowManager.setMinimized(el, false) }
        let place = { [weak self] in
            // Fenêtre en plein écran : elle en sort d'abord, puis prend sa case.
            WindowManager.exitFullScreenThen(el) {
                WindowManager.dock(el, pid: pid, into: slot)
                self?.rebuild()
            }
        }
        if wasBack {
            waitOnScreen(el, tries: 0, then: place)
        } else {
            place()
        }
    }

    /// Attend qu'une fenêtre sortie du Dock (ou d'une app masquée) soit vraiment revenue à l'écran
    /// avant de la placer — l'animation de macOS prend un peu de temps. 2,5 s maximum.
    private func waitOnScreen(_ el: AXUIElement, tries: Int, then: @escaping () -> Void) {
        let back = !WindowManager.isMinimized(el) && WindowManager.orderedWindows().contains { CFEqual($0.element, el) }
        if back || tries >= 25 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: then)   // fin de l'animation
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.waitOnScreen(el, tries: tries + 1, then: then)
        }
    }

    private func makeHint(_ text: String) -> NSTextField {
        let hint = NSTextField(labelWithString: text)
        hint.font = .systemFont(ofSize: 10.5)
        hint.textColor = .tertiaryLabelColor
        return hint
    }

    /// Crée l'étiquette au centre de la fenêtre (`ax` : coordonnées Accessibilité),
    /// décalée vers le bas si elle chevauche une étiquette déjà posée.
    private func makePanel(_ views: [NSView], centeredOn ax: CGRect, avoiding placed: inout [NSRect],
                           animated: Bool, compact: Bool = false) -> NSPanel {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.edgeInsets = compact ? NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
                                   : NSEdgeInsets(top: 14, left: 16, bottom: 12, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let fx = NSVisualEffectView()
        fx.material = .hudWindow
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 16
        fx.layer?.masksToBounds = true
        fx.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: fx.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: fx.trailingAnchor),
            stack.topAnchor.constraint(equalTo: fx.topAnchor),
            stack.bottomAnchor.constraint(equalTo: fx.bottomAnchor)
        ])
        let size = stack.fittingSize

        let panel = OverlayPanel(contentRect: NSRect(origin: .zero, size: size),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.contentView = fx

        let midX = ax.midX, midY = WindowManager.primaryHeight - ax.midY
        var frame = NSRect(x: (midX - size.width / 2).rounded(), y: (midY - size.height / 2).rounded(),
                           width: size.width, height: size.height)
        for _ in 0..<6 {
            guard let hit = placed.first(where: { $0.insetBy(dx: -6, dy: -6).intersects(frame) }) else { break }
            frame.origin.y = hit.minY - frame.height - 10
        }
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: midX, y: midY)) }) {
            let v = screen.visibleFrame
            frame.origin.x = min(max(frame.minX, v.minX + 6), v.maxX - frame.width - 6)
            frame.origin.y = min(max(frame.minY, v.minY + 6), v.maxY - frame.height - 6)
        }
        placed.append(frame)
        panel.setFrame(frame, display: false)
        panel.alphaValue = animated ? 0 : 1
        panel.orderFrontRegardless()
        panels.append(panel)
        return panel
    }
}
