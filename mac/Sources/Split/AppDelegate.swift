import Cocoa
import Carbon.HIToolbox
import ApplicationServices
import ServiceManagement

// MARK: - App (icône et menu dans la barre des menus)

struct AppEntry { let id: String; let name: String }

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var item: NSStatusItem!
    private var recorder: ShortcutRecorder?
    private var modRecorder: ModifierRecorder?

    static let swapPresets: [NSEvent.ModifierFlags] = [
        [.control, .option], [.option, .command], [.control, .command], [.control, .shift],
        [.option, .shift], [.control, .option, .command], [.option]
    ]

    static let presets: [(code: Int, mods: Int, label: String)] = [
        (kVK_ANSI_S, controlKey | optionKey, "S"),
        (kVK_Space, controlKey | optionKey, "Space"),
        (kVK_Return, controlKey | optionKey, "↩"),
        (kVK_ANSI_S, controlKey | shiftKey, "S"),
        (kVK_ANSI_S, controlKey | cmdKey, "S")
    ]

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppInfo.firstLaunchSetup()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let b = item.button {
            b.target = self
            b.action = #selector(statusClicked)
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
            b.toolTip = tr("Split — click: split / put back as before · right-click: settings", "Split — clic : splitter / remettre comme avant · clic droit : réglages")
        }
        updateIcon()
        WindowManager.onChange = { [weak self] in self?.updateIcon() }

        HotKey.shared.action = {
            SwapOverlay.shared.dismiss()
            WindowManager.toggle()
        }
        SwapOverlay.shared.install()
        SwapOverlay.shared.onPickLayout = { [weak self] c in self?.pickLayout(c) }
        WindowManager.startResizeWatcher()
        WindowManager.startDockWatcher()
        WindowManager.startTitleDoubleClickWatcher()
        WindowManager.startSpaceWatcher()
        if !HotKey.shared.register() { showConflictAlert() }

        if !AXIsProcessTrusted() {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if WindowManager.stageManagerWasOn { StageManager.set(true) }
    }

    // Relancer Split depuis le dossier Applications ouvre son menu.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMenu()
        return false
    }

    private func updateIcon() {
        let active = WindowManager.canRestore()
        let detached = active ? WindowManager.detachedCount : 0
        item.button?.image = active ? Self.activeIcon(detached > 0 ? .systemOrange : .systemGreen) : Self.idleIcon()
        let state = detached == 0 ? tr("Split is on ✓", "Split est actif ✓") : tr("Split is on — ", "Split est actif — ") + freeZones(detached)
        item.button?.toolTip = active
            ? state + tr(" — click: put back as before · right-click: settings", " — clic : remettre comme avant · clic droit : réglages")
            : tr("Split — click: split · right-click: settings", "Split — clic : splitter · clic droit : réglages")
    }

    private static func idleIcon() -> NSImage? {
        let img = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: "Split")
        img?.isTemplate = true
        return img
    }

    /// Icône pleine + pastille avec une coche : verte = tout est en place, orange = une fenêtre est détachée.
    private static func activeIcon(_ badgeColor: NSColor = .systemGreen) -> NSImage {
        let img = NSImage(size: NSSize(width: 24, height: 18), flipped: false) { rect in
            let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor.labelColor]))
            if let base = NSImage(systemSymbolName: "rectangle.split.2x1.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(cfg) {
                let s = base.size
                base.draw(in: NSRect(x: 0, y: (rect.height - s.height) / 2 + 1, width: s.width, height: s.height))
            }
            let d: CGFloat = 10.5
            let badge = NSRect(x: rect.width - d, y: 0, width: d, height: d)
            badgeColor.setFill()
            NSBezierPath(ovalIn: badge).fill()
            let check = NSBezierPath()
            check.lineWidth = 1.6
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            check.move(to: NSPoint(x: badge.minX + 2.7, y: badge.minY + 5.3))
            check.line(to: NSPoint(x: badge.minX + 4.5, y: badge.minY + 3.3))
            check.line(to: NSPoint(x: badge.minX + 7.9, y: badge.minY + 7.2))
            NSColor.white.setStroke()
            check.stroke()
            return true
        }
        img.isTemplate = false
        img.accessibilityDescription = tr("Split on", "Split actif")
        return img
    }

    @objc private func statusClicked() {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp
            || e?.modifierFlags.contains(.control) == true
            || e?.modifierFlags.contains(.option) == true {
            showMenu()
        } else {
            WindowManager.toggle()
        }
    }

    private func showMenu() {
        SwapOverlay.shared.dismiss()
        WindowManager.checkDesk()
        item.menu = buildMenu()
        item.button?.performClick(nil)
        item.menu = nil
    }

    // MARK: Menu

    private func buildMenu() -> NSMenu {
        let p = Prefs.shared
        let m = NSMenu()
        m.autoenablesItems = false

        let restorable = WindowManager.canRestore()
        if !restorable && !WindowManager.lastSplit.isEmpty {
            WindowManager.lastSplit = []
            updateIcon()
        }
        if restorable {
            let st = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            let det = WindowManager.detachedCount
            let label = det == 0 ? tr("●  Split is on", "●  Split est actif") : tr("●  Split is on — ", "●  Split est actif — ") + freeZones(det)
            st.attributedTitle = NSAttributedString(string: label, attributes: [
                .foregroundColor: det == 0 ? NSColor.systemGreen : NSColor.systemOrange,
                .font: NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)
            ])
            m.addItem(st)
            if det > 0 && p.quickSwap {
                info(m, tr("Hold \(p.quickSwapLabel) to put a window back", "Maintiens \(p.quickSwapLabel) pour replacer une fenêtre"))
            }
        }
        m.addItem(actionItem((restorable ? tr("Put back as before", "Remettre comme avant") : tr("Split the windows", "Splitter les fenêtres")) + "   (\(p.shortcutLabel))",
                             #selector(doToggle)))
        m.addItem(.separator())

        var arrange = tr("Arrange — ", "Organiser — ")
        if p.perDesktop, let d = WindowManager.currentDesk, d.total > 1 {
            arrange += d.number > 0 ? tr("desktop \(d.number) — ", "bureau \(d.number) — ") : tr("full screen — ", "plein écran — ")
        }
        info(m, arrange + (LayoutChoice.all.first { $0.isCurrent(p) }?.name ?? ""))
        let tilesItem = NSMenuItem()
        let tiles = LayoutTilesView()
        tiles.onPick = { [weak self] c in self?.pickLayout(c) }
        tilesItem.view = tiles
        m.addItem(tilesItem)

        let gapItem = NSMenuItem()
        let gapView = GapSliderView(current: p.gap)
        gapView.onChange = { [weak self] v in self?.applyGap(v) }
        gapItem.view = gapView
        m.addItem(gapItem)

        let splitCount = WindowManager.canRestore() ? WindowManager.lastSplit.count : p.count
        let kd = WindowManager.kind(splitCount, p)
        let cur = p.ratios(kd)
        let curShares = WindowManager.shares(kind: kd, a: cur.0, b: cur.1)
        let ratioItem = NSMenuItem(title: tr("Proportions: ", "Répartition : ") + WindowManager.sharesLabel(curShares), action: nil, keyEquivalent: "")
        ratioItem.image = NSImage(systemSymbolName: "percent", accessibilityDescription: nil)
        let rm = NSMenu()
        rm.autoenablesItems = false
        for (k, pr) in (Self.ratioPresets[kd] ?? []).enumerated() {
            let sh = WindowManager.shares(kind: kd, a: pr.0, b: pr.1)
            let isOn = abs(pr.0 - cur.0) < 0.01 && abs(pr.1 - cur.1) < 0.01
            let c = choice(WindowManager.sharesLabel(sh), tag: k, on: isOn, #selector(setRatioPreset(_:)))
            c.representedObject = kd
            rm.addItem(c)
        }
        rm.addItem(.separator())
        rm.addItem(actionItem(tr("Back to the default proportions", "Rétablir la répartition par défaut"), #selector(resetRatios)))
        let follow = actionItem(tr("Follow when I resize a window", "Suivre quand je redimensionne une fenêtre"), #selector(toggleFollowResize))
        follow.state = p.followResize ? .on : .off
        rm.addItem(follow)

        // Vitesse des boutons − / + quand on reste appuyé.
        let rateItem = NSMenuItem(title: tr("Speed of − / + when held: \(p.stepRate) %/s", "Vitesse de − / + maintenu : \(p.stepRate) %/s"), action: nil, keyEquivalent: "")
        let rateMenu = NSMenu()
        rateMenu.autoenablesItems = false
        info(rateMenu, tr("1 % steps — steps per second", "Pas de 1 % — nombre de pas par seconde"))
        var rates = Self.stepRates
        if !rates.contains(p.stepRate) { rates.append(p.stepRate); rates.sort() }
        for r in rates {
            let ms = Int((1000.0 / Double(r)).rounded())
            let c = choice(tr("\(r) per second   (1 % every \(ms) ms)", "\(r) par seconde   (1 % toutes les \(ms) ms)"), tag: r, on: p.stepRate == r, #selector(setStepRate(_:)))
            rateMenu.addItem(c)
        }
        rateItem.submenu = rateMenu
        rm.addItem(rateItem)

        rm.addItem(.separator())
        info(rm, tr("Tip: during a split, hold \(p.quickSwapLabel) to", "Astuce : maintiens \(p.quickSwapLabel) pendant un split pour"))
        info(rm, tr("adjust each window with − and + (1 % per click,", "régler chaque fenêtre avec − et + (1 % par clic,"))
        info(rm, tr("keep pressing for a continuous change)", "reste appuyé pour un réglage continu)"))
        ratioItem.submenu = rm
        m.addItem(ratioItem)

        m.addItem(.separator())
        info(m, tr("Window order", "Ordre des fenêtres"))
        let running = runningApps()
        // Fenêtres de chaque app, calculées une seule fois pour tout le menu.
        var windowsByApp: [String: [(id: CGWindowID, title: String)]] = [:]
        func windows(_ appID: String) -> [(id: CGWindowID, title: String)] {
            if let w = windowsByApp[appID] { return w }
            let w = windowEntries(appID)
            windowsByApp[appID] = w
            return w
        }
        let currentChoice = LayoutChoice.all.first { $0.isCurrent(p) }
        for i in 0..<p.count {
            let slot = p.slots[i]
            let sc = SlotChoice(slot)
            let slotShares = WindowManager.shares(p.count)
            let slotPct = i < slotShares.count ? "  ·  \(Int((slotShares[i] * 100).rounded())) %" : ""
            let it = NSMenuItem(title: "\(positionName(i))  —  \(slotLabel(sc, windows: windows))" + slotPct, action: nil, keyEquivalent: "")
            it.image = currentChoice?.positionGlyph(i)
            let sm = NSMenu()
            let auto = choice(tr("Automatic (most recent window)", "Automatique (fenêtre la plus récente)"), tag: i, on: slot.isEmpty, #selector(setSlot(_:)))
            auto.representedObject = ""
            sm.addItem(auto)
            sm.addItem(.separator())
            var list = running
            if !sc.app.isEmpty && !list.contains(where: { $0.id == sc.app }) {
                list.append(AppEntry(id: sc.app, name: appName(sc.app)))
            }
            for a in list {
                let wins = windows(a.id)
                // Plusieurs fenêtres (ou une fenêtre précise déjà choisie) : on les liste une par une sous l'app.
                let chosenHere = sc.app == a.id && sc.windowID != nil
                let detailed = wins.count > 1 || chosenHere
                let c = choice(detailed ? tr("\(a.name) — most recent window", "\(a.name) — fenêtre la plus récente") : a.name,
                               tag: i, on: slot == a.id, #selector(setSlot(_:)))
                c.representedObject = a.id
                c.image = appIcon(a.id)
                sm.addItem(c)
                guard detailed else { continue }
                for w in wins {
                    let code = SlotChoice.encode(app: a.id, window: w.id)
                    let wc = choice(w.title, tag: i, on: slot == code, #selector(setSlot(_:)))
                    wc.representedObject = code
                    wc.indentationLevel = 1
                    sm.addItem(wc)
                }
                if chosenHere, let wid = sc.windowID, !wins.contains(where: { $0.id == wid }) {
                    let gone = choice(tr("Window closed (the most recent one will be used)", "Fenêtre fermée (la plus récente sera utilisée)"), tag: i, on: true, #selector(setSlot(_:)))
                    gone.representedObject = slot
                    gone.indentationLevel = 1
                    sm.addItem(gone)
                }
            }
            it.submenu = sm
            m.addItem(it)
        }
        if p.slots.prefix(p.count).contains(where: { !$0.isEmpty }) {
            m.addItem(actionItem(tr("Set all back to automatic", "Tout remettre en automatique"), #selector(resetSlots)))
        }

        // Templates : enregistrer / charger / supprimer une configuration complète.
        m.addItem(.separator())
        let templates = p.templates
        let current = templates.first { $0.matches(p) }
        let tItem = NSMenuItem(title: "Templates" + (current.map { "  —  \($0.name)" } ?? ""), action: nil, keyEquivalent: "")
        tItem.image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: nil)
        let tm = NSMenu()
        tm.autoenablesItems = false
        tm.addItem(actionItem(tr("Save the current setup…", "Enregistrer la configuration actuelle…"), #selector(saveTemplate)))
        tm.addItem(.separator())
        if templates.isEmpty {
            info(tm, tr("No saved template", "Aucun template enregistré"))
        } else {
            info(tm, tr("Load", "Charger"))
            for (k, t) in templates.enumerated() {
                let it = choice(t.name, tag: k, on: t.name == current?.name, #selector(loadTemplate(_:)))
                let title = NSMutableAttributedString(string: t.name)
                title.append(NSAttributedString(string: "   " + t.summary, attributes: [
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize)
                ]))
                it.attributedTitle = title
                it.indentationLevel = 1
                tm.addItem(it)
            }
            tm.addItem(.separator())
            let del = NSMenuItem(title: tr("Delete", "Supprimer"), action: nil, keyEquivalent: "")
            let dm = NSMenu()
            for (k, t) in templates.enumerated() {
                dm.addItem(choice(t.name, tag: k, on: false, #selector(deleteTemplate(_:))))
            }
            del.submenu = dm
            tm.addItem(del)
        }
        tItem.submenu = tm
        m.addItem(tItem)

        m.addItem(.separator())
        let sc = NSMenuItem(title: tr("Shortcut: \(p.shortcutLabel)", "Raccourci : \(p.shortcutLabel)"), action: nil, keyEquivalent: "")
        let scm = NSMenu()
        for (i, pr) in Self.presets.enumerated() {
            scm.addItem(choice(modSymbols(pr.mods) + pr.label, tag: i,
                               on: p.keyCode == pr.code && p.modifiers == pr.mods, #selector(setPreset(_:))))
        }
        scm.addItem(.separator())
        scm.addItem(actionItem(tr("Customize…", "Personnaliser…"), #selector(recordShortcut)))
        sc.submenu = scm
        m.addItem(sc)
        if !HotKey.shared.isWorking { info(m, tr("⚠︎ This shortcut is already taken: pick another one", "⚠︎ Ce raccourci est déjà pris : choisis-en un autre")) }

        let stageItem = actionItem(tr("Turn off Stage Manager during the split", "Désactiver Stage Manager pendant le split"), #selector(toggleStageManager))
        stageItem.state = p.manageStageManager ? .on : .off
        m.addItem(stageItem)
        let deskItem = actionItem(tr("One layout per desktop (Space)", "Une disposition par bureau (Space)"), #selector(togglePerDesktop))
        deskItem.state = p.perDesktop ? .on : .off
        m.addItem(deskItem)
        let toastItem = actionItem(tr("Show “Split on” on screen", "Afficher « Split activé » à l'écran"), #selector(toggleToast))
        toastItem.state = p.showToast ? .on : .off
        m.addItem(toastItem)
        let swapItem = NSMenuItem(title: tr("Quick placement: ", "Positionnement rapide : ") + (p.quickSwap ? tr("hold \(p.quickSwapLabel)", "maintenir \(p.quickSwapLabel)") : tr("off", "désactivé")),
                                  action: nil, keyEquivalent: "")
        swapItem.image = NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: nil)
        let swm = NSMenu()
        swm.autoenablesItems = false
        let on = actionItem(tr("Turn on quick placement", "Activer le positionnement rapide"), #selector(toggleQuickSwap))
        on.state = p.quickSwap ? .on : .off
        swm.addItem(on)
        swm.addItem(.separator())
        info(swm, tr("Keys to hold during a split", "Touches à maintenir pendant un split"))
        var known = false
        for (k, f) in Self.swapPresets.enumerated() {
            let isOn = p.quickSwapMods == f
            known = known || isOn
            let label = flagSymbols(f) + (f == [.option] ? tr("   (a single key)", "   (une seule touche)") : "")
            let c = choice(label, tag: k, on: isOn, #selector(setSwapPreset(_:)))
            c.isEnabled = p.quickSwap
            swm.addItem(c)
        }
        if !known {
            let c = choice(p.quickSwapLabel + tr("   (custom)", "   (personnalisé)"), tag: -1, on: true, #selector(setSwapPreset(_:)))
            c.isEnabled = p.quickSwap
            swm.addItem(c)
        }
        swm.addItem(.separator())
        let custom = actionItem(tr("Customize…", "Personnaliser…"), #selector(recordSwapMods))
        custom.isEnabled = p.quickSwap
        swm.addItem(custom)
        swm.addItem(.separator())
        let cursorItem = actionItem(tr("The pointer follows the − / + buttons", "Le curseur suit les boutons − / +"), #selector(toggleCursorFollow))
        cursorItem.state = p.cursorFollowsButtons ? .on : .off
        cursorItem.isEnabled = p.quickSwap
        swm.addItem(cursorItem)
        swapItem.submenu = swm
        m.addItem(swapItem)
        let login = actionItem(tr("Start Split at login", "Lancer Split au démarrage du Mac"), #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        m.addItem(login)
        let langItem = NSMenuItem(title: "Language / Langue", action: nil, keyEquivalent: "")
        let lm = NSMenu()
        lm.autoenablesItems = false
        let langAuto = actionItem(tr("Automatic (macOS language)", "Automatique (langue de macOS)"), #selector(setLanguage(_:)))
        langAuto.representedObject = "auto"
        lm.addItem(langAuto)
        lm.addItem(.separator())
        for (code, name) in [("en", "English"), ("fr", "Français")] {
            let it = actionItem(name, #selector(setLanguage(_:)))
            it.representedObject = code
            lm.addItem(it)
        }
        for it in lm.items where it.representedObject as? String == Lang.setting { it.state = .on }
        langItem.submenu = lm
        m.addItem(langItem)
        if !AXIsProcessTrusted() {
            m.addItem(actionItem(tr("⚠︎ Allow Split (Accessibility)…", "⚠︎ Autoriser Split (Accessibilité)…"), #selector(openAX)))
        }

        m.addItem(.separator())
        info(m, tr("Split \(AppInfo.version) for macOS", "Split \(AppInfo.version) pour macOS"))
        if let version = Updater.available {
            let install = actionItem(tr("Install update \(version)", "Installer la mise à jour \(version)"), #selector(installUpdate))
            install.attributedTitle = NSAttributedString(string: install.title, attributes: [.font: NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)])
            install.isEnabled = !Updater.installing
            m.addItem(install)
        }
        m.addItem(actionItem(tr("Check for updates…", "Rechercher une mise à jour…"), #selector(checkUpdates)))
        m.addItem(actionItem(tr("Website (GitHub)", "Site web (GitHub)"), #selector(openWebsite)))
        m.addItem(actionItem(tr("Uninstall Split…", "Désinstaller Split…"), #selector(uninstall)))
        let quit = NSMenuItem(title: tr("Quit Split", "Quitter Split"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        m.addItem(quit)
        return m
    }

    private func actionItem(_ title: String, _ sel: Selector) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        i.target = self
        return i
    }

    private func choice(_ title: String, tag: Int, on: Bool, _ sel: Selector) -> NSMenuItem {
        let i = actionItem(title, sel)
        i.tag = tag
        i.state = on ? .on : .off
        return i
    }

    private func info(_ m: NSMenu, _ s: String) {
        let i = NSMenuItem(title: s, action: nil, keyEquivalent: "")
        i.isEnabled = false
        m.addItem(i)
    }

    private func positionName(_ i: Int) -> String {
        let p = Prefs.shared
        switch p.count {
        case 2:
            return p.layout2 == .rows ? [tr("Top", "Haut"), tr("Bottom", "Bas")][i] : [tr("Left", "Gauche"), tr("Right", "Droite")][i]
        case 3:
            return p.layout3 == .columns
                ? [tr("Left", "Gauche"), tr("Middle", "Milieu"), tr("Right", "Droite")][i]
                : [tr("Left (large)", "Gauche (grande)"), tr("Top right", "Haut droite"), tr("Bottom right", "Bas droite")][i]
        default:
            return p.layout4 == .grid
                ? [tr("Top left", "Haut gauche"), tr("Top right", "Haut droite"), tr("Bottom left", "Bas gauche"), tr("Bottom right", "Bas droite")][i]
                : tr("Column \(i + 1)", "Colonne \(i + 1)")
        }
    }

    private func runningApps() -> [AppEntry] {
        var seen = Set<String>()
        var out: [AppEntry] = []
        for a in NSWorkspace.shared.runningApplications where a.activationPolicy == .regular {
            guard let id = a.bundleIdentifier, id != Bundle.main.bundleIdentifier, !seen.contains(id) else { continue }
            seen.insert(id)
            out.append(AppEntry(id: id, name: a.localizedName ?? id))
        }
        return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Fenêtres d'une app pour le menu, avec un titre lisible et unique (« Fenêtre 2 » si pas de titre, « (2) » si doublon).
    private func windowEntries(_ appID: String) -> [(id: CGWindowID, title: String)] {
        var out: [(id: CGWindowID, title: String)] = []
        var used: [String: Int] = [:]
        for (k, w) in WindowManager.appWindows(appID).enumerated() {
            var t: String? = nil
            var v: CFTypeRef?
            if AXUIElementCopyAttributeValue(w.element, kAXTitleAttribute as CFString, &v) == .success,
               let s = (v as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { t = shortTitle(s) }
            var title = t ?? tr("Window \(k + 1)", "Fenêtre \(k + 1)")
            if WindowManager.isMinimized(w.element) { title += tr(" (minimized)", " (réduite)") }
            let n = (used[title] ?? 0) + 1
            used[title] = n
            if n > 1 { title += " (\(n))" }
            out.append((id: w.id, title: title))
        }
        return out
    }

    /// Texte affiché à côté de la position : « Automatique », « Firefox », ou « Firefox — titre de la fenêtre ».
    private func slotLabel(_ sc: SlotChoice, windows: (String) -> [(id: CGWindowID, title: String)]) -> String {
        if sc.app.isEmpty { return tr("Automatic", "Automatique") }
        let name = appName(sc.app)
        guard let wid = sc.windowID else { return name }
        if let w = windows(sc.app).first(where: { $0.id == wid }) { return "\(name) — \(shortTitle(w.title, max: 35))" }
        return tr("\(name) (window closed)", "\(name) (fenêtre fermée)")
    }

    private func appIcon(_ id: String) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        let img = NSWorkspace.shared.icon(forFile: url.path)
        img.size = NSSize(width: 16, height: 16)
        return img
    }

    // MARK: Actions

    @objc private func doToggle() {
        // Laisse le menu se fermer avant de toucher aux fenêtres.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { WindowManager.toggle() }
    }
    @objc private func setCount(_ s: NSMenuItem) { Prefs.shared.count = s.tag }
    @objc private func setLayout3(_ s: NSMenuItem) { Prefs.shared.layout3 = s.tag == 0 ? .columns : .mainLeft }
    @objc private func setLayout4(_ s: NSMenuItem) { Prefs.shared.layout4 = s.tag == 0 ? .grid : .columns }
    @objc private func setGap(_ s: NSMenuItem) { applyGap(s.tag) }
    private func applyGap(_ v: Int) {
        Prefs.shared.gap = v
        guard WindowManager.canRestore() else { return }
        WindowManager.lastSplit = WindowManager.arrange(WindowManager.aliveSplit(), raise: false)
        updateIcon()
    }
    @objc private func setSlot(_ s: NSMenuItem) {
        var slots = Prefs.shared.slots
        let id = s.representedObject as? String ?? ""
        let index = s.tag
        slots[index] = id
        Prefs.shared.slots = slots
        guard !id.isEmpty, WindowManager.canRestore() else { return }
        // Laisse le menu se fermer, puis remplace la fenêtre en direct.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { WindowManager.replaceSlot(index, with: id) }
    }
    @objc private func resetSlots() { Prefs.shared.slots = ["", "", "", ""] }

    // MARK: Templates

    @objc private func saveTemplate() {
        // Laisse le menu se fermer avant d'ouvrir la fenêtre de saisie.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.askTemplateName() }
    }

    private func askTemplateName() {
        let p = Prefs.shared
        var draft = Template.fromCurrent("", p)
        draft.slots = WindowManager.currentSlotChoices(p)   // les fenêtres réellement en place, pas « auto »
        Front.show()
        defer { Front.hide() }

        let a = NSAlert()
        a.messageText = tr("Save a template", "Enregistrer un template")
        a.informativeText = tr("Current setup: \(draft.summary)\nGive it a name to bring it back in one click.", "Configuration actuelle : \(draft.summary)\nDonne-lui un nom pour la retrouver d'un clic.")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = tr("E.g. Video call, Work, Editing…", "Ex. : Visio, Travail, Montage…")
        field.stringValue = p.templates.first { $0.matches(p) }?.name ?? ""
        a.accessoryView = field
        a.addButton(withTitle: tr("Save", "Enregistrer"))
        a.addButton(withTitle: tr("Cancel", "Annuler"))
        a.window.initialFirstResponder = field
        guard Front.run(a) == .alertFirstButtonReturn else { return }

        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { NSSound.beep(); return }
        var list = p.templates
        var t = draft
        t.name = name
        if let k = list.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            let c = NSAlert()
            c.messageText = tr("Replace “\(list[k].name)”?", "Remplacer « \(list[k].name) » ?")
            c.informativeText = tr("A template already has this name. It will be replaced by the current setup.", "Un template porte déjà ce nom. Il sera remplacé par la configuration actuelle.")
            c.addButton(withTitle: tr("Replace", "Remplacer"))
            c.addButton(withTitle: tr("Cancel", "Annuler"))
            guard Front.run(c) == .alertFirstButtonReturn else { return }
            list[k] = t
        } else {
            list.append(t)
        }
        p.templates = list
        p.slots = t.slots   // l'« Ordre des fenêtres » reflète ce qui vient d'être enregistré
        if p.showToast { Toast.show(tr("Template saved", "Template enregistré"), symbol: "square.and.arrow.down.fill", color: .systemGreen) }
    }

    /// Applique le template et range les fenêtres tout de suite (si un split est en place, il est refait).
    @objc private func loadTemplate(_ s: NSMenuItem) {
        let list = Prefs.shared.templates
        guard s.tag < list.count else { return }
        let t = list[s.tag]
        t.apply(to: Prefs.shared)
        let message = tr("“" + shortTitle(t.name, max: 16) + "” loaded", "« " + shortTitle(t.name, max: 16) + " » chargé")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            if WindowManager.canRestore() {
                // On remet d'abord les fenêtres comme avant le split en cours, pour garder leurs vraies positions d'origine.
                WindowManager.restore()
                self?.updateIcon()
            }
            // Puis on attend que les fenêtres du template soient de retour à l'écran (ex. : sorties du Dock).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                WindowManager.whenSlotsReady(t.slots, count: t.count) { WindowManager.toggle(splitMessage: message) }
            }
        }
    }

    @objc private func deleteTemplate(_ s: NSMenuItem) {
        let tag = s.tag
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            var list = Prefs.shared.templates
            guard tag < list.count else { return }
            Front.show()
            defer { Front.hide() }
            let a = NSAlert()
            a.messageText = tr("Delete the template “\(list[tag].name)”?", "Supprimer le template « \(list[tag].name) » ?")
            a.informativeText = tr("This cannot be undone.", "Cette action est définitive.")
            a.addButton(withTitle: tr("Delete", "Supprimer"))
            a.addButton(withTitle: tr("Cancel", "Annuler"))
            a.buttons.first?.hasDestructiveAction = true
            guard Front.run(a) == .alertFirstButtonReturn else { return }
            list.remove(at: tag)
            Prefs.shared.templates = list
        }
    }
    @objc private func setPreset(_ s: NSMenuItem) {
        let pr = Self.presets[s.tag]
        Prefs.shared.setShortcut(code: pr.code, mods: pr.mods, label: pr.label)
        if !HotKey.shared.register() { showConflictAlert() }
    }
    @objc private func recordShortcut() {
        recorder = ShortcutRecorder { [weak self] in self?.recorder = nil }
        recorder?.start()
    }
    @objc private func setLanguage(_ s: NSMenuItem) {
        Lang.setting = s.representedObject as? String ?? "auto"
        updateIcon()
    }
    @objc private func installUpdate() { Updater.installAvailable() }
    @objc private func checkUpdates() { Updater.checkInteractively() }
    @objc private func openWebsite() { NSWorkspace.shared.open(AppInfo.repoURL) }
    @objc private func uninstall() {
        SwapOverlay.shared.dismiss()
        if WindowManager.canRestore() { WindowManager.toggle() }
        AppInfo.confirmAndUninstall()
    }
    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSSound.beep()
        }
    }
    private func pickLayout(_ c: LayoutChoice) {
        let p = Prefs.shared
        let old = (p.count, p.layout3, p.layout4, p.layout2)
        p.count = c.count
        if let l = c.l2 { p.layout2 = l }
        if let l = c.l3 { p.layout3 = l }
        if let l = c.l4 { p.layout4 = l }
        // Pas de split en cours : le choix est simplement mémorisé pour la prochaine fois.
        guard WindowManager.canRestore() else { return }
        WindowManager.changeLayout(revert: {
            p.count = old.0
            p.layout3 = old.1
            p.layout4 = old.2
            p.layout2 = old.3
        })
    }

    static let ratioPresets: [String: [(Double, Double)]] = [
        "2c": [(0.5, 0.5), (0.6, 0.5), (0.7, 0.5), (0.4, 0.5), (0.3, 0.5)],
        "2r": [(0.5, 0.5), (0.6, 0.5), (0.7, 0.5), (0.4, 0.5), (0.3, 0.5)],
        "3c": [(1.0 / 3, 1.0 / 3), (0.5, 0.25), (0.25, 0.5), (0.25, 0.25)],
        "3m": [(0.5, 0.5), (0.6, 0.5), (0.7, 0.5), (0.4, 0.5)],
        "4g": [(0.5, 0.5), (0.6, 0.5), (0.6, 0.6), (0.4, 0.5)]
    ]

    @objc private func setRatioPreset(_ s: NSMenuItem) {
        guard let kd = s.representedObject as? String, let list = Self.ratioPresets[kd], s.tag < list.count else { return }
        Prefs.shared.setRatios(kd, list[s.tag].0, list[s.tag].1)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { WindowManager.relayout() }
    }
    @objc private func resetRatios() {
        Prefs.shared.ratioTable = [:]
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { WindowManager.relayout() }
    }
    @objc private func toggleFollowResize() { Prefs.shared.followResize.toggle() }
    static let stepRates = [5, 10, 15, 20, 30, 40, 60]
    @objc private func setStepRate(_ s: NSMenuItem) { Prefs.shared.stepRate = s.tag }

    @objc private func toggleStageManager() { Prefs.shared.manageStageManager.toggle() }
    @objc private func toggleToast() { Prefs.shared.showToast.toggle() }
    @objc private func togglePerDesktop() { Prefs.shared.perDesktop.toggle() }
    @objc private func setSwapPreset(_ s: NSMenuItem) {
        guard s.tag >= 0, s.tag < Self.swapPresets.count else { return }
        Prefs.shared.quickSwapMods = Self.swapPresets[s.tag]
        SwapOverlay.shared.dismiss()
        if Prefs.shared.showToast {
            Toast.show(tr("Quick placement: ", "Positionnement rapide : ") + Prefs.shared.quickSwapLabel, symbol: "keyboard.fill", color: .systemGreen)
        }
    }
    @objc private func recordSwapMods() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.modRecorder = ModifierRecorder { [weak self] in self?.modRecorder = nil }
            self?.modRecorder?.start()
        }
    }
    @objc private func toggleCursorFollow() { Prefs.shared.cursorFollowsButtons.toggle() }
    @objc private func toggleQuickSwap() {
        Prefs.shared.quickSwap.toggle()
        if !Prefs.shared.quickSwap { SwapOverlay.shared.dismiss() }
    }
    @objc private func openAX() { WindowManager.openAccessibilitySettings() }
}
