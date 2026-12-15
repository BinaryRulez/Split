import Cocoa
import Carbon.HIToolbox
import ApplicationServices
import ServiceManagement

// API privée stable (utilisée par Rectangle, AltTab…) : relie une fenêtre Accessibilité à son ID système.
@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: inout CGWindowID) -> AXError

// MARK: - Gestion des fenêtres

struct WinRef {
    let pid: pid_t
    let element: AXUIElement
    let bundleID: String?
    let cgBounds: CGRect
    let wid: CGWindowID
}

struct Placed {
    let element: AXUIElement
    let pid: pid_t
    let original: CGRect   // position avant le split (coordonnées Accessibilité)
    var applied: CGRect    // position réellement obtenue après le split
    /// Fenêtre « détachée » : tu l'as déplacée à la main. Son emplacement reste libre,
    /// Split ne la replace plus (et ne la bouge pas au « remettre comme avant »).
    /// Le positionnement rapide permet de la remettre dans un emplacement.
    var detached = false
    /// Emplacement vide, sans aucune fenêtre (ex. : passage à 3 cases avec seulement 2 fenêtres à l'écran).
    /// Toujours « libre » (detached = true) : il s'affiche en pointillés orange et se remplit par le positionnement rapide.
    var empty = false

    static func emptySlot() -> Placed {
        Placed(element: AXUIElementCreateSystemWide(), pid: 0, original: .zero, applied: .zero, detached: true, empty: true)
    }
}

enum WindowManager {
    /// Mémoire du dernier split, pour pouvoir tout remettre comme avant.
    static var lastSplit: [Placed] = []
    static var onChange: () -> Void = {}
    /// Stage Manager était actif avant le split : on le rallume au retour.
    static var stageManagerWasOn = false
    /// Fenêtre qui était en plein écran avant le split : elle y retourne au « remettre comme avant ».
    static var fullScreenWindow: AXUIElement?
    /// Change à chaque split / retour : annule les corrections encore en attente d'un ancien split.
    static var generation = 0
    /// Fenêtres sorties du split par un remplacement (réduites) : elles reviennent au « remettre comme avant ».
    static var swappedOut: [Placed] = []
    /// Fenêtres qui étaient réduites avant d'entrer dans le split : elles y retournent au « remettre comme avant ».
    static var reMinimize: [AXUIElement] = []
    /// Fenêtres du dernier split, par position : le split suivant les reprend en priorité dans ses
    /// positions automatiques, même si d'autres fenêtres sont passées devant entre-temps.
    static var remembered: [(pid: pid_t, wid: CGWindowID)?] = []
    /// Fenêtres sorties du Dock juste avant un split : elles y retournent au « remettre comme avant ».
    private static var revived: [AXUIElement] = []
    private static var busy = false

    // MARK: Bureaux (Spaces) : chaque bureau a son propre split, actif ou non

    private struct DeskState {
        var lastSplit: [Placed] = []
        var swappedOut: [Placed] = []
        var reMinimize: [AXUIElement] = []
        var remembered: [(pid: pid_t, wid: CGWindowID)?] = []
        var stageManagerWasOn = false
        var fullScreenWindow: AXUIElement?
        var display: CGDirectDisplayID?
    }
    private static var desks: [String: DeskState] = [:]
    private static var desk: String?
    /// Écran du split en cours : c'est le bureau de cet écran qui compte.
    static var splitDisplay: CGDirectDisplayID?
    /// Bureau affiché (numéro et nombre de bureaux), pour le menu.
    static var currentDesk: Spaces.Current?

    /// Si on a changé de bureau, on range le split du bureau quitté (ses fenêtres restent où elles sont)
    /// et on reprend celui du bureau affiché. Appelé quand macOS change de bureau, et avant chaque action.
    static func checkDesk() {
        let info = Spaces.current(on: canRestore() ? splitDisplay : nil)
        currentDesk = info
        let now = info?.key ?? ""
        guard let old = desk else {
            desk = now
            Prefs.shared.switchDesk(now)   // au démarrage : la disposition du bureau affiché
            return
        }
        guard now != old else { return }
        SwapOverlay.shared.dismiss()
        desks[old] = DeskState(lastSplit: lastSplit, swappedOut: swappedOut, reMinimize: reMinimize, remembered: remembered,
                               stageManagerWasOn: stageManagerWasOn, fullScreenWindow: fullScreenWindow, display: splitDisplay)
        let next = desks.removeValue(forKey: now) ?? DeskState()
        lastSplit = next.lastSplit
        swappedOut = next.swappedOut
        reMinimize = next.reMinimize
        remembered = next.remembered
        stageManagerWasOn = next.stageManagerWasOn
        fullScreenWindow = next.fullScreenWindow
        splitDisplay = next.display
        dragging = nil
        lastArrange = Date()   // le temps que macOS finisse d'afficher le bureau
        generation += 1
        desk = now
        Prefs.shared.switchDesk(now)
        onChange()
    }

