import Cocoa
import ServiceManagement

/// Identity, version, migration from the original script install, and uninstall.
enum AppInfo {
    static var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0" }
    /// GitHub repository used for updates (set by scripts/build-app.sh).
    static var repository: String { Bundle.main.infoDictionary?["SplitRepository"] as? String ?? "BinaryRulez/Split" }
    static var repoURL: URL { URL(string: "https://github.com/\(repository)")! }
    static let bundleID = "com.binaryrulez.split"
    /// Bundle identifier of the original single-file script version (≤ 3.3).
    static let legacyBundleID = "com.herman.split"

    /// First launch of this version line: copy the settings and templates of the original script version,
    /// and start with the session (the original asked for it in the menu; it now starts at login by default).
    static func firstLaunchSetup() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "setupDone") else { return }
        if let legacy = d.persistentDomain(forName: legacyBundleID) {
            for (k, v) in legacy where d.object(forKey: k) == nil { d.set(v, forKey: k) }
        }
        d.set(true, forKey: "setupDone")
        if SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
    }

    /// `Split --uninstall` (used by install.sh) and the Uninstall… menu: login item, settings, permission.
    static func removeTraces() {
        try? SMAppService.mainApp.unregister()
        UserDefaults.standard.removePersistentDomain(forName: bundleID)
        UserDefaults.standard.synchronize()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        p.arguments = ["reset", "Accessibility", bundleID]
        try? p.run()
        p.waitUntilExit()
    }

    static func confirmAndUninstall() {
        let a = NSAlert()
        a.messageText = tr("Uninstall Split?", "Désinstaller Split ?")
        a.informativeText = tr("Split, its settings, its templates and its Accessibility permission are removed. Your windows stay where they are.",
                               "Split, ses réglages, ses templates et son autorisation Accessibilité sont supprimés. Tes fenêtres restent où elles sont.")
        a.addButton(withTitle: tr("Uninstall", "Désinstaller"))
        a.addButton(withTitle: tr("Cancel", "Annuler"))
        Front.show()
        guard Front.run(a) == .alertFirstButtonReturn else { Front.hide(); return }
        Front.hide()
        if WindowManager.stageManagerWasOn { StageManager.set(true) }
        removeTraces()
        NSWorkspace.shared.recycle([Bundle.main.bundleURL]) { _, _ in
            DispatchQueue.main.async { exit(0) }
        }
    }
}

/// Updates from GitHub releases. The install itself is done by the release's install.sh, which also
/// signs the app with the stable local certificate so that macOS keeps the Accessibility permission.
enum Updater {
    struct Release { let version: String; let page: URL }

    /// Newer version found by the last check: "Install update" stays in the menu.
    private(set) static var available: String?
    private(set) static var installing = false

