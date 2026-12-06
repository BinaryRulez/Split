import Cocoa

// `Split --uninstall`: used by install.sh --uninstall (login item, settings, Accessibility permission).
if CommandLine.arguments.contains("--uninstall") {
    AppInfo.removeTraces()
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