    static func startSpaceWatcher() {
        checkDesk()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                          object: nil, queue: .main) { _ in
            checkDesk()
            // L'animation de changement de bureau peut finir un peu après la notification.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { checkDesk() }
        }
    }

    /// Un appui = split. Appui suivant (si rien n'a bougé entre-temps) = retour à la disposition d'avant.
    static func toggle(splitMessage: String? = nil) {
        guard !busy, ensureTrusted() else { return }
        checkDesk()
        if canRestore() {
            restore()
            if Prefs.shared.showToast {
                Toast.show(tr("Put back as before", "Remis comme avant"), symbol: "arrow.uturn.backward.circle.fill", color: .systemBlue)
            }
            onChange()
            return
        }
        var delay: Double = 0
        // Fenêtres à retrouver (split précédent, fenêtres précises des réglages) réduites ou masquées :
        // on les fait revenir à l'écran, le temps de l'animation, avant de splitter.
        if reviveForSplit() { delay = 0.6 }
        // Fenêtre en plein écran : on la fait d'abord revenir sur le bureau.
        if let fs = focusedFullScreenWindow() {
            setFullScreen(fs, false)
            fullScreenWindow = fs
            delay = 1.2   // durée de l'animation de sortie du plein écran
        }
        var disabledSM = false
        if Prefs.shared.manageStageManager && StageManager.isOn {
            StageManager.set(false)
            stageManagerWasOn = true
            disabledSM = true
            delay = max(delay, 0.6)   // le temps que macOS ressorte les fenêtres rangées sur le côté
        }
        if delay > 0 {
            busy = true
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { finishSplit(disabledNow: disabledSM, message: splitMessage) }
        } else {
            finishSplit(disabledNow: false, message: splitMessage)
        }
    }

    private static func finishSplit(disabledNow: Bool, message: String? = nil) {
        busy = false
        if split() {
            if Prefs.shared.showToast {
                if lastSplit.allSatisfy({ $0.empty }) {
                    Toast.show(tr("Zones ready: hold \(Prefs.shared.quickSwapLabel) to drag your windows into them", "Zones prêtes : maintiens \(Prefs.shared.quickSwapLabel) pour y glisser tes fenêtres"),
                               symbol: "rectangle.dashed", color: .systemOrange)
                } else {
                    Toast.show(message ?? tr("Split on", "Split activé"), symbol: "checkmark.circle.fill", color: .systemGreen)
                }
            }
        } else {
            if disabledNow {
                StageManager.set(true)
                stageManagerWasOn = false
            }
            if let fs = fullScreenWindow {
                setFullScreen(fs, true)
                fullScreenWindow = nil
            }
        }
        onChange()
    }

    static func focusedFullScreenWindow() -> AXUIElement? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &v) == .success,
              let w = v, CFGetTypeID(w) == AXUIElementGetTypeID() else { return nil }
        let el = w as! AXUIElement
        var fs: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, "AXFullScreen" as CFString, &fs) == .success,
              (fs as? NSNumber)?.boolValue == true else { return nil }
        return el
    }

    static func setFullScreen(_ el: AXUIElement, _ on: Bool) {
        AXUIElementSetAttributeValue(el, "AXFullScreen" as CFString, on ? kCFBooleanTrue : kCFBooleanFalse)
    }

    /// Certaines apps (Electron, sortie de plein écran…) replacent leur fenêtre juste après qu'on l'a bougée.
    /// On revérifie un peu plus tard et on corrige si besoin (3 essais max).
    static func settle(_ targets: [(el: AXUIElement, pid: pid_t, rect: CGRect)], attempt: Int = 0) {
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempt == 0 ? 0.25 : 0.45)) {
            guard gen == generation, !lastSplit.isEmpty else { return }
            var redo = false
            for t in targets {
                guard let cur = frame(of: t.el) else { continue }
                if abs(cur.minX - t.rect.minX) > 4 || abs(cur.minY - t.rect.minY) > 4 ||
                   abs(cur.width - t.rect.width) > 4 || abs(cur.height - t.rect.height) > 4 {
                    setFrame(t.el, t.rect, pid: t.pid)
                    redo = true
                }
            }
            lastSplit = lastSplit.map { p in
                var c = p
                if !c.detached { c.applied = frame(of: c.element) ?? c.applied }
                return c
            }
            onChange()
            if redo && attempt < 2 { settle(targets, attempt: attempt + 1) }
        }
    }

    /// Split actif : au moins une fenêtre encore ouverte et toujours à sa place (non détachée).
    /// Les fenêtres déplacées à la main sont « détachées » (voir pollResize) sans arrêter le split.
    /// Split actif : il reste au moins une zone — fenêtre placée, fenêtre détachée encore ouverte, ou zone vide.
    /// Même si toutes les fenêtres sont détachées (réduites dans le Dock, déplacées…), les zones restent
    /// là pour qu'on puisse les remplir par le positionnement rapide. Le split ne s'arrête que si on le désactive,
    /// ou si toutes ses fenêtres ont été fermées.
    static func canRestore() -> Bool {
        lastSplit.contains { $0.empty || frame(of: $0.element) != nil }
    }

    /// Nombre de fenêtres détachées encore ouvertes (pour l'icône et le menu).
    static var detachedCount: Int {
        lastSplit.filter { $0.detached && ($0.empty || frame(of: $0.element) != nil) }.count
    }

    /// Pour enregistrer un template : chaque emplacement désigne la fenêtre qui y est réellement
    /// (au lieu de « Automatique », qui prendrait la fenêtre la plus récente au moment de recharger).
    /// Pas de split en cours, ou emplacement libre : on garde le réglage actuel.
    static func currentSlotChoices(_ p: Prefs) -> [String] {
        var slots = p.slots
        guard canRestore() else { return slots }
        let items = aliveSplit()
        guard items.count == p.count else { return slots }
        for (i, it) in items.enumerated() where i < slots.count && !it.detached {
            guard let app = bundleID(it.pid) else { continue }
            if let wid = windowID(it.element) {
                slots[i] = SlotChoice.encode(app: app, window: wid)
            } else {
                slots[i] = app
            }
        }
        return slots
    }

    /// Attend que les fenêtres voulues par ces emplacements soient visibles à l'écran
    /// (ex. : une fenêtre qui ressort du Dock), puis appelle `done`. 2,5 s maximum.
    static func whenSlotsReady(_ slots: [String], count: Int, deadline: Date? = nil, _ done: @escaping () -> Void) {
        let limit = deadline ?? Date().addingTimeInterval(2.5)
        let pool = orderedWindows()
        let ready = slots.prefix(count).allSatisfy { raw -> Bool in
            let c = SlotChoice(raw)
            if c.app.isEmpty { return true }   // automatique : rien à attendre
            if let wid = c.windowID, let w = findWindow(app: c.app, id: wid) {
                return pool.contains { $0.wid == w.id }   // la fenêtre précise existe : on attend qu'elle soit à l'écran
            }
            // App seule (ou fenêtre précise fermée) : une de ses fenêtres à l'écran, ou rien à attendre si elle n'en a pas.
            return pool.contains { $0.bundleID == c.app } || appWindows(c.app).isEmpty
        }
        if ready || Date() >= limit {
            done()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { whenSlotsReady(slots, count: count, deadline: limit, done) }
        }
    }

    /// Plus aucune fenêtre à sa place : le split est terminé (les fenêtres restent où elles sont).
    static func endSplit() {
        lastSplit = []
        swappedOut = []
        reMinimize = []
        dragging = nil
        fullScreenWindow = nil
        zoomDetached = []
        generation += 1
    }

    /// Une fenêtre détachée reprend son emplacement (resté libre) dans le split.
    static func reattach(_ el: AXUIElement) {
        guard let k = lastSplit.firstIndex(where: { $0.detached && CFEqual($0.element, el) }) else { return }
        lastSplit[k].detached = false
        zoomDetached.removeAll { CFEqual($0, el) }
        lastSplit = arrange(aliveSplit(), raise: false)
        AXUIElementPerformAction(el, kAXRaiseAction as CFString)
        if Prefs.shared.showToast {
            Toast.show(tr("Window back in place", "Fenêtre rattachée"), symbol: "checkmark.circle.fill", color: .systemGreen)
        }
        onChange()
    }

    /// Une fenêtre détachée est-elle revenue toute seule à son emplacement (à quelques pixels près) ?
    /// Ex. : macOS lui rend sa taille d'avant, ou tu la redéposes pile à sa place.
    private static func returnedWindow() -> AXUIElement? {
        // Écran du split : celui d'une fenêtre placée, sinon d'une fenêtre détachée, sinon l'écran principal.
        let refFrame = lastSplit.first(where: { !$0.detached }).flatMap { frame(of: $0.element) }
            ?? lastSplit.first(where: { !$0.empty }).flatMap { frame(of: $0.element) }
        let screen = refFrame.map { screenFor($0) } ?? NSScreen.main ?? NSScreen.screens[0]
        let p = Prefs.shared
        let rects = layoutRects(n: lastSplit.count, in: availableFrame(screen), gap: CGFloat(p.gap), prefs: p).map { toAX($0) }
        let t: CGFloat = 12
        for (k, it) in lastSplit.enumerated() where it.detached && k < rects.count {
            if let z = zoomPending, CFEqual(z, it.element) { continue }
            guard let cur = frame(of: it.element), !isMinimized(it.element) else { continue }
            let r = rects[k]
            if abs(cur.minX - r.minX) <= t && abs(cur.minY - r.minY) <= t &&
               abs(cur.width - r.width) <= t && abs(cur.height - r.height) <= t {
                return it.element
            }
        }
        return nil
    }

    /// Positionnement rapide : icône d'une zone lâchée hors des zones = la fenêtre est détachée.
    static func detachSlot(_ i: Int) {
        guard i < lastSplit.count, !lastSplit[i].detached else { return }
        detach([i])
    }

    /// Fenêtres déplacées à la main : elles sont détachées, le reste du split continue.
    private static func detach(_ ks: [Int]) {
        for k in ks where k < lastSplit.count { lastSplit[k].detached = true }
        dragging = nil
        if !canRestore() {
            endSplit()
            if Prefs.shared.showToast { Toast.show(tr("Split ended", "Split terminé"), symbol: "rectangle.split.2x1", color: .systemBlue) }
        } else if Prefs.shared.showToast {
            Toast.show(ks.count > 1 ? tr("Windows detached", "Fenêtres détachées") : tr("Window detached", "Fenêtre détachée"),
                       symbol: "rectangle.portrait.and.arrow.right", color: .systemOrange)
        }
        onChange()
    }

    /// Positionnement rapide : place la fenêtre `el` dans l'emplacement `slot` du split.
    /// - déjà dans le split (détachée, ou à une autre place) : elle reprend sa place / échange avec celle de `slot` ;
    /// - nouvelle fenêtre : elle prend l'emplacement ; la fenêtre qui l'occupait prend sa place à elle
    ///   (et reviendra à sa position d'origine au « remettre comme avant »).
    /// Positionnement rapide : place la fenêtre `el` dans l'emplacement `slot` du split.
    /// - deux fenêtres déjà placées dans le split : elles échangent leurs places ;
    /// - sinon (fenêtre détachée ou hors du split) : elle prend l'emplacement, et la fenêtre qui l'occupait
    ///   sort du split sans bouger, en arrière-plan derrière la nouvelle
    ///   (elle reviendra à sa position d'origine au « remettre comme avant »).
    static func dock(_ el: AXUIElement, pid: pid_t, into slot: Int) {
        // Fenêtre encore en plein écran sur un autre bureau : elle en sort d'abord, puis elle est placée.
        guard inFullScreen(el) else { dockNow(el, pid: pid, into: slot); return }
        exitFullScreenThen(el) {
            if isFullScreen(el) {   // macOS a refusé de la sortir du plein écran
                NSSound.beep()
                Toast.show(tr("Could not leave full screen", "Sortie du plein écran impossible"), symbol: "exclamationmark.circle.fill", color: .systemOrange)
                return
            }
            // (Une fenêtre simplement grande comme l'écran, sans être en plein écran, est placée normalement.)
            dockNow(el, pid: pid, into: slot)
            SwapOverlay.shared.refreshIfVisible()
        }
    }

    private static func dockNow(_ el: AXUIElement, pid: pid_t, into slot: Int) {
        var current = aliveSplit()
        guard slot < current.count else { return }
        let occupant = current[slot]
        if let j = current.firstIndex(where: { CFEqual($0.element, el) }) {
            let wasPlaced = !current[j].detached
            current[j].detached = false
            if j != slot {
                current.swapAt(j, slot)
                if wasPlaced || occupant.detached {
                    // Échange entre deux fenêtres du split (ou vers un emplacement libre) : l'ordre est retenu.
                    if current.count == Prefs.shared.count {
                        var slots = Prefs.shared.slots
                        slots.swapAt(j, slot)
                        Prefs.shared.slots = slots
                    }
                } else {
                    // Fenêtre détachée posée sur une fenêtre placée : pas d'échange.
                    // L'ancienne reste où elle est (derrière) ; son ancien emplacement à elle reste libre.
                    current[j].detached = true
                    if !swappedOut.contains(where: { CFEqual($0.element, occupant.element) }) { swappedOut.append(occupant) }
                }
            }
        } else {
            let here = frame(of: el) ?? CGRect(x: 120, y: 120, width: 900, height: 700)
            current[slot] = Placed(element: el, pid: pid, original: here, applied: .zero)
            // L'ancienne ne bouge pas : elle reste derrière la nouvelle, hors du split.
            if !occupant.detached { swappedOut.append(occupant) }
        }
        lastSplit = arrange(current, raise: false)
        // La fenêtre placée passe au premier plan (devant celle qu'elle remplace).
        AXUIElementPerformAction(el, kAXRaiseAction as CFString)
        NSRunningApplication(processIdentifier: pid)?.activate(options: [])
        onChange()
    }

    /// Positionnement rapide : changement de disposition sans fenêtre « Ajouter / Retirer ».
    /// - plus d'emplacements : les nouveaux reçoivent les fenêtres les plus récentes à l'écran (hors split) ;
    /// - moins d'emplacements : on retire d'abord les emplacements libres, puis les derniers ;
    ///   les fenêtres retirées restent où elles sont, en arrière-plan.
    static func changeLayoutQuick() {
        guard canRestore() else { return }
        var current = aliveSplit()
        let p = Prefs.shared
        let target = p.count
        if target > current.count {
            let candidates = orderedWindows().filter { w in !current.contains { CFEqual($0.element, w.element) } }
            for w in candidates.prefix(target - current.count) {
                current.append(Placed(element: w.element, pid: w.pid, original: frame(of: w.element) ?? w.cgBounds, applied: .zero))
            }
            // Pas assez de fenêtres à l'écran : les cases en trop restent vides (libres, en pointillés orange).
            while current.count < target { current.append(Placed.emptySlot()) }
        } else if target < current.count {
            var drop = current.count - target
            // 1) les emplacements libres (fenêtres détachées), en partant de la fin
            for k in stride(from: current.count - 1, through: 0, by: -1) where drop > 0 && current[k].detached {
                current.remove(at: k)
                drop -= 1
            }
            // 2) puis les derniers emplacements : ces fenêtres retournent à leur position d'origine
            while drop > 0, let last = current.popLast() {
                if !last.detached { setFrame(last.element, last.original, pid: last.pid) }
                drop -= 1
            }
        }
        guard !current.isEmpty else { return }
        lastSplit = arrange(current, raise: false)
        bringSplitToFront()
        onChange()
    }

    /// Met toutes les fenêtres placées du split au premier plan, la n°1 tout devant
    /// (même si elles viennent d'apps différentes), sans toucher aux fenêtres détachées.
    static func bringSplitToFront() {
        let docked = lastSplit.filter { !$0.detached && frame(of: $0.element) != nil }
        for p in docked.reversed() {
            AXUIElementPerformAction(p.element, kAXRaiseAction as CFString)
            NSRunningApplication(processIdentifier: p.pid)?.activate(options: [])
        }
    }

    static func restore() {
        dragging = nil
        if lastSplit.contains(where: { !$0.detached }) {
            remembered = lastSplit.map { p -> (pid: pid_t, wid: CGWindowID)? in
                guard !p.detached, let wid = windowID(p.element) else { return nil }
                return (pid: p.pid, wid: wid)
            }
        }
        for p in lastSplit where !p.detached { setFrame(p.element, p.original, pid: p.pid) }
        for el in reMinimize { setMinimized(el, true) }
        reMinimize = []
        for o in swappedOut where frame(of: o.element) != nil {
            setMinimized(o.element, false)
            setFrame(o.element, o.original, pid: o.pid)
        }
        swappedOut = []
        if let first = lastSplit.first(where: { !$0.detached }) {
            AXUIElementPerformAction(first.element, kAXRaiseAction as CFString)
            NSRunningApplication(processIdentifier: first.pid)?.activate(options: [])
        }
        lastSplit = []
        generation += 1
        if stageManagerWasOn {
            stageManagerWasOn = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { StageManager.set(true) }
        }
        if let fs = fullScreenWindow {
            fullScreenWindow = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { setFullScreen(fs, true) }
        }
    }

    @discardableResult
    static func split() -> Bool {
        let p = Prefs.shared
        let count = p.count
        let slots = p.slots
        var pool = orderedWindows()

        var assigned = [WinRef?](repeating: nil, count: count)
        let choices = slots.map { SlotChoice($0) }
        // 1) Positions réservées à une fenêtre précise (ex. : la fenêtre Firefox de la webcam).
        for i in 0..<count {
            guard let wid = choices[i].windowID else { continue }
            if let idx = pool.firstIndex(where: { $0.wid == wid && $0.bundleID == choices[i].app }) {
                assigned[i] = pool.remove(at: idx)
            }
        }
        // 2) Positions réservées à une app (ou fenêtre précise introuvable) : sa fenêtre la plus récente.
        for i in 0..<count where assigned[i] == nil && !choices[i].app.isEmpty {
            if let idx = pool.firstIndex(where: { $0.bundleID == choices[i].app }) {
                assigned[i] = pool.remove(at: idx)
            }
        }
        // 3) Positions automatiques : d'abord les fenêtres du split précédent, à la même place.
        for i in 0..<min(count, remembered.count) where assigned[i] == nil && choices[i].app.isEmpty {
            guard let r = remembered[i] else { continue }
            if let idx = pool.firstIndex(where: { $0.pid == r.pid && $0.wid == r.wid }) {
                assigned[i] = pool.remove(at: idx)
            }
        }
        // 4) Le reste : les fenêtres de la plus récente à la plus ancienne.
        for i in 0..<count where assigned[i] == nil {
            if !pool.isEmpty { assigned[i] = pool.removeFirst() }
        }

        let chosen = assigned.compactMap { $0 }

        // Toujours la disposition choisie (template compris), même avec moins de fenêtres que de zones :
        // les zones sans fenêtre restent vides (orange), à remplir par le positionnement rapide.
        // Aucune fenêtre à l'écran (tout est réduit dans le Dock…) : toutes les zones sont vides.
        let screen = chosen.first.map { screenFor($0.cgBounds) } ?? NSScreen.main ?? NSScreen.screens[0]
        let rects = layoutRects(n: count, in: availableFrame(screen), gap: CGFloat(p.gap), prefs: p)
        var placed: [Placed] = []
        var targets: [(el: AXUIElement, pid: pid_t, rect: CGRect)] = []
        for i in 0..<count {
            guard let w = assigned[i], i < rects.count else {
                placed.append(Placed.emptySlot())
                continue
            }
            let original = frame(of: w.element) ?? w.cgBounds
            let target = toAX(rects[i])
            setFrame(w.element, target, pid: w.pid)
            let applied = frame(of: w.element) ?? target
            placed.append(Placed(element: w.element, pid: w.pid, original: original, applied: applied))
            targets.append((el: w.element, pid: w.pid, rect: target))
        }

        lastSplit = placed
        splitDisplay = Spaces.displayID(screen)
        lastArrange = Date()
        dragging = nil
        swappedOut = []
        // Les fenêtres sorties du Dock pour ce split y retourneront au « remettre comme avant » ;
        // celles qui n'ont finalement pas trouvé de place y retournent tout de suite.
        reMinimize = revived.filter { el in placed.contains { !$0.empty && CFEqual($0.element, el) } }
        for el in revived where !reMinimize.contains(where: { CFEqual($0, el) }) { setMinimized(el, true) }
        revived = []
        // Toutes les fenêtres du split au premier plan, même celles d'autres apps, la n°1 tout devant.
        bringSplitToFront()
        generation += 1
        settle(targets)
        return true
    }

    /// Replace des fenêtres déjà splittées selon la disposition actuelle (sans perdre leur position d'origine).
    /// Fenêtres du split encore ouvertes (on oublie celles fermées entre-temps).
    static func aliveSplit() -> [Placed] {
        let alive = lastSplit.filter { $0.empty || frame(of: $0.element) != nil }
        if alive.count != lastSplit.count { lastSplit = alive }
        return alive
    }

    /// Échange instantané : la fenêtre de l'emplacement `a` va en `b`, et celle de `b` va en `a`.
    static func swapPositions(_ a: Int, _ b: Int) {
        var current = aliveSplit()
        guard a != b, a < current.count, b < current.count else { return }
        current.swapAt(a, b)
        // Les réglages « Ordre des fenêtres » suivent, pour que le prochain split garde ce nouvel ordre.
        if current.count == Prefs.shared.count {
            var slots = Prefs.shared.slots
            slots.swapAt(a, b)
            Prefs.shared.slots = slots
        }
        lastSplit = arrange(current, raise: false)
        onChange()
    }

    static func arrange(_ items: [Placed], raise: Bool = true) -> [Placed] {
        guard let first = items.first(where: { !$0.detached }) ?? items.first else { return [] }
        let screen = screenFor(frame(of: first.element) ?? first.original)
        let rects = layoutRects(n: items.count, in: availableFrame(screen), gap: CGFloat(Prefs.shared.gap), prefs: Prefs.shared)
        var out: [Placed] = []
        var targets: [(el: AXUIElement, pid: pid_t, rect: CGRect)] = []
        for (p, r) in zip(items, rects) {
            guard !p.detached else { out.append(p); continue }   // emplacement libre : on n'y touche pas
            let target = toAX(r)
            setFrame(p.element, target, pid: p.pid)
            var c = p
            c.applied = frame(of: p.element) ?? target
            out.append(c)
            targets.append((el: p.element, pid: p.pid, rect: target))
        }
        generation += 1
        lastArrange = Date()
        settle(targets)
        if raise {
            // Chaque app est activée à son tour (de la dernière à la n°1) : un simple « raise » laisserait
            // les fenêtres des autres apps derrière l'app au premier plan.
            let docked = out.filter { !$0.detached }
            for p in docked.reversed() {
                AXUIElementPerformAction(p.element, kAXRaiseAction as CFString)
                NSRunningApplication(processIdentifier: p.pid)?.activate(options: [])
            }
        }
        return out
    }

    static func windowTitle(_ el: AXUIElement) -> String {
        var v: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXTitleAttribute as CFString, &v) == .success,
           let t = v as? String, !t.isEmpty { return t }
        return tr("Untitled window", "Fenêtre sans titre")
    }

    static func pickerItem(_ el: AXUIElement, pid: pid_t, badge: String?) -> PickerItem {
        let app = NSRunningApplication(processIdentifier: pid)
        return PickerItem(icon: app?.icon, app: app?.localizedName ?? "App", title: windowTitle(el), badge: badge)
    }

    /// Appelé quand on change de disposition pendant qu'un split est en place.
    static func changeLayout(revert: @escaping () -> Void) {
        let current = lastSplit.filter { frame(of: $0.element) != nil }
        let target = Prefs.shared.count
        let toast = Prefs.shared.showToast

        if target == current.count {
            lastSplit = arrange(current)
            if toast { Toast.show(tr("Layout updated", "Disposition mise à jour"), symbol: "checkmark.circle.fill", color: .systemGreen) }
            onChange()
            return
        }

        if target > current.count {
            let candidates = orderedWindows().filter { w in !current.contains { CFEqual($0.element, w.element) } }
            guard !candidates.isEmpty else {
                NSSound.beep()
                Toast.show(tr("No other open window", "Aucune autre fenêtre ouverte"), symbol: "exclamationmark.circle.fill", color: .systemOrange)
                revert()
                return
            }
            let need = min(target - current.count, candidates.count)
            let items = candidates.map { pickerItem($0.element, pid: $0.pid, badge: nil) }
            WindowPicker.present(mode: .add, required: need, items: items, preselected: Array(0..<need)) { picked in
                guard let picked = picked else { revert(); return }
                var all = current
                for i in picked {
                    let w = candidates[i]
                    all.append(Placed(element: w.element, pid: w.pid, original: frame(of: w.element) ?? w.cgBounds, applied: .zero))
                }
                if all.count != target { Prefs.shared.count = max(2, min(4, all.count)) }
                lastSplit = arrange(all)
                if toast { Toast.show(need > 1 ? tr("Windows added", "Fenêtres ajoutées") : tr("Window added", "Fenêtre ajoutée"), symbol: "plus.circle.fill", color: .systemGreen) }
                onChange()
            }
        } else {
            let need = current.count - target
            let items = current.enumerated().map { pickerItem($0.element.element, pid: $0.element.pid, badge: "\($0.offset + 1)") }
            let pre = Array((current.count - need)..<current.count)
            WindowPicker.present(mode: .remove, required: need, items: items, preselected: pre) { picked in
                guard let picked = picked else { revert(); return }
                let gone = Set(picked)
                for i in gone where !current[i].detached { setFrame(current[i].element, current[i].original, pid: current[i].pid) }
                let keep = current.enumerated().filter { !gone.contains($0.offset) }.map { $0.element }
                lastSplit = arrange(keep)
                if toast { Toast.show(need > 1 ? tr("Windows removed", "Fenêtres retirées") : tr("Window removed", "Fenêtre retirée"), symbol: "minus.circle.fill", color: .systemBlue) }
                onChange()
            }
        }
    }

    static func isMinimized(_ el: AXUIElement) -> Bool {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, kAXMinimizedAttribute as CFString, &v) == .success
            && (v as? NSNumber)?.boolValue == true
    }

    static func setMinimized(_ el: AXUIElement, _ on: Bool) {
        AXUIElementSetAttributeValue(el, kAXMinimizedAttribute as CFString, on ? kCFBooleanTrue : kCFBooleanFalse)
    }

    /// Avant un split : fait revenir à l'écran les fenêtres que ce split va reprendre si elles sont réduites
    /// dans le Dock ou si leur app est masquée (fenêtres du split précédent, fenêtres précises des réglages).
    /// Renvoie true s'il faut laisser à macOS le temps de les ressortir.
    static func reviveForSplit() -> Bool {
        let p = Prefs.shared
        let choices = p.slots.map { SlotChoice($0) }
        var wanted: [(pid: pid_t, wid: CGWindowID)] = []
        for i in 0..<p.count {
            if let wid = choices[i].windowID, !choices[i].app.isEmpty {
                for app in NSRunningApplication.runningApplications(withBundleIdentifier: choices[i].app) {
                    wanted.append((pid: app.processIdentifier, wid: wid))
                }
            } else if choices[i].app.isEmpty, i < remembered.count, let r = remembered[i] {
                wanted.append(r)
            }
        }
        var waited = false
        revived = []
        for w in wanted {
            guard let app = NSRunningApplication(processIdentifier: w.pid),
                  let el = standardWindows(pid: w.pid).first(where: { windowID($0) == w.wid }) else { continue }
            if app.isHidden { app.unhide(); waited = true }
            if isMinimized(el) {
                setMinimized(el, false)
                revived.append(el)
                waited = true
            }
        }
        return waited
    }

    /// Toutes les vraies fenêtres d'une app, y compris celles réduites dans le Dock.
    static func standardWindows(pid: pid_t) -> [AXUIElement] {
        let axApp = AXUIElementCreateApplication(pid)
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &v) == .success,
              let wins = v as? [AXUIElement] else { return [] }
        return wins.filter { el in
            var sub: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &sub) == .success,
                  let s = sub as? String else { return false }
            return s == kAXStandardWindowSubrole
        }
    }

    /// Apps qui ont une vraie fenêtre que macOS connaît mais qui n'est pas à l'écran (réduite dans le Dock…).
    /// Une seule lecture de la liste des fenêtres pour toutes les apps.
    static func pidsWithHiddenWindows() -> Set<pid_t> {
        guard let info = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        // Une fenêtre en plein écran sur un autre bureau a exactement la taille d'un écran : on l'ignore.
        let screenSizes = NSScreen.screens.map { $0.frame.size }
        var out = Set<pid_t>()
        for w in info {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowIsOnscreen as String] as? Bool) != true,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            let width = b["Width"] ?? 0, height = b["Height"] ?? 0
            guard width >= 120, height >= 90 else { continue }
            if screenSizes.contains(where: { abs($0.width - width) < 2 && abs($0.height - height) < 2 }) { continue }
            out.insert(pid)
        }
        return out
    }

    /// Fait ressortir la fenêtre réduite d'une app (comme un clic sur son icône dans le Dock),
    /// attend qu'elle soit à l'écran, puis la place dans l'emplacement `slot`. 3 s maximum.
    static func bringBack(pid: pid_t, into slot: Int, done: @escaping () -> Void) {
        guard let app = NSRunningApplication(processIdentifier: pid) else { done(); return }
        if app.isHidden { app.unhide() }
        if let url = app.bundleURL {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true   // « rouvrir » l'app : macOS ressort sa fenêtre réduite
            NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, _ in }
        } else {
            app.activate(options: [.activateAllWindows])
        }
        func attempt(_ n: Int) {
            if let w = orderedWindows().first(where: { $0.pid == pid }), !isMinimized(w.element) {
                // Petite pause : la fin de l'animation de sortie du Dock.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    dock(w.element, pid: pid, into: slot)
                    done()
                }
                return
            }
            // La fenêtre est devenue visible pour l'Accessibilité mais reste réduite : on la sort nous-mêmes.
            if let el = standardWindows(pid: pid).first(where: { isMinimized($0) }) { setMinimized(el, false) }
            guard n < 30 else {
                NSSound.beep()
                Toast.show(tr("Window not found", "Fenêtre introuvable"), symbol: "exclamationmark.circle.fill", color: .systemOrange)
                done()
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { attempt(n + 1) }
        }
        attempt(0)
    }

    static func bundleID(_ pid: pid_t) -> String? { NSRunningApplication(processIdentifier: pid)?.bundleIdentifier }
    static func appLabel(_ pid: pid_t) -> String { NSRunningApplication(processIdentifier: pid)?.localizedName ?? "App" }

    /// Identifiant système d'une fenêtre (stable tant qu'elle reste ouverte).
    static func windowID(_ el: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(el, &id) == .success && id != 0 ? id : nil
    }

    /// Toutes les vraies fenêtres d'une app (toutes ses instances), avec leur identifiant.
    static func appWindows(_ appID: String) -> [(pid: pid_t, element: AXUIElement, id: CGWindowID)] {
        var out: [(pid: pid_t, element: AXUIElement, id: CGWindowID)] = []
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: appID) {
            for el in standardWindows(pid: app.processIdentifier) {
                if let id = windowID(el) { out.append((pid: app.processIdentifier, element: el, id: id)) }
            }
        }
        return out
    }

    static func findWindow(app appID: String, id: CGWindowID) -> (pid: pid_t, element: AXUIElement, id: CGWindowID)? {
        appWindows(appID).first { $0.id == id }
    }

    /// Pendant un split : met la fenêtre choisie (une app, ou une fenêtre précise d'une app) à la position `index`.
    /// L'ancienne fenêtre est réduite dans le Dock (elle revient au « remettre comme avant »).
    static func replaceSlot(_ index: Int, with slotID: String, attempt: Int = 0) {
        guard !lastSplit.isEmpty else { return }
        var current = aliveSplit()
        guard index < current.count else { return }
        let toast = Prefs.shared.showToast
        let choice = SlotChoice(slotID)
        let appID = choice.app
        // Fenêtre précise demandée (si elle est encore ouverte ; sinon : la plus récente de l'app).
        let wanted = choice.windowID.flatMap { findWindow(app: appID, id: $0) }
        func matches(_ p: Placed) -> Bool {
            if let w = wanted { return CFEqual(p.element, w.element) }
            return bundleID(p.pid) == appID
        }

        // Déjà à cette place : rien à faire (sauf la réattacher si elle était détachée).
        if matches(current[index]) {
            if current[index].detached {
                current[index].detached = false
                lastSplit = arrange(current)
                onChange()
            }
            return
        }

        // Déjà dans le split à une autre place : on échange les deux.
        if let j = current.firstIndex(where: matches) {
            current[j].detached = false
            current.swapAt(index, j)
            lastSplit = arrange(current)
            if toast { Toast.show(tr("Windows swapped", "Fenêtres échangées"), symbol: "arrow.left.arrow.right.circle.fill", color: .systemBlue) }
            onChange()
            return
        }

        func retry() {
            if attempt < 15 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { replaceSlot(index, with: slotID, attempt: attempt + 1) }
            } else {
                NSSound.beep()
                Toast.show(tr("No window found", "Aucune fenêtre trouvée"), symbol: "exclamationmark.circle.fill", color: .systemOrange)
            }
        }
        func openApp() {
            guard attempt == 0, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appID) else { return }
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = false
            NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, _ in }
        }

        // App fermée : on la lance, puis on attend sa fenêtre.
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: appID).first else {
            openApp()
            retry()
            return
        }
        // La fenêtre précise demandée, sinon sa fenêtre la plus récente à l'écran, sinon une fenêtre réduite.
        var newPid = app.processIdentifier
        var newEl: AXUIElement?
        if let w = wanted {
            newEl = w.element
            newPid = w.pid
        } else {
            newEl = orderedWindows().first(where: { $0.pid == app.processIdentifier })?.element
            if newEl == nil { newEl = standardWindows(pid: app.processIdentifier).first }
        }
        guard let el = newEl else {
            openApp()   // app ouverte sans fenêtre : la « rouvrir » en crée une
            retry()
            return
        }
        if inFullScreen(el) {
            exitFullScreenThen(el) { replaceSlot(index, with: slotID, attempt: attempt + 1) }
            return
        }

        // Si cette fenêtre avait été sortie du split plus tôt, on garde sa vraie position d'origine.
        var original = frame(of: el) ?? CGRect(x: 120, y: 120, width: 900, height: 700)
        if let k = swappedOut.firstIndex(where: { CFEqual($0.element, el) }) {
            original = swappedOut[k].original
            swappedOut.remove(at: k)
        } else if isMinimized(el) {
            reMinimize.append(el)
        }
        if isMinimized(el) { setMinimized(el, false) }

        let old = current[index]
        current[index] = Placed(element: el, pid: newPid, original: original, applied: .zero)
        // L'ancienne reprend sa taille d'origine, puis part dans le Dock (sauf si elle était détachée : elle reste où tu l'as mise).
        if !old.detached {
            setFrame(old.element, old.original, pid: old.pid)
            setMinimized(old.element, true)
            if !reMinimize.contains(where: { CFEqual($0, old.element) }) {
                swappedOut.append(old)
            } else {
                reMinimize.removeAll { CFEqual($0, old.element) }   // elle était déjà réduite au départ : elle y reste
            }
        }

        lastSplit = arrange(current)
        if toast {
            // Deux fenêtres de la même app : on affiche le titre de la fenêtre plutôt que « Firefox remplace Firefox ».
            let sameApp = bundleID(newPid) == bundleID(old.pid)
            let newLabel = sameApp ? tr("“", "« ") + shortTitle(windowTitle(el), max: 30) + tr("”", " »") : appLabel(newPid)
            let oldLabel = sameApp ? tr("the other window", "l'autre fenêtre") : appLabel(old.pid)
            Toast.show(tr("\(newLabel) replaces \(oldLabel)", "\(newLabel) remplace \(oldLabel)"),
                       symbol: "arrow.triangle.2.circlepath.circle.fill", color: .systemGreen)
        }
        onChange()
    }

    /// Fenêtres visibles sur le bureau actuel, de la plus récente (au premier plan) à la plus ancienne.
    static func orderedWindows() -> [WinRef] {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return [] }
        let myPID = ProcessInfo.processInfo.processIdentifier
        var axCache: [pid_t: [CGWindowID: AXUIElement]] = [:]
        var result: [WinRef] = []

        for w in info {
            guard let layer = w[kCGWindowLayer as String] as? Int, layer == 0,
                  let pidInt = w[kCGWindowOwnerPID as String] as? Int,
                  let widInt = w[kCGWindowNumber as String] as? Int,
                  let bd = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bd as CFDictionary)
            else { continue }
            let pid = pid_t(pidInt)
            let wid = CGWindowID(widInt)
            if pid == myPID { continue }
            if (w[kCGWindowAlpha as String] as? Double ?? 1) <= 0 { continue }
            if rect.width < 120 || rect.height < 80 { continue }
            guard let app = NSRunningApplication(processIdentifier: pid),
                  app.activationPolicy == .regular else { continue }

            if axCache[pid] == nil {
                var map: [CGWindowID: AXUIElement] = [:]
                let axApp = AXUIElementCreateApplication(pid)
                var value: CFTypeRef?
                if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
                   let wins = value as? [AXUIElement] {
                    for el in wins {
                        var id: CGWindowID = 0
                        if _AXUIElementGetWindow(el, &id) == .success { map[id] = el }
                    }
                }
                axCache[pid] = map
            }
            guard let el = axCache[pid]?[wid] else { continue }

            // Uniquement les vraies fenêtres (pas les panneaux, popovers, dialogues).
            var sub: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &sub) == .success,
               let subrole = sub as? String, subrole != kAXStandardWindowSubrole { continue }

            result.append(WinRef(pid: pid, element: el, bundleID: app.bundleIdentifier, cgBounds: rect, wid: wid))
        }
        return result
    }

    static func ensureTrusted() -> Bool {
        if AXIsProcessTrusted() { return true }
        Front.show()
        let a = NSAlert()
        a.messageText = tr("Split needs the “Accessibility” permission", "Split a besoin de l'autorisation « Accessibilité »")
        a.informativeText = tr("It lets Split move and resize your windows. Turn Split on in System Settings › Privacy & Security › Accessibility, then try again.", "C'est ce qui lui permet de déplacer et redimensionner tes fenêtres. Active Split dans Réglages Système › Confidentialité et sécurité › Accessibilité, puis réessaie.")
        a.addButton(withTitle: tr("Open Settings", "Ouvrir les réglages"))
        a.addButton(withTitle: tr("Cancel", "Annuler"))
        let answer = a.runModal()
        Front.hide()
        if answer == .alertFirstButtonReturn { openAccessibilitySettings() }
        return false
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // Coordonnées : Accessibilité = origine en haut à gauche ; Cocoa = en bas à gauche.
    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    static func toAX(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    static func screenFor(_ cg: CGRect) -> NSScreen {
        let center = CGPoint(x: cg.midX, y: primaryHeight - cg.midY)
        return NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main ?? NSScreen.screens[0]
    }

    // MARK: Dock

    /// Infos sur le Dock, relues au plus une fois par seconde (le réglage peut changer à tout moment).
    private static var dockCache: (at: Date, autohide: Bool, side: String, frame: CGRect?)?

    /// Réglages du Dock lus en direct : masquage automatique et côté de l'écran.
    private static func dockPrefs() -> (autohide: Bool, side: String) {
        let domain = "com.apple.dock" as CFString
        CFPreferencesAppSynchronize(domain)
        let autohide = (CFPreferencesCopyAppValue("autohide" as CFString, domain) as? Bool) ?? false
        let side = (CFPreferencesCopyAppValue("orientation" as CFString, domain) as? String) ?? "bottom"
        return (autohide, side)
    }

    private static func dockInfo() -> (autohide: Bool, side: String, frame: CGRect?) {
        if let c = dockCache, Date().timeIntervalSince(c.at) < 1 { return (c.autohide, c.side, c.frame) }
        let (autohide, side) = dockPrefs()
        let f = autohide ? nil : dockFrame()
        dockCache = (Date(), autohide, side, f)
        return (autohide, side, f)
    }

    private static var dockWatchTimer: Timer?
    private static var lastDockPrefs: (autohide: Bool, side: String)?

    /// Quand on active / désactive le masquage du Dock (ou qu'on le déplace), le split en cours est replacé aussitôt.
    static func startDockWatcher() {
        guard dockWatchTimer == nil else { return }
        lastDockPrefs = dockPrefs()
        let t = Timer(timeInterval: 0.5, repeats: true) { _ in
            let now = dockPrefs()
            if let last = lastDockPrefs, last.autohide == now.autohide, last.side == now.side { return }
            lastDockPrefs = now
            dockChanged()
        }
        RunLoop.main.add(t, forMode: .common)
        dockWatchTimer = t
        // macOS prévient aussi quand l'espace utilisable de l'écran change (taille du Dock, écrans…).
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { _ in dockChanged() }
    }

    private static func dockChanged() {
        dockCache = nil
        // Le Dock s'anime en apparaissant / disparaissant : on attend qu'il soit en place avant de mesurer.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            dockCache = nil
            guard canRestore() else { return }
            relayout()
        }
    }

    /// Cadre de la barre du Dock (coordonnées Cocoa), lu via l'Accessibilité.
    private static func dockFrame() -> CGRect? {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
        let axDock = AXUIElementCreateApplication(dock.processIdentifier)
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axDock, kAXChildrenAttribute as CFString, &v) == .success,
              let children = v as? [AXUIElement] else { return nil }
        for c in children {
            var role: CFTypeRef?
            guard AXUIElementCopyAttributeValue(c, kAXRoleAttribute as CFString, &role) == .success,
                  (role as? String) == (kAXListRole as String),
                  let r = frame(of: c), r.width > 0, r.height > 0 else { continue }
            return CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
        }
        return nil
    }

    /// Espace réellement disponible pour les fenêtres sur cet écran (coordonnées Cocoa) :
    /// sous la barre des menus, et au-dessus du Dock s'il est toujours affiché.
    /// Dock en masquage automatique = il ne prend pas de place : les fenêtres vont jusqu'au bord de l'écran.
    static func availableFrame(_ screen: NSScreen) -> CGRect {
        let full = screen.frame
        var f = screen.visibleFrame
        let dock = dockInfo()
        if dock.autohide {
            // macOS garde quelques pixels pour faire réapparaître le Dock : on les récupère.
            switch dock.side {
            case "left": f = CGRect(x: full.minX, y: f.minY, width: f.maxX - full.minX, height: f.height)
            case "right": f = CGRect(x: f.minX, y: f.minY, width: full.maxX - f.minX, height: f.height)
            default: f = CGRect(x: f.minX, y: full.minY, width: f.width, height: f.maxY - full.minY)
            }
            return f
        }
        // Dock toujours affiché : on retire sa place réelle s'il est sur cet écran
        // (en plus de ce que macOS réserve déjà, au cas où ce serait insuffisant).
        guard let d = dock.frame, full.intersects(d) else { return f }
        switch dock.side {
        case "left":
            let x = max(f.minX, d.maxX)
            f = CGRect(x: x, y: f.minY, width: f.maxX - x, height: f.height)
        case "right":
            f = CGRect(x: f.minX, y: f.minY, width: min(f.maxX, d.minX) - f.minX, height: f.height)
        default:
            let y = max(f.minY, d.maxY)
            f = CGRect(x: f.minX, y: y, width: f.width, height: f.maxY - y)
        }
        return f
    }

    /// Type de disposition pour `n` fenêtres : "2c", "2r", "3c", "3m", "4g".
    static func kind(_ n: Int, _ p: Prefs) -> String {
        switch n {
        case 2: return p.layout2 == .rows ? "2r" : "2c"
        case 3: return p.layout3 == .columns ? "3c" : "3m"
        case 4: return "4g"
        default: return "1"
        }
    }

    /// Emplacements en proportions (origine en haut à gauche).
    static func normRects(_ kind: String, _ a: Double, _ b: Double) -> [CGRect] {
        let a = CGFloat(a), b = CGFloat(b)
        switch kind {
        case "2c": return [CGRect(x: 0, y: 0, width: a, height: 1), CGRect(x: a, y: 0, width: 1 - a, height: 1)]
        case "2r": return [CGRect(x: 0, y: 0, width: 1, height: a), CGRect(x: 0, y: a, width: 1, height: 1 - a)]
        case "3c": return [CGRect(x: 0, y: 0, width: a, height: 1), CGRect(x: a, y: 0, width: b, height: 1),
                           CGRect(x: a + b, y: 0, width: 1 - a - b, height: 1)]
        case "3m": return [CGRect(x: 0, y: 0, width: a, height: 1), CGRect(x: a, y: 0, width: 1 - a, height: b),
                           CGRect(x: a, y: b, width: 1 - a, height: 1 - b)]
        case "4g": return [CGRect(x: 0, y: 0, width: a, height: b), CGRect(x: a, y: 0, width: 1 - a, height: b),
                           CGRect(x: 0, y: b, width: a, height: 1 - b), CGRect(x: a, y: b, width: 1 - a, height: 1 - b)]
        default: return [CGRect(x: 0, y: 0, width: 1, height: 1)]
        }
    }

    /// Part de l'écran de chaque fenêtre (entre 0 et 1).
    static func shares(kind: String, a: Double, b: Double) -> [Double] {
        switch kind {
        case "2c", "2r": return [a, 1 - a]
        case "3c": return [a, b, 1 - a - b]
        case "3m": return [a, (1 - a) * b, (1 - a) * (1 - b)]
        case "4g": return [a * b, (1 - a) * b, a * (1 - b), (1 - a) * (1 - b)]
        default: return [1]
        }
    }

    static func shares(_ n: Int) -> [Double] {
        let p = Prefs.shared
        let k = kind(n, p)
        let r = p.ratios(k)
        return shares(kind: k, a: r.0, b: r.1)
    }

    /// Emplacements (en proportions, origine en haut à gauche) selon la disposition et la répartition actuelles.
    static func slotRects(_ n: Int) -> [CGRect] {
        let p = Prefs.shared
        let k = kind(n, p)
        let r = p.ratios(k)
        return normRects(k, r.0, r.1)
    }

    static func sharesLabel(_ list: [Double]) -> String {
        list.map { "\(Int(($0 * 100).rounded()))" }.joined(separator: " · ") + " %"
    }

    /// Donne la part `s` de l'écran à la fenêtre `i` ; les autres se partagent le reste.
    static func setShare(_ i: Int, _ s: Double, n: Int) {
        let p = Prefs.shared
        let kd = kind(n, p)
        var (a, b) = p.ratios(kd)
        let sh = shares(kind: kd, a: a, b: b)
        guard i < sh.count else { return }
        switch kd {
        case "2c", "2r":
            a = i == 0 ? s : 1 - s
        case "3c":
            var v = sh
            let others = (0..<3).filter { $0 != i }
            let total = others.reduce(0.0) { $0 + v[$1] }
            for j in others { v[j] = total > 0 ? (1 - s) * v[j] / total : (1 - s) / 2 }
            v[i] = s
            a = v[0]
            b = v[1]
        case "3m":
            if i == 0 {
                a = s
            } else {
                let r = s / max(0.01, 1 - a)
                b = i == 1 ? r : 1 - r
            }
        case "4g":
            let left = i == 0 || i == 2, top = i <= 1
            let c = left ? a : 1 - a, r = top ? b : 1 - b
            let k = (s / max(0.0001, c * r)).squareRoot()
            a = left ? c * k : 1 - c * k
            b = top ? r * k : 1 - r * k
        default:
            return
        }
        p.setRatios(kd, a, b)
    }

    /// −/+ 1 % sur la fenêtre `i`. Renvoie false si on est déjà à la limite.
    @discardableResult
    static func stepShare(_ i: Int, _ dir: Int, n: Int) -> Bool {
        let before = shares(n)
        guard i < before.count else { return false }
        let cur = (before[i] * 100).rounded() / 100
        setShare(i, cur + Double(dir) * 0.01, n: n)
        let after = shares(n)
        guard abs(after[i] - before[i]) > 0.004 else { NSSound.beep(); return false }
        relayout()
        return true
    }

    /// Réapplique la répartition au split en cours, instantanément.
    static func relayout() {
        guard canRestore() else { return }
        lastSplit = arrange(aliveSplit(), raise: false)
        onChange()
    }

    static func layoutRects(n: Int, in f: CGRect, gap g: CGFloat, prefs: Prefs) -> [CGRect] {
        if n <= 1 { return [f.insetBy(dx: g, dy: g)] }
        let kd = kind(n, prefs)
        let (a, b) = prefs.ratios(kd)
        return normRects(kd, a, b).map { u in
            var left = f.minX + u.minX * f.width
            var right = f.minX + u.maxX * f.width
            var top = f.maxY - u.minY * f.height
            var bottom = f.maxY - u.maxY * f.height
            left += u.minX < 0.001 ? g : g / 2
            right -= u.maxX > 0.999 ? g : g / 2
            top -= u.minY < 0.001 ? g : g / 2
            bottom += u.maxY > 0.999 ? g : g / 2
            return CGRect(x: left.rounded(), y: bottom.rounded(),
                          width: (right - left).rounded(), height: (top - bottom).rounded())
        }
    }

    // MARK: Double-clic sur la barre de titre : la fenêtre se détache et passe en plein écran

    private static var titleClickMonitor: Any?
    /// Fenêtre qui vient d'être double-cliquée (le suivi du redimensionnement la laisse tranquille).
    private static var zoomPending: AXUIElement?
    /// Fenêtres détachées par un double-clic : un nouveau double-clic les remet à leur place.
    private static var zoomDetached: [AXUIElement] = []

    /// Fenêtre réellement sous le curseur (celle du dessus), via l'Accessibilité.
    private static func windowAt(_ pt: CGPoint) -> AXUIElement? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(pt.x), Float(pt.y), &hit) == .success,
              let el = hit else { return nil }
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &role)
        if (role as? String) == (kAXWindowRole as String) { return el }
        var w: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXWindowAttribute as CFString, &w) == .success,
              let win = w, CFGetTypeID(win) == AXUIElementGetTypeID() else { return nil }
        return (win as! AXUIElement)
    }

    static func startTitleDoubleClickWatcher() {
        guard titleClickMonitor == nil else { return }
        titleClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { e in
            guard e.clickCount == 2 else { return }
            titleBarDoubleClicked(at: NSEvent.mouseLocation)
        }
    }

    /// Le point cliqué (coordonnées Accessibilité) est-il sur la barre de titre / barre d'outils, et pas sur un bouton, un onglet… ?
    private static func isTitleBarHit(_ pt: CGPoint) -> Bool {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(pt.x), Float(pt.y), &hit) == .success,
              let el = hit else { return false }
        func role(_ e: AXUIElement) -> String {
            var v: CFTypeRef?
            AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &v)
            return v as? String ?? ""
        }
        let r = role(el)
        if r == kAXWindowRole as String || r == kAXToolbarRole as String { return true }
        if r == kAXStaticTextRole as String {
            // Le titre de la fenêtre lui-même (son parent direct est la fenêtre).
            var parent: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parent) == .success,
               let p = parent, CFGetTypeID(p) == AXUIElementGetTypeID() {
                return role(p as! AXUIElement) == kAXWindowRole as String
            }
        }
        return false
    }

    private static func titleBarDoubleClicked(at cocoa: NSPoint) {
        guard !busy, canRestore() else { return }
        let pt = CGPoint(x: cocoa.x, y: primaryHeight - cocoa.y)
        // Fenêtre cliquée : celle du dessus sous le curseur (sinon, à défaut, celle du split qui contient le point).
        func eligible(_ p: Placed) -> Bool { !p.detached || zoomDetached.contains { CFEqual($0, p.element) } }
        let top = windowAt(pt)
        let candidate: Placed?
        if let w = top {
            candidate = lastSplit.first { CFEqual($0.element, w) && eligible($0) }
        } else {
            candidate = lastSplit.first { p in
                guard !p.detached, let f = frame(of: p.element) else { return false }
                return f.contains(pt)
            }
        }
        // Clic dans la bande du haut de la fenêtre (barre de titre / d'outils).
        guard let it = candidate, let before = frame(of: it.element), pt.y - before.minY <= 60 else { return }

        // Réglage macOS « Double-cliquer sur la barre de titre d'une fenêtre pour… »
        let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
        if action == "None" { return }
        let onTitle = isTitleBarHit(pt)
        zoomPending = it.element

        // 2e double-clic sur une fenêtre détachée par un double-clic : elle reprend sa place dans le split.
        if it.detached {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                defer { zoomPending = nil }
                var changed = false
                if let now = frame(of: it.element) {
                    changed = abs(now.minX - before.minX) > 6 || abs(now.minY - before.minY) > 6 ||
                              abs(now.width - before.width) > 6 || abs(now.height - before.height) > 6
                }
                guard onTitle || changed, !isMinimized(it.element) else { return }
                reattach(it.element)
            }
            return
        }

        // On laisse macOS réagir, puis on regarde ce qui s'est passé.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            defer { zoomPending = nil }
            guard let idx = lastSplit.firstIndex(where: { !$0.detached && CFEqual($0.element, it.element) }) else { return }
            let minimized = isMinimized(it.element)
            var changed = false
            if let now = frame(of: it.element) {
                changed = abs(now.minX - before.minX) > 6 || abs(now.minY - before.minY) > 6 ||
                          abs(now.width - before.width) > 6 || abs(now.height - before.height) > 6
            }
            // Double-clic ailleurs (onglet, bouton, contenu…) et macOS n'a rien fait : on ne touche à rien.
            guard onTitle || changed || minimized else { return }

            detach([idx])   // son emplacement devient libre, les autres fenêtres restent en place
            guard !minimized, action != "Minimize" else { return }
            zoomDetached.append(it.element)   // un nouveau double-clic la remettra à sa place
            // Plein écran « comme macOS » : toute la place disponible (sous la barre des menus, hors Dock affiché).
            let full = toAX(availableFrame(screenFor(before)))
            setFrame(it.element, full, pid: it.pid)
            AXUIElementPerformAction(it.element, kAXRaiseAction as CFString)
        }
    }

    // MARK: Suivre le redimensionnement à la souris

    static var lastArrange = Date.distantPast
    static var dragging: Int?
    private static var stableTicks = 0
    private static var resizeTimer: Timer?

    static func startResizeWatcher() {
        guard resizeTimer == nil else { return }
        let t = Timer(timeInterval: 0.12, repeats: true) { _ in pollResize() }
        RunLoop.main.add(t, forMode: .common)
        resizeTimer = t
    }

    private static func pollResize() {
        guard !busy, !lastSplit.isEmpty else { dragging = nil; return }
        // Toutes les fenêtres placées ont été fermées : le split est terminé (l'icône se met à jour).
        if !canRestore() {
            endSplit()
            onChange()
            return
        }
        // Juste après un placement, certaines apps se recalent toutes seules : on ne confond pas ça avec l'utilisateur.
        if dragging == nil && Date().timeIntervalSince(lastArrange) < 1.4 { return }
        if dragging == nil, NSEvent.pressedMouseButtons == 0, let back = returnedWindow() {
            reattach(back)
            return
        }
        let follow = Prefs.shared.followResize && lastSplit.count >= 2
        var changed: (Int, CGRect)?
        var moved: [Int] = []
        var maximized: [Int] = []
        for (k, it) in lastSplit.enumerated() where !it.detached {
            if let z = zoomPending, CFEqual(z, it.element) { continue }   // double-clic en cours : géré à part
            guard let cur = frame(of: it.element) else { continue }
            // Réduite dans le Dock (bouton jaune) : elle quitte le split, les autres ne bougent pas.
            if dragging == nil && isMinimized(it.element) {
                moved.append(k)
                continue
            }
            let sized = abs(cur.width - it.applied.width) > 6 || abs(cur.height - it.applied.height) > 6
            let shifted = abs(cur.minX - it.applied.minX) > 12 || abs(cur.minY - it.applied.minY) > 12
            // Bouton vert (plein écran) ou agrandie pour remplir l'écran : ce n'est pas un redimensionnement à suivre.
            if (sized || shifted) && looksMaximized(it.element, cur) {
                maximized.append(k)
                continue
            }
            if sized && follow && changed == nil && (dragging == nil || dragging == k) {
                changed = (k, cur)
            } else if dragging == nil && (sized || shifted) {
                moved.append(k)   // déplacée (ou redimensionnée sans « suivre ») : elle n'est plus à sa place
            }
        }
        if !maximized.isEmpty {
            // Si l'animation du plein écran avait déjà fait bouger les autres fenêtres, on annule :
            // la répartition revient à ce qu'elle était avant.
            let undo = dragStartRatios
            dragStartRatios = nil
            dragging = nil
            detach(maximized)
            if let u = undo, canRestore() {
                Prefs.shared.setRatios(u.kind, u.a, u.b)
                lastSplit = arrange(aliveSplit(), raise: false)
                onChange()
            }
            return
        }
        if let c = changed {
            // Début d'un redimensionnement : on note la répartition, au cas où ce serait en fait un plein écran.
            if dragging == nil {
                let p = Prefs.shared
                let kd = kind(lastSplit.count, p)
                let r = p.ratios(kd)
                dragStartRatios = (kd, r.0, r.1)
            }
            if followResize(c.0, c.1) {
                dragging = c.0
                stableTicks = 0
                return
            }
            if dragging == nil { moved.append(c.0) }   // déplacée ET redimensionnée : détachée
        }
        if !moved.isEmpty {
            detach(moved)
            return
        }
        guard let k = dragging else { return }
        stableTicks += 1
        if stableTicks >= 3 {
            dragging = nil
            finishResize(k)
        }
    }

    /// Répartition au début du redimensionnement en cours (pour l'annuler si c'était un plein écran).
    private static var dragStartRatios: (kind: String, a: Double, b: Double)?

    /// Fenêtre en plein écran (bouton vert, sur son propre bureau) ?
    static func isFullScreen(_ el: AXUIElement) -> Bool {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, "AXFullScreen" as CFString, &v) == .success
            && (v as? NSNumber)?.boolValue == true
    }

    /// Plein écran, même pour les apps qui ne le signalent pas : la fenêtre a exactement la taille
    /// d'un écran, barre des menus comprise (une fenêtre agrandie normalement s'arrête sous la barre des menus).
    static func inFullScreen(_ el: AXUIElement) -> Bool {
        if isFullScreen(el) { return true }
        guard let f = frame(of: el),
              NSScreen.screens.contains(where: { abs($0.frame.width - f.width) < 2 && abs($0.frame.height - f.height) < 2 })
        else { return false }
        // Grande comme l'écran ET pas sur le bureau actuel : c'est une fenêtre en plein écran sur son propre bureau.
        // (Sur le bureau actuel, c'est juste une très grande fenêtre.)
        return !orderedWindows().contains { CFEqual($0.element, el) }
    }

    /// Fenêtre en plein écran : on la fait d'abord sortir du plein écran (elle revient sur le bureau),
    /// on attend la fin de l'animation, puis `then`. Sinon `then` tout de suite. 3 s maximum.
    static func exitFullScreenThen(_ el: AXUIElement, _ then: @escaping () -> Void) {
        guard inFullScreen(el) else { then(); return }
        setFullScreen(el, false)
        func check(_ n: Int) {
            let back = !inFullScreen(el) && orderedWindows().contains { CFEqual($0.element, el) }
            if back || n >= 30 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: then)   // fin de l'animation
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { check(n + 1) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { check(0) }
    }

    /// Fenêtre passée en plein écran, ou agrandie pour remplir tout l'écran (bouton vert « Remplir », ⌥ + bouton vert…).
    static func looksMaximized(_ el: AXUIElement, _ cur: CGRect) -> Bool {
        if isFullScreen(el) { return true }
        let scr = screenFor(cur)
        func covers(_ r: CGRect) -> Bool { cur.width >= r.width - 4 && cur.height >= r.height - 4 }
        return covers(scr.visibleFrame) || covers(scr.frame)
    }

    /// La fenêtre `k` vient d'être redimensionnée à la souris : on recalcule la répartition et on cale les autres.
    private static func followResize(_ k: Int, _ cur: CGRect) -> Bool {
        let ap = lastSplit[k].applied
        let L = abs(cur.minX - ap.minX) > 3, R = abs(cur.maxX - ap.maxX) > 3
        let T = abs(cur.minY - ap.minY) > 3, B = abs(cur.maxY - ap.maxY) > 3
        // Fenêtre déplacée (tous les bords ont bougé) : ce n'est pas un redimensionnement.
        if L && R && T && B { return false }

        let p = Prefs.shared
        let n = lastSplit.count
        let kd = kind(n, p)
        let f = availableFrame(screenFor(cur))
        let axTop = primaryHeight - f.maxY
        let hg = CGFloat(p.gap) / 2
        func xn(_ x: CGFloat) -> Double { Double((x - f.minX) / f.width) }
        func yn(_ y: CGFloat) -> Double { Double((y - axTop) / f.height) }
        let rightEdge = xn(cur.maxX + hg), leftEdge = xn(cur.minX - hg)
        let bottomEdge = yn(cur.maxY + hg), topEdge = yn(cur.minY - hg)

        var (a, b) = p.ratios(kd)
        switch kd {
        case "2c":
            if k == 0 && R { a = rightEdge }
            if k == 1 && L { a = leftEdge }
        case "2r":
            if k == 0 && B { a = bottomEdge }
            if k == 1 && T { a = topEdge }
        case "3c":
            let d2 = a + b
            if (k == 0 && R) || (k == 1 && L) {
                a = k == 0 ? rightEdge : leftEdge
                b = d2 - a
            }
            if (k == 1 && R) || (k == 2 && L) { b = (k == 1 ? rightEdge : leftEdge) - a }
        case "3m":
            if k == 0 && R { a = rightEdge }
            if k != 0 && L { a = leftEdge }
            if k == 1 && B { b = bottomEdge }
            if k == 2 && T { b = topEdge }
        case "4g":
            if (k == 0 || k == 2) && R { a = rightEdge }
            if (k == 1 || k == 3) && L { a = leftEdge }
            if (k == 0 || k == 1) && B { b = bottomEdge }
            if (k == 2 || k == 3) && T { b = topEdge }
        default:
            return false
        }
        p.setRatios(kd, a, b)

        let rects = layoutRects(n: n, in: f, gap: CGFloat(p.gap), prefs: p).map { toAX($0) }
        var out = lastSplit
        for (j, it) in out.enumerated() where j < rects.count && !it.detached {
            if j == k {
                out[j].applied = cur
            } else {
                setFrame(it.element, rects[j], pid: it.pid)
                out[j].applied = frame(of: it.element) ?? rects[j]
            }
        }
        lastSplit = out
        return true
    }

    /// Fin du redimensionnement : on cale tout au pixel près et on affiche la nouvelle répartition.
    private static func finishResize(_ k: Int) {
        dragStartRatios = nil
        guard canRestore() || !lastSplit.isEmpty else { return }
        lastSplit = arrange(aliveSplit(), raise: false)
        onChange()
        if Prefs.shared.showToast {
            Toast.show(sharesLabel(shares(lastSplit.count)), symbol: "percent", color: .systemBlue)
        }
    }

    static func frame(of el: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let pv = posRef, let sv = sizeRef,
              CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID()
        else { return nil }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        AXValueGetValue(pv as! AXValue, .cgPoint, &pt)
        AXValueGetValue(sv as! AXValue, .cgSize, &sz)
        return CGRect(origin: pt, size: sz)
    }

    static func setFrame(_ el: AXUIElement, _ r: CGRect, pid: pid_t) {
        // Certaines apps (Chrome, Office…) animent lentement les redimensionnements : on coupe ça le temps du split.
        let app = AXUIElementCreateApplication(pid)
        let eui = "AXEnhancedUserInterface" as CFString
        var euiValue: CFTypeRef?
        let hadEUI = AXUIElementCopyAttributeValue(app, eui, &euiValue) == .success
            && (euiValue as? NSNumber)?.boolValue == true
        if hadEUI { AXUIElementSetAttributeValue(app, eui, kCFBooleanFalse) }

        var pos = r.origin
        var size = r.size
        // Position → taille → position : évite que macOS bloque la taille contre le bord de l'écran.
        if let v = AXValueCreate(.cgPoint, &pos) { AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, v) }
        if let v = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, v) }
        if let v = AXValueCreate(.cgPoint, &pos) { AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, v) }

        if hadEUI { AXUIElementSetAttributeValue(app, eui, kCFBooleanTrue) }
    }
}
