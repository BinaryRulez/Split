import Cocoa
import Carbon.HIToolbox
import ApplicationServices
import ServiceManagement

// MARK: - Réglages (conservés entre les mises à jour)

enum Layout3: String { case columns, mainLeft }
enum Layout4: String { case grid, columns }
enum Layout2: String { case columns, rows }

final class Prefs {
    static let shared = Prefs()
    private let d = UserDefaults.standard

    var count: Int {
        get { let v = d.integer(forKey: "count"); return (2...4).contains(v) ? v : 2 }
        set { d.set(newValue, forKey: "count") }
    }
    /// Une entrée par position : "" = automatique, "com.app" = l'app, "com.app#1234" = une fenêtre précise (voir SlotChoice).
    var slots: [String] {
        get {
            var s = (d.array(forKey: "slots") as? [String]) ?? []
            while s.count < 4 { s.append("") }
            return Array(s.prefix(4))
        }
        set { d.set(newValue, forKey: "slots") }
    }
    var layout3: Layout3 {
        get { Layout3(rawValue: d.string(forKey: "layout3") ?? "") ?? .columns }
        set { d.set(newValue.rawValue, forKey: "layout3") }
    }
    var layout4: Layout4 {
        // « 4 colonnes » a été retiré : on passe automatiquement en grille 2 × 2.
        get { .grid }
        set { d.set(Layout4.grid.rawValue, forKey: "layout4") }
    }
    /// 2 fenêtres : côte à côte (colonnes) ou l'une au-dessus de l'autre (lignes).
    var layout2: Layout2 {
        get { Layout2(rawValue: d.string(forKey: "layout2") ?? "") ?? .columns }
        set { d.set(newValue.rawValue, forKey: "layout2") }
    }
    var gap: Int {
        get { Int(d.double(forKey: "gap")) }
        set { d.set(Double(newValue), forKey: "gap") }
    }
    var manageStageManager: Bool {
        get { d.object(forKey: "manageStageManager") as? Bool ?? true }
        set { d.set(newValue, forKey: "manageStageManager") }
    }
    var showToast: Bool {
        get { d.object(forKey: "showToast") as? Bool ?? true }
        set { d.set(newValue, forKey: "showToast") }
    }
    /// Maintenir ⌃⌥ pendant un split affiche les emplacements sur chaque fenêtre.
    var quickSwap: Bool {
        get { d.object(forKey: "quickSwap") as? Bool ?? true }
        set { d.set(newValue, forKey: "quickSwap") }
    }
    /// Touche(s) à maintenir pour le positionnement rapide (⌃⌥ par défaut).
    var quickSwapMods: NSEvent.ModifierFlags {
        get {
            let raw = (d.object(forKey: "quickSwapMods") as? NSNumber)?.uintValue
                ?? NSEvent.ModifierFlags([.control, .option]).rawValue
            let f = NSEvent.ModifierFlags(rawValue: raw).intersection(swapModMask)
            return f.isEmpty ? [.control, .option] : f
        }
        set { d.set(NSNumber(value: newValue.intersection(swapModMask).rawValue), forKey: "quickSwapMods") }
    }
    var quickSwapLabel: String { flagSymbols(quickSwapMods) }

    /// Répartition de l'écran, par disposition : 2 réglages (a, b) entre 0 et 1.
    ///  2c / 2r : a = part de la 1re fenêtre · 3c : a = 1re colonne, b = 2e colonne
    ///  3m : a = largeur de la grande fenêtre, b = hauteur de celle en haut à droite · 4g : a = colonne gauche, b = ligne du haut
    static let defaultRatios: [String: [Double]] = [
        "2c": [0.5, 0.5], "2r": [0.5, 0.5], "3c": [1.0 / 3, 1.0 / 3], "3m": [0.5, 0.5], "4g": [0.5, 0.5]
    ]
    var ratioTable: [String: [Double]] {
        get { d.dictionary(forKey: "ratios") as? [String: [Double]] ?? [:] }
        set { d.set(newValue, forKey: "ratios") }
    }
    func ratios(_ kind: String) -> (Double, Double) {
        let v = ratioTable[kind] ?? Prefs.defaultRatios[kind] ?? [0.5, 0.5]
        return clampRatios(kind, v.count > 0 ? v[0] : 0.5, v.count > 1 ? v[1] : 0.5)
    }
    func setRatios(_ kind: String, _ a: Double, _ b: Double) {
        let c = clampRatios(kind, a, b)
        var t = ratioTable
        t[kind] = [c.0, c.1]
        ratioTable = t
    }
    /// Boutons − / + du positionnement rapide : nombre de pas de 1 % par seconde quand on reste appuyé.
    var stepRate: Int {
        get { let v = d.integer(forKey: "stepRate"); return (1...100).contains(v) ? v : 5 }
        set { d.set(min(100, max(1, newValue)), forKey: "stepRate") }
    }
    /// Positionnement rapide : après un − / +, l'étiquette se recentre sur sa fenêtre et le curseur la suit.
    var cursorFollowsButtons: Bool {
        get { d.object(forKey: "cursorFollowsButtons") as? Bool ?? true }
        set { d.set(newValue, forKey: "cursorFollowsButtons") }
    }
    /// Quand on tire le bord d'une fenêtre du split, les autres suivent.
    var followResize: Bool {
        get { d.object(forKey: "followResize") as? Bool ?? true }
        set { d.set(newValue, forKey: "followResize") }
    }
    var keyCode: Int { d.object(forKey: "keyCode") as? Int ?? kVK_ANSI_S }
    var modifiers: Int { d.object(forKey: "modifiers") as? Int ?? (controlKey | optionKey) }
    var keyLabel: String { keyName(code: keyCode, chars: d.string(forKey: "keyLabel") ?? "S") }
    var shortcutLabel: String { modSymbols(modifiers) + keyLabel }