    /// The latest release, or nil if there is none or its Mac app is not attached yet.
    static func latest(_ done: @escaping (Result<Release?, Error>) -> Void) {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(AppInfo.repository)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Split/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 20
        URLSession.shared.dataTask(with: req) { data, response, error in
            let result: Result<Release?, Error>
            if let error = error {
                result = .failure(error)
            } else if (response as? HTTPURLResponse)?.statusCode == 404 {
                result = .success(nil)
            } else if let data = data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let tag = json["tag_name"] as? String {
                // Published before its Mac app is built: not an update for a Mac yet (a few minutes).
                let assets = (json["assets"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
                guard assets.contains("Split.zip") else {
                    RunLoop.main.perform(inModes: [.default]) { done(.success(nil)) }
                    return
                }
                let page = (json["html_url"] as? String).flatMap(URL.init(string:)) ?? AppInfo.repoURL
                result = .success(Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag, page: page))
            } else {
                result = .failure(NSError(domain: "Split", code: 1, userInfo: [NSLocalizedDescriptionKey: tr("Unexpected answer from GitHub", "Réponse inattendue de GitHub")]))
            }
            // On a fresh run-loop turn rather than in a GCD block: the alerts shown from `done` run a modal
            // loop, and a modal alert started inside a main-queue block did not respond to its buttons.
            RunLoop.main.perform(inModes: [.default]) { done(result) }
        }.resume()
    }

    /// true when `a` is a newer version than `b` (1.2.10 > 1.2.9).
    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    static func checkInteractively() {
        latest { result in
            // Like every other alert of Split: a menu bar app must become a regular app for its alert
            // to be key and clickable, then goes back to the menu bar.
            Front.show()
            defer { Front.hide() }
            switch result {
            case .failure(let e):
                alert(tr("Could not check for updates", "Impossible de rechercher une mise à jour"), e.localizedDescription)
            case .success(let latest):
                let before = available
                guard let r = latest, isNewer(r.version, than: AppInfo.version) else {
                    available = nil
                    if let before = before {
                        alertWithdrawn(before)
                        return
                    }
                    alert(tr("Split is up to date", "Split est à jour"), tr("You have the latest version (\(AppInfo.version)).", "Tu as la dernière version (\(AppInfo.version))."))
                    return
                }
                available = r.version
                let a = NSAlert()
                a.messageText = tr("Split \(r.version) is available", "Split \(r.version) est disponible")
                a.informativeText = tr("You have \(AppInfo.version). Split restarts by itself after the update; your settings, templates and Accessibility permission are kept.",
                                       "Tu as la \(AppInfo.version). Split redémarre tout seul après la mise à jour ; tes réglages, tes templates et l'autorisation Accessibilité sont conservés.")
                a.addButton(withTitle: tr("Install", "Installer"))
                a.addButton(withTitle: tr("What's new", "Nouveautés"))
                a.addButton(withTitle: tr("Later", "Plus tard"))
                switch Front.run(a) {
                case .alertFirstButtonReturn: install()
                case .alertSecondButtonReturn: NSWorkspace.shared.open(r.page)
                default: break
                }
            }
        }
    }

    /// "Install update" in the menu. Looked up again first: the release may have been withdrawn since.
    static func installAvailable() {
        guard let offered = available, !installing else { return }
        latest { result in
            switch result {
            case .success(let r?) where isNewer(r.version, than: AppInfo.version):
                available = r.version
                install()
            case .success:
                available = nil
                Front.show()
                alertWithdrawn(offered)
                Front.hide()
            case .failure(let e):
                Front.show()
                alert(tr("Update failed", "La mise à jour a échoué"), e.localizedDescription)
                Front.hide()
            }
        }
    }

    private static func alertWithdrawn(_ version: String) {
        alert(tr("Update \(version) no longer exists", "La mise à jour \(version) n'existe plus"), "")
    }

    /// Runs the latest release's install.sh in the background (it stops this copy, replaces it and starts the new one).
    static func install() {
        let log = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Split-update.log").path
        let url = "https://github.com/\(AppInfo.repository)/releases/latest/download/install.sh"
        let rc = spawnDetached(["/bin/bash", "-c", "curl -fsSL '\(url)' | /bin/bash > '\(log)' 2>&1"])
        if rc == 0 {
            installing = true
            if Prefs.shared.showToast { Toast.show(tr("Updating Split…", "Mise à jour de Split…"), symbol: "arrow.down.circle.fill", color: .systemBlue) }
            // A successful update stops this copy of Split. Still running after 2 minutes: something went wrong.
            DispatchQueue.main.asyncAfter(deadline: .now() + 120) { reportStuckUpdate(log: log) }
        } else {
            Front.show()
            alert(tr("Update failed", "La mise à jour a échoué"), String(cString: strerror(rc)))
            Front.hide()
        }
    }

    private static func reportStuckUpdate(log: String) {
        installing = false
        let lines = ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let a = NSAlert()
        a.messageText = tr("The update did not finish", "La mise à jour n'a pas abouti")
        a.informativeText = (lines.last.map { tr("Last step: ", "Dernière étape : ") + $0 + "\n\n" } ?? "")
            + tr("If macOS asked to let “codesign” use the keychain, the request may be waiting behind other windows. You can also update from Terminal with the command of the README.",
                 "Si macOS a demandé l'accès au trousseau pour « codesign », la demande attend peut-être derrière d'autres fenêtres. Tu peux aussi mettre à jour depuis le Terminal avec la commande du README.")
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: tr("Show the log", "Voir le journal"))
        Front.show()
        if Front.run(a) == .alertSecondButtonReturn { NSWorkspace.shared.open(URL(fileURLWithPath: log)) }
        Front.hide()
    }

    /// Starts a process in its own session. install.sh stops Split before replacing it, and macOS then
    /// kills every process left in Split's process group: a plain child process (as in 4.0 and 4.1)
    /// died with Split, halfway through the update. In its own session, it survives and finishes.
    static func spawnDetached(_ args: [String]) -> Int32 {
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))
        var argv: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) } + [nil]
        defer { for a in argv { free(a) } }
        var pid: pid_t = 0
        return posix_spawn(&pid, args[0], nil, &attr, &argv, environ)
    }

    private static func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        _ = Front.run(a)
    }
}
