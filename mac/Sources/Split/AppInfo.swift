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

    static func latest(_ done: @escaping (Result<Release, Error>) -> Void) {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(AppInfo.repository)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Split/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 20
        URLSession.shared.dataTask(with: req) { data, _, error in
            let result: Result<Release, Error>
            if let error = error {
                result = .failure(error)
            } else if let data = data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let tag = json["tag_name"] as? String {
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
            case .success(let r):
                guard isNewer(r.version, than: AppInfo.version) else {
                    alert(tr("Split is up to date", "Split est à jour"), tr("You have the latest version (\(AppInfo.version)).", "Tu as la dernière version (\(AppInfo.version))."))
                    return
                }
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

    /// Runs the latest release's install.sh in the background (it stops this copy, replaces it and starts the new one).
    static func install() {
        let log = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Split-update.log").path
        let url = "https://github.com/\(AppInfo.repository)/releases/latest/download/install.sh"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", "curl -fsSL '\(url)' | /bin/bash > '\(log)' 2>&1"]
        do {
            try p.run()
            if Prefs.shared.showToast { Toast.show(tr("Updating Split…", "Mise à jour de Split…"), symbol: "arrow.down.circle.fill", color: .systemBlue) }
        } catch {
            Front.show()
            alert(tr("Update failed", "La mise à jour a échoué"), error.localizedDescription)
            Front.hide()
        }
    }

    private static func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        _ = Front.run(a)
    }
}