    func setShortcut(code: Int, mods: Int, label: String) {
        d.set(code, forKey: "keyCode")
        d.set(mods, forKey: "modifiers")
        d.set(label, forKey: "keyLabel")
    }

    /// Chaque bureau (Space) a sa propre disposition : nombre de fenêtres, apps, proportions, espacement.
    var perDesktop: Bool {
        get { d.object(forKey: "perDesktop") as? Bool ?? true }
        set { d.set(newValue, forKey: "perDesktop") }
    }
    /// Bureau auquel appartient la disposition actuelle.
    var desk: String {
        get { d.string(forKey: "desk") ?? "" }
        set { d.set(newValue, forKey: "desk") }
    }
    /// On passe sur un autre bureau : on range la disposition du bureau quitté et on reprend celle du nouveau.
    /// Un bureau jamais vu démarre avec une copie de la disposition actuelle.
    func switchDesk(_ to: String) {
        guard to != desk else { return }
        if perDesktop {
            var all = d.dictionary(forKey: "desks") as? [String: [String: Any]] ?? [:]
            all[desk] = Template.fromCurrent("desk", self).dict
            if let saved = all[to], let t = Template(dict: saved) {
                t.apply(to: self)
                ratioTable = t.ratios
            }
            all[to] = nil
            d.set(all, forKey: "desks")
        }
        desk = to
    }

    /// Dispositions enregistrées sous un nom (menu « Templates »).
    var templates: [Template] {
        get { ((d.array(forKey: "templates") as? [[String: Any]]) ?? []).compactMap { Template(dict: $0) } }
        set { d.set(newValue.map { $0.dict }, forKey: "templates") }
    }
}

/// Un « template » : une configuration complète enregistrée sous un nom
/// (nombre de fenêtres, disposition, espacement et ordre des fenêtres).
struct Template {
    var name: String
    var count: Int
    var layout2: Layout2
    var layout3: Layout3
    var layout4: Layout4
    var gap: Int
    var slots: [String]
    var ratios: [String: [Double]] = [:]

    static func fromCurrent(_ name: String, _ p: Prefs) -> Template {
        Template(name: name, count: p.count, layout2: p.layout2, layout3: p.layout3, layout4: p.layout4,
                 gap: p.gap, slots: p.slots, ratios: p.ratioTable)
    }

    var dict: [String: Any] {
        ["name": name, "count": count, "layout2": layout2.rawValue, "layout3": layout3.rawValue, "layout4": layout4.rawValue,
         "gap": gap, "slots": slots, "ratios": ratios]
    }

    func apply(to p: Prefs) {
        p.count = count
        p.layout2 = layout2
        p.layout3 = layout3
        p.layout4 = layout4
        p.gap = gap
        p.slots = slots
        if !ratios.isEmpty { p.ratioTable = ratios }
    }

    /// Le template correspond-il aux réglages actuels ? (pour cocher celui qui est en place)
    func matches(_ p: Prefs) -> Bool {
        guard p.count == count, p.gap == gap,
              Array(p.slots.prefix(count)) == Array(slots.prefix(count)) else { return false }
        if count == 2 && p.layout2 != layout2 { return false }
        if count == 3 && p.layout3 != layout3 { return false }
        if count == 4 && p.layout4 != layout4 { return false }
        return true
    }

    /// Résumé lisible : « 2 côte à côte · Firefox, Zoom ».
    var summary: String {
        let layoutName = LayoutChoice.all.first {
            $0.count == count && ($0.l2 == nil || $0.l2 == layout2)
                && ($0.l3 == nil || $0.l3 == layout3) && ($0.l4 == nil || $0.l4 == layout4)
        }?.name ?? tr("\(count) windows", "\(count) fenêtres")
        let apps = slots.prefix(count).map { raw -> String in
            let s = SlotChoice(raw)
            return s.app.isEmpty ? "auto" : appName(s.app)
        }
        return layoutName + " · " + apps.joined(separator: ", ")
    }
}

