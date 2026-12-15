import Cocoa

// MARK: - Bureaux (Spaces) de macOS

/// macOS n'a pas d'API publique pour savoir quel bureau (Space) est affiché. On lit la liste des bureaux
/// de chaque écran dans SkyLight, comme Amethyst, yabai ou AltTab. Les fonctions sont cherchées à l'exécution :
/// si un jour macOS les retire, Split se comporte simplement comme avant (un seul bureau).
enum Spaces {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopyDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias DisplayUUID = @convention(c) (UInt32) -> Unmanaged<CFUUID>?

    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static let anywhere = UnsafeMutableRawPointer(bitPattern: -2)   // RTLD_DEFAULT

    private static func symbol<T>(_ names: [String], _ type: T.Type) -> T? {
        for n in names {
            if let h = skyLight, let p = dlsym(h, n) { return unsafeBitCast(p, to: type) }
            if let p = dlsym(anywhere, n) { return unsafeBitCast(p, to: type) }
        }
        return nil
    }

    private static let mainConnection = symbol(["SLSMainConnectionID", "CGSMainConnectionID"], MainConnection.self)
    private static let copyDisplaySpaces = symbol(["SLSCopyManagedDisplaySpaces", "CGSCopyManagedDisplaySpaces"], CopyDisplaySpaces.self)
    private static let displayUUID = symbol(["CGDisplayCreateUUIDFromDisplayID"], DisplayUUID.self)

    /// Le bureau affiché sur un écran.
    struct Current {
        /// Identifiant stable du bureau (conservé après un redémarrage).
        let key: String
        /// Numéro du bureau sur cet écran (1, 2…), comme dans Mission Control, 0 pour une app en plein écran.
        let number: Int
        /// Nombre de bureaux sur cet écran (sans les apps en plein écran).
        let total: Int
    }

    /// Le bureau affiché sur l'écran `display` (par défaut : l'écran sous le pointeur). nil si macOS ne le dit pas.
    static func current(on display: CGDirectDisplayID? = nil) -> Current? {
        guard let conn = mainConnection, let copy = copyDisplaySpaces,
              let list = copy(conn())?.takeRetainedValue() as? [[String: Any]], !list.isEmpty else { return nil }
        var entry = list[0]
        if list.count > 1, let id = display ?? displayUnderMouse(), let uuid = uuidString(id),
           let match = list.first(where: { ($0["Display Identifier"] as? String)?.caseInsensitiveCompare(uuid) == .orderedSame }) {
            entry = match
        }
        guard let cur = entry["Current Space"] as? [String: Any] else { return nil }
        let spaceID = spaceNumber(cur)
        let spaces = entry["Spaces"] as? [[String: Any]] ?? []
        let desktops = spaces.filter { ($0["type"] as? Int ?? 0) == 0 }   // 0 = bureau, 4 = app en plein écran
        let index = desktops.firstIndex { spaceNumber($0) == spaceID }
        var key = cur["uuid"] as? String ?? ""
        if key.isEmpty {
            // Le 1er bureau d'un écran n'a parfois pas d'identifiant : on le nomme d'après l'écran.
            let screen = entry["Display Identifier"] as? String ?? "Main"
            key = index == 0 ? "\(screen):first" : "\(screen):\(spaceID)"
        }
        return Current(key: key, number: index.map { $0 + 1 } ?? 0, total: desktops.count)
    }

    private static func spaceNumber(_ d: [String: Any]) -> Int {
        (d["ManagedSpaceID"] as? Int) ?? (d["id64"] as? Int) ?? (d["ManagedSpaceID"] as? NSNumber)?.intValue ?? 0
    }

    private static func uuidString(_ display: CGDirectDisplayID) -> String? {
        guard let f = displayUUID, let u = f(display)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, u) as String?
    }

    static func displayID(_ screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    static func displayUnderMouse() -> CGDirectDisplayID? {
        let pt = NSEvent.mouseLocation
        return (NSScreen.screens.first { NSMouseInRect(pt, $0.frame, false) } ?? NSScreen.main).flatMap(displayID)
    }
}
