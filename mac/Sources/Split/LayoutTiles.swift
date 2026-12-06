import Cocoa
import Carbon.HIToolbox
import ApplicationServices
import ServiceManagement

// MARK: - Vignettes de disposition (comme le menu « Organiser » d'Apple)

struct LayoutChoice {
    let count: Int
    let l2: Layout2?
    let l3: Layout3?
    let l4: Layout4?
    let nameEn: String
    let nameFr: String
    var name: String { tr(nameEn, nameFr) }
    let panes: [CGRect]   // en proportions, origine en bas à gauche

    static let all: [LayoutChoice] = [
        LayoutChoice(count: 2, l2: .columns, l3: nil, l4: nil, nameEn: "2 side by side", nameFr: "2 côte à côte",
                     panes: [CGRect(x: 0, y: 0, width: 0.5, height: 1), CGRect(x: 0.5, y: 0, width: 0.5, height: 1)]),
        LayoutChoice(count: 3, l2: nil, l3: .mainLeft, l4: nil, nameEn: "1 large + 2", nameFr: "1 grande + 2",
                     panes: [CGRect(x: 0, y: 0, width: 0.5, height: 1), CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5),
                             CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)]),
        LayoutChoice(count: 4, l2: nil, l3: nil, l4: .grid, nameEn: "2 × 2 grid", nameFr: "Grille 2 × 2",
                     panes: [CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5), CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5),
                             CGRect(x: 0, y: 0, width: 0.5, height: 0.5), CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)]),
        LayoutChoice(count: 3, l2: nil, l3: .columns, l4: nil, nameEn: "3 columns", nameFr: "3 colonnes",
                     panes: (0..<3).map { CGRect(x: CGFloat($0) / 3, y: 0, width: 1.0 / 3, height: 1) }),
        LayoutChoice(count: 2, l2: .rows, l3: nil, l4: nil, nameEn: "2 stacked", nameFr: "2 l'une sur l'autre",
                     panes: [CGRect(x: 0, y: 0.5, width: 1, height: 0.5), CGRect(x: 0, y: 0, width: 1, height: 0.5)])
    ]

    func isCurrent(_ p: Prefs) -> Bool {
        guard p.count == count else { return false }
        if let l = l2, p.layout2 != l { return false }
        if let l = l3, p.layout3 != l { return false }
        if let l = l4, p.layout4 != l { return false }
        return true
    }
}

final class LayoutTilesView: NSView {
    var onPick: (LayoutChoice) -> Void = { _ in }
    private var hover: Int? { didSet { if oldValue != hover { needsDisplay = true } } }
    private let tile = NSSize(width: 44, height: 34)
    private let spacing: CGFloat = 8
    private let inset: CGFloat = 14

    init() {
        let n = CGFloat(LayoutChoice.all.count)
        super.init(frame: NSRect(x: 0, y: 0, width: 14 * 2 + n * 44 + (n - 1) * 8, height: 46))
    }
    required init?(coder: NSCoder) { fatalError() }