extension Template {
    init?(dict: [String: Any]) {
        guard let n = dict["name"] as? String, !n.isEmpty else { return nil }
        var s = (dict["slots"] as? [String]) ?? []
        while s.count < 4 { s.append("") }
        let c = dict["count"] as? Int ?? 2
        self.init(name: n,
                  count: (2...4).contains(c) ? c : 2,
                  layout2: Layout2(rawValue: dict["layout2"] as? String ?? "") ?? .columns,
                  layout3: Layout3(rawValue: dict["layout3"] as? String ?? "") ?? .columns,
                  layout4: Layout4(rawValue: dict["layout4"] as? String ?? "") ?? .grid,
                  gap: dict["gap"] as? Int ?? 0,
                  slots: Array(s.prefix(4)),
                  ratios: dict["ratios"] as? [String: [Double]] ?? [:])
    }
}

/// Garde chaque fenêtre à au moins 15 % de l'écran dans chaque sens.
func clampRatios(_ kind: String, _ a: Double, _ b: Double) -> (Double, Double) {
    let m = 0.15
    if kind == "3c" {
        let ca = min(1 - 2 * m, max(m, a))
        let cb = max(m, min(b, 1 - m - ca))
        return (ca, cb)
    }
    return (min(1 - m, max(m, a)), min(1 - m, max(m, b)))
}

/// Touches de modification utilisables pour le positionnement rapide.
let swapModMask: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

func flagSymbols(_ f: NSEvent.ModifierFlags) -> String {
    var s = ""
    if f.contains(.control) { s += "⌃" }
    if f.contains(.option) { s += "⌥" }
    if f.contains(.shift) { s += "⇧" }
    if f.contains(.command) { s += "⌘" }
    return s
}

func carbonMods(_ f: NSEvent.ModifierFlags) -> Int {
    var m = 0
    if f.contains(.control) { m |= controlKey }
    if f.contains(.option) { m |= optionKey }
    if f.contains(.shift) { m |= shiftKey }
    if f.contains(.command) { m |= cmdKey }
    return m
}

func modSymbols(_ m: Int) -> String {
    var s = ""
    if m & controlKey != 0 { s += "⌃" }
    if m & optionKey != 0 { s += "⌥" }
    if m & shiftKey != 0 { s += "⇧" }
    if m & cmdKey != 0 { s += "⌘" }
    return s
}

func keyName(code: Int, chars: String?) -> String {
    let special: [Int: String] = [
        49: tr("Space", "Espace"), 36: "↩", 48: "⇥", 51: "⌫", 123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12"
    ]
    if let s = special[code] { return s }
    let c = (chars ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return c.isEmpty ? "#\(code)" : c.uppercased()
}

func appName(_ bundleID: String) -> String {
    if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
       let n = running.localizedName { return n }
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
    return bundleID
}

/// Réglage d'une position, décodé : "" = automatique, "com.app" = la fenêtre la plus récente de l'app,
/// "com.app#1234" = une fenêtre précise de l'app (utile quand une app a plusieurs fenêtres, ex. 2 Firefox).
/// Si la fenêtre précise a été fermée, on se rabat sur la fenêtre la plus récente de l'app.
struct SlotChoice {
    let app: String
    let windowID: CGWindowID?
    init(_ raw: String) {
        if let r = raw.range(of: "#", options: .backwards), let n = UInt32(raw[r.upperBound...]) {
            app = String(raw[..<r.lowerBound])
            windowID = n
        } else {
            app = raw
            windowID = nil
        }
    }
    static func encode(app: String, window: CGWindowID) -> String { "\(app)#\(window)" }
}

/// Raccourcit un titre de fenêtre trop long pour le menu.
func shortTitle(_ s: String, max: Int = 50) -> String {
    s.count <= max ? s : String(s.prefix(max - 1)) + "…"
}

/// Une app de barre des menus doit passer temporairement en app "normale" pour afficher
/// une fenêtre au premier plan (sinon macOS 14+ la laisse derrière les autres).
enum Front {
    static func show() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    static func hide() { NSApp.setActivationPolicy(.accessory) }

    /// Affiche une alerte au-dessus de toutes les fenêtres (Split est une app de barre des menus :
    /// sans ça, l'alerte peut s'ouvrir derrière la fenêtre active et rester cachée).
    static func run(_ a: NSAlert) -> NSApplication.ModalResponse {
        a.layout()
        a.window.level = .modalPanel
        a.window.collectionBehavior.insert(.moveToActiveSpace)
        NSApp.activate(ignoringOtherApps: true)
        a.window.center()
        a.window.orderFrontRegardless()
        a.window.makeKey()
        // Une fois la boucle modale lancée, on réactive Split au cas où l'activation n'avait pas encore pris.
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            a.window.makeKeyAndOrderFront(nil)
        }
        return a.runModal()
    }
}

func showConflictAlert() {
    Front.show()
    let a = NSAlert()
    a.messageText = tr("This shortcut is already in use", "Ce raccourci est déjà utilisé")
    a.informativeText = tr("macOS or another app already uses it. Pick another one: right-click the Split icon › Shortcut.", "macOS ou une autre app l'utilise déjà. Choisis-en un autre : clic droit sur l'icône Split › Raccourci.")
    a.runModal()
    Front.hide()
}
