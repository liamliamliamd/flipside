import AppKit

/// The light switch: a photo of a wall plate whose lever animates between two sides.
final class PlateView: NSView {
    static let aspect: CGFloat = 1593.0 / 987.0
    private let frames: [NSImage] = (0...7).map { NSImage(contentsOf: Bundle.main.url(forResource: "f\($0)", withExtension: "png")!)! }
    private var index = 7, target = 7
    private var anim: Timer?
    var onFlip: (Side) -> Void = { _ in }
    /// Lets the menu bar icon move along with the lever.
    var onFrame: (Int) -> Void = { _ in }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ r: NSRect) {
        NSGraphicsContext.current?.imageInterpolation = .high
        frames[index].draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// nil rests the lever halfway: both off.
    func set(_ s: Side?) {
        let t = s == .mullvad ? 0 : s == .tailscale ? 7 : 3
        setAccessibilityValue(s?.name ?? "Both off")
        guard t != target else { return }
        target = t
        if Prefs.sound { NSSound(named: "Tink")?.play() }
        anim?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] tm in
            guard let self, self.index != self.target else { return tm.invalidate() }
            self.index += self.target > self.index ? 1 : -1; self.needsDisplay = true; self.onFrame(self.index)
        }
        RunLoop.main.add(timer, forMode: .common); anim = timer
    }
    func flip(up: Bool? = nil) {
        // From the middle, the half that was clicked decides. Otherwise it goes to the other side.
        let s: Side = target == 3 ? (up ?? true ? .mullvad : .tailscale) : target > 3 ? .mullvad : .tailscale
        set(s); onFlip(s)
    }

    override func mouseDown(with e: NSEvent) {
        if e.modifierFlags.contains(.control) { return super.mouseDown(with: e) }
        let p = convert(e.locationInWindow, from: nil), k = bounds.width / 987
        if NSRect(x: 360*k, y: 560*k, width: 267*k, height: 480*k).contains(p) { flip(up: p.y < 800*k) }
        else { window?.performDrag(with: e) }
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .checkBox }
    override func accessibilityLabel() -> String? { "VPN switch" }
    override func accessibilityPerformPress() -> Bool { flip(); return true }
}
