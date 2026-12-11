import AppKit

/// The menu bar icon: the app icon's page, in outline with its lines, and its two sparkles at the
/// bottom right. While files are being renamed the sparkles twinkle; paused, they give way to a
/// pause sign. A template image, so macOS colours it for a light or dark menu bar.
@MainActor
final class MenuBarIcon {
    enum Look: Equatable { case idle, working, paused }

    /// As tall as the other icons in the menu bar allow; the item is as wide as this plus
    /// macOS's own margins.
    static let size = NSSize(width: 18, height: 16)

    private let button: NSStatusBarButton
    private var look: Look?
    private var timer: Timer?
    private var start = 0.0

    init(button: NSStatusBarButton) {
        self.button = button
        button.imagePosition = .imageOnly
        show(.idle)
    }

    func show(_ look: Look) {
        guard look != self.look else { return }
        self.look = look
        start = Date.timeIntervalSinceReferenceDate
        timer?.invalidate()
        timer = nil
        // Reduced motion: the sparkles stay still, at their full size.
        if look == .working, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.draw() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        draw()
    }

    private func draw() {
        let image = Self.image(look ?? .idle, at: timer == nil ? nil : Date.timeIntervalSinceReferenceDate - start)
        image.accessibilityDescription = "Archiviste"
        button.image = image
    }

    /// The icon in `look`, `t` seconds into its animation (nil: still).
    static func image(_ look: Look, at t: Double? = nil) -> NSImage {
        let image = NSImage(size: size, flipped: false) { _ in
            let (big, small) = scales(at: t)
            // Room around what sits on the page's corner, so it reads apart from the outline.
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            page().stroke()
            lines().fill()
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            let corner = look == .paused ? pause(inset: -1.2) : sparkles(big: 1.18, small: 1.25)
            corner.fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            (look == .paused ? pause(inset: 0) : sparkles(big: big, small: small)).fill()
            return true
        }
        image.isTemplate = true
        return image
    }

    /// The two sparkles' sizes (1: as drawn idle): each swells and shrinks in turn, out of phase.
    static func scales(at t: Double?) -> (Double, Double) {
        guard let t else { return (1, 1) }
        let wave = { (phase: Double) in 0.5 + 0.5 * sin(2 * .pi * (t / 1.2 - phase)) }
        return (0.55 + 0.5 * wave(0), 0.3 + 0.9 * wave(0.5))
    }

    /// A page with its top right corner folded, as in the app icon.
    static func page() -> NSBezierPath {
        let (x0, x1, y0, y1, fold, r) = (1.6, 11.4, 0.9, 15.1, 3.6, 1.6)
        let path = NSBezierPath()
        path.move(to: NSPoint(x: x0 + r, y: y1))
        path.line(to: NSPoint(x: x1 - fold, y: y1))
        path.line(to: NSPoint(x: x1, y: y1 - fold))
        path.line(to: NSPoint(x: x1, y: y0 + r))
        path.appendArc(withCenter: NSPoint(x: x1 - r, y: y0 + r), radius: r, startAngle: 0, endAngle: -90, clockwise: true)
        path.line(to: NSPoint(x: x0 + r, y: y0))
        path.appendArc(withCenter: NSPoint(x: x0 + r, y: y0 + r), radius: r, startAngle: 270, endAngle: 180, clockwise: true)
        path.line(to: NSPoint(x: x0, y: y1 - r))
        path.appendArc(withCenter: NSPoint(x: x0 + r, y: y1 - r), radius: r, startAngle: 180, endAngle: 90, clockwise: true)
        path.close()
        // The fold itself.
        path.move(to: NSPoint(x: x1 - fold, y: y1))
        path.line(to: NSPoint(x: x1 - fold, y: y1 - fold))
        path.line(to: NSPoint(x: x1, y: y1 - fold))
        path.lineWidth = 1.3
        path.lineJoinStyle = .round
        return path
    }

    /// The text on the page: a title, then two lines.
    static func lines() -> NSBezierPath {
        let path = NSBezierPath()
        for (y, width) in [(10.4, 3.6), (7.6, 5.0), (4.8, 3.0)] {
            path.append(NSBezierPath(roundedRect: NSRect(x: 3.9, y: y, width: width, height: 1.3), xRadius: 0.65, yRadius: 0.65))
        }
        return path
    }

    /// Four-point sparkles with curved sides: a big one at the page's bottom right corner, a
    /// small one below it to the left, as in the app icon.
    static func sparkles(big: Double, small: Double) -> NSBezierPath {
        let path = sparkle(center: NSPoint(x: 13.9, y: 5.6), radius: 3.5 * big)
        path.append(sparkle(center: NSPoint(x: 10.1, y: 1.9), radius: 1.7 * small))
        return path
    }

    static func sparkle(center c: NSPoint, radius r: Double) -> NSBezierPath {
        let path = NSBezierPath()
        let tips = [NSPoint(x: c.x, y: c.y + r), NSPoint(x: c.x + r, y: c.y),
                    NSPoint(x: c.x, y: c.y - r), NSPoint(x: c.x - r, y: c.y)]
        let pinch = r * 0.16  // how far the sides bow in towards the centre
        path.move(to: tips[0])
        for i in 0..<4 {
            let from = tips[i], to = tips[(i + 1) % 4]
            let inner = NSPoint(x: c.x + (from.x + to.x - 2 * c.x) * 0.5 * pinch / r * 2,
                                y: c.y + (from.y + to.y - 2 * c.y) * 0.5 * pinch / r * 2)
            path.curve(to: to, controlPoint1: inner, controlPoint2: inner)
        }
        path.close()
        return path
    }

    /// Two bars where the sparkles are (`inset` < 0: the room around them).
    static func pause(inset: Double) -> NSBezierPath {
        let path = NSBezierPath()
        for x in [11.6, 14.6] {
            let bar = NSRect(x: x, y: 1.6, width: 1.9, height: 6.0).insetBy(dx: inset, dy: inset)
            path.append(NSBezierPath(roundedRect: bar, xRadius: bar.width / 2, yRadius: bar.width / 2))
        }
        return path
    }
}
