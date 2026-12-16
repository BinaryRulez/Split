import Cocoa

/// `Split --selftest` : vérifications internes lancées par la CI (réglages dans un domaine à part).
enum SelfTest {
    static func run() -> Int32 {
        var errors = 0
        func check(_ ok: Bool, _ what: String) {
            print((ok ? "ok    " : "FAIL  ") + what)
            if !ok { errors += 1 }
        }

        // Le bureau affiché se lit sans planter (nil possible sur une machine sans session graphique).
        let cur = Spaces.current()
        print("      current desktop: " + (cur.map { "\($0.key) (\($0.number)/\($0.total))" } ?? "unknown"))
        check(cur == nil || !cur!.key.isEmpty, "current desktop has an identifier")

        // Chaque bureau garde sa disposition ; un nouveau bureau part d'une copie de la disposition actuelle.
        let p = Prefs.shared
        p.perDesktop = true
        p.desk = "selftest-a"
        p.count = 3; p.layout3 = .mainLeft; p.gap = 4
        var s = p.slots; s[1] = "com.apple.mail"; p.slots = s
        p.ratioTable = ["3m": [0.6, 0.4]]
        p.switchDesk("selftest-b")
        check(p.count == 3 && p.slots[1] == "com.apple.mail", "new desktop starts from a copy of the layout")
        p.count = 2; p.gap = 16; s = p.slots; s[1] = ""; p.slots = s; p.ratioTable = [:]
        p.switchDesk("selftest-a")
        check(p.count == 3 && p.gap == 4 && p.layout3 == .mainLeft && p.slots[1] == "com.apple.mail"
              && abs(p.ratios("3m").0 - 0.6) < 1e-9, "desktop A gets its layout back")
        p.switchDesk("selftest-b")
        check(p.count == 2 && p.gap == 16 && p.slots[1] == "" && p.ratioTable["3m"] == nil, "desktop B gets its layout back")
        p.perDesktop = false
        p.switchDesk("selftest-a")
        check(p.count == 2 && p.desk == "selftest-a", "one layout for all desktops when the option is off")

        // The updater runs install.sh in its own session (own process group), so that it survives when install.sh stops Split.
        let marker = NSTemporaryDirectory() + "split-selftest-\(getpid())"
        let rc = Updater.spawnDetached(["/bin/bash", "-c", "ps -o pgid= -p $$ > '\(marker)'; ps -o pgid= -p \(getpid()) >> '\(marker)'"])
        var sessions: [String] = []
        for _ in 0..<50 where sessions.count < 2 {
            usleep(100_000)
            sessions = ((try? String(contentsOfFile: marker, encoding: .utf8)) ?? "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        try? FileManager.default.removeItem(atPath: marker)
        print("      process groups (updater, Split): \(sessions)")
        check(rc == 0 && sessions.count == 2 && sessions[0] != sessions[1], "the updater runs in its own session")

        // On ne laisse pas de traces dans les réglages.
        for k in ["perDesktop", "desk", "desks", "count", "slots", "layout3", "gap", "ratios"] {
            UserDefaults.standard.removeObject(forKey: k)
        }
        print(errors == 0 ? "All self-tests passed." : "\(errors) self-test(s) failed.")
        return errors == 0 ? 0 : 4
    }
}
