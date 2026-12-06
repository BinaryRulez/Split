import Cocoa
import Carbon.HIToolbox
import ApplicationServices
import ServiceManagement

// MARK: - Stage Manager

enum StageManager {
    static var isOn: Bool {
        let domain = "com.apple.WindowManager" as CFString
        _ = CFPreferencesAppSynchronize(domain)
        return (CFPreferencesCopyAppValue("GloballyEnabled" as CFString, domain) as? NSNumber)?.boolValue ?? false
    }
    static func set(_ on: Bool) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        p.arguments = ["write", "com.apple.WindowManager", "GloballyEnabled", "-bool", on ? "true" : "false"]
        do { try p.run(); p.waitUntilExit() } catch {}
    }
}

// MARK: - Confirmation visuelle à l'écran

enum Toast {
    static var panel: NSPanel?

    static func show(_ text: String, symbol: String, color: NSColor) {
        panel?.orderOut(nil)
        let font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        let textWidth = (text as NSString).size(withAttributes: [.font: font]).width
        let w: CGFloat = max(230, min(600, ceil(textWidth) + 80)), h: CGFloat = 64
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: w, height: h),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .transient]

        let fx = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        fx.material = .hudWindow
        fx.state = .active
        fx.blendingMode = .behindWindow
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 16
        fx.layer?.masksToBounds = true

        let icon = NSImageView(frame: NSRect(x: 16, y: 16, width: 32, height: 32))
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 26, weight: .semibold))
        icon.contentTintColor = color
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.frame = NSRect(x: 58, y: 21, width: w - 68, height: 22)
        fx.addSubview(icon)
        fx.addSubview(label)
        p.contentView = fx

        let f = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        p.setFrameOrigin(NSPoint(x: f.midX - w / 2, y: f.minY + 90))
        p.alphaValue = 0
        p.orderFrontRegardless()
        panel = p
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            p.animator().alphaValue = 1
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
            guard panel === p else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.3
                p.animator().alphaValue = 0
            }, completionHandler: {
                p.orderOut(nil)
                if panel === p { panel = nil }
            })
        }
    }
}

// MARK: - Raccourci global

final class HotKey {
    static let shared = HotKey()
    private var ref: EventHotKeyRef?
    private var handlerInstalled = false
    private(set) var isWorking = true
    var action: () -> Void = {}

    @discardableResult
    func register() -> Bool {
        unregister()
        if !handlerInstalled {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                     eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { HotKey.shared.action() }
                return OSStatus(noErr)
            }, 1, &spec, nil, nil)
            handlerInstalled = true
        }
        let p = Prefs.shared
        var newRef: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(p.keyCode), UInt32(p.modifiers),
                                         EventHotKeyID(signature: OSType(0x53504C54), id: 1), // 'SPLT'
                                         GetApplicationEventTarget(), 0, &newRef)
        ref = newRef
        isWorking = (status == OSStatus(noErr))
        return isWorking
    }

    func unregister() {
        if let r = ref { UnregisterEventHotKey(r); ref = nil }
    }
}