    private func tileRect(_ i: Int) -> NSRect {
        NSRect(x: inset + CGFloat(i) * (tile.width + spacing), y: (bounds.height - tile.height) / 2,
               width: tile.width, height: tile.height)
    }
    private func index(at pt: NSPoint) -> Int? { LayoutChoice.all.indices.first { tileRect($0).contains(pt) } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseMoved(with e: NSEvent) { hover = index(at: convert(e.locationInWindow, from: nil)) }
    override func mouseEntered(with e: NSEvent) { hover = index(at: convert(e.locationInWindow, from: nil)) }
    override func mouseExited(with e: NSEvent) { hover = nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func menu(for event: NSEvent) -> NSMenu? { nil }
    override func rightMouseDown(with e: NSEvent) {}
    override func rightMouseUp(with e: NSEvent) { mouseUp(with: e) }   // ⌃ + clic peut arriver comme un clic droit
    override func mouseDown(with e: NSEvent) {}
    override func mouseUp(with e: NSEvent) {
        guard let i = index(at: convert(e.locationInWindow, from: nil)) else { return }
        let choice = LayoutChoice.all[i]
        enclosingMenuItem?.menu?.cancelTracking()
        DispatchQueue.main.async { self.onPick(choice) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let p = Prefs.shared
        for (i, c) in LayoutChoice.all.enumerated() {
            let r = tileRect(i)
            let current = c.isCurrent(p)
            if current || hover == i {
                let bg = NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8)
                NSColor.labelColor.withAlphaComponent(current ? 0.16 : 0.08).setFill()
                bg.fill()
                if current {
                    bg.lineWidth = 1
                    NSColor.labelColor.withAlphaComponent(0.3).setStroke()
                    bg.stroke()
                }
            }
            let g = NSRect(x: r.midX - 14, y: r.midY - 10, width: 28, height: 20)
            let outer = NSBezierPath(roundedRect: g, xRadius: 4, yRadius: 4)
            outer.lineWidth = 1.6
            NSColor.labelColor.withAlphaComponent(current ? 0.9 : 0.55).setStroke()
            outer.stroke()
            let inner = g.insetBy(dx: 2.6, dy: 2.6)
            for (k, u) in c.panes.enumerated() {
                let pr = NSRect(x: inner.minX + u.minX * inner.width, y: inner.minY + u.minY * inner.height,
                                width: u.width * inner.width, height: u.height * inner.height).insetBy(dx: 0.8, dy: 0.8)
                let path = NSBezierPath(roundedRect: pr, xRadius: 1.6, yRadius: 1.6)
                let alpha: CGFloat = k == 0 ? (current ? 0.95 : 0.7) : (current ? 0.42 : 0.28)
                NSColor.labelColor.withAlphaComponent(alpha).setFill()
                path.fill()
            }
        }
    }
}

extension LayoutChoice {
    /// Mini-plan de la disposition avec la case de la position `index` allumée.
    func positionGlyph(_ index: Int) -> NSImage {
        let panes = self.panes
        let img = NSImage(size: NSSize(width: 26, height: 18), flipped: false) { rect in
            let g = rect.insetBy(dx: 1, dy: 1)
            let outer = NSBezierPath(roundedRect: g, xRadius: 3.5, yRadius: 3.5)
            outer.lineWidth = 1.4
            NSColor.labelColor.withAlphaComponent(0.55).setStroke()
            outer.stroke()
            let inner = g.insetBy(dx: 2.3, dy: 2.3)
            for (k, u) in panes.enumerated() {
                let pr = NSRect(x: inner.minX + u.minX * inner.width, y: inner.minY + u.minY * inner.height,
                                width: u.width * inner.width, height: u.height * inner.height).insetBy(dx: 0.7, dy: 0.7)
                let path = NSBezierPath(roundedRect: pr, xRadius: 1.4, yRadius: 1.4)
                (k == index ? NSColor.controlAccentColor : NSColor.labelColor.withAlphaComponent(0.2)).setFill()
                path.fill()
            }
            return true
        }
        img.isTemplate = false
        return img
    }
}

/// Curseur « Espace entre les fenêtres » directement dans le menu, appliqué en direct.
final class GapSliderView: NSView {
    var onChange: (Int) -> Void = { _ in }
    private let slider: NSSlider
    private let valueLabel = NSTextField(labelWithString: "")
    private var last: Int

    init(current: Int) {
        last = current
        slider = NSSlider(value: Double(current), minValue: 0, maxValue: 24, target: nil, action: nil)
        super.init(frame: NSRect(x: 0, y: 0, width: 290, height: 30))

        let label = NSTextField(labelWithString: tr("Spacing", "Espace"))
        label.font = NSFont.menuFont(ofSize: 0)
        label.frame = NSRect(x: 20, y: 6, width: 56, height: 18)

        slider.numberOfTickMarks = 7
        slider.allowsTickMarkValuesOnly = true
        slider.isContinuous = true
        slider.controlSize = .small
        slider.target = self
        slider.action = #selector(changed)
        slider.frame = NSRect(x: 78, y: 4, width: 150, height: 24)

        valueLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        valueLabel.textColor = .secondaryLabelColor
        valueLabel.alignment = .right
        valueLabel.frame = NSRect(x: 230, y: 6, width: 46, height: 18)

        addSubview(label)
        addSubview(slider)
        addSubview(valueLabel)
        setText(current)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func setText(_ v: Int) { valueLabel.stringValue = v == 0 ? tr("none", "aucun") : "\(v) px" }

    @objc private func changed() {
        let v = Int(slider.doubleValue.rounded())
        setText(v)
        guard v != last else { return }
        last = v
        onChange(v)
    }
}
