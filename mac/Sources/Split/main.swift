import Cocoa

// `Split --uninstall`: used by install.sh --uninstall (login item, settings, Accessibility permission).
if CommandLine.arguments.contains("--uninstall") {
    AppInfo.removeTraces()
    exit(0)
}

// `Split --selftest`: internal checks, exit code 0 when everything is fine (CI).
if CommandLine.arguments.contains("--selftest") {
    exit(SelfTest.run())
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
