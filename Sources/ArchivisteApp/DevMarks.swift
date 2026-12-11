import AppKit
import ArchivisteCore
import SwiftUI

// Archiviste Dev looks like the installed app otherwise, and both run at once: its windows
// and menu bar icon carry a mark (its app icon gets a "DEV" band in build-app.sh), as in
// Blablabla Dev.

/// "Dev" in an amber capsule, the colour of the band on the Dev app icon.
struct DevBadge: View {
    var body: some View {
        // Part of the app's name, Archiviste Dev: never translated.
        Text(verbatim: "Dev")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(Color(red: 0.11, green: 0.11, blue: 0.12))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color(red: 1, green: 0.72, blue: 0), in: .capsule)
            .accessibilityLabel(Text(verbatim: "Archiviste Dev"))
    }
}

extension NSWindow {
    /// In Archiviste Dev, a Dev badge at the trailing end of the title bar, once.
    func markDev() {
        guard Release.isDevBuild,
              !titlebarAccessoryViewControllers.contains(where: { $0.identifier == Self.devMark })
        else { return }
        let titlebar = frame.height - contentLayoutRect.height
        let host = NSHostingView(rootView: DevBadge().padding(.horizontal, 10).frame(maxHeight: .infinity))
        host.frame.size = NSSize(width: host.fittingSize.width, height: titlebar > 0 ? titlebar : 28)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.identifier = Self.devMark
        accessory.view = host
        accessory.layoutAttribute = .trailing
        addTitlebarAccessoryViewController(accessory)
    }

    private static let devMark = NSUserInterfaceItemIdentifier("devMark")
}

extension View {
    /// Marks the window showing this view in Archiviste Dev (see `NSWindow.markDev`).
    func devMark() -> some View {
        background { if Release.isDevBuild { DevMarker() } }
    }
}

private struct DevMarker: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.markDev()
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}
}

/// An orange dot at the top right of the menu bar icon. A view over the button, not drawn into
/// its image: the image stays a template, which macOS colours for a light or dark menu bar.
final class DevDot: NSView {
    override func draw(_: NSRect) {
        NSColor.systemOrange.setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }

    /// Lets clicks and drops through to the button.
    override func hitTest(_: NSPoint) -> NSView? { nil }

    /// Adds the dot to `button` in Archiviste Dev; it stays as the image changes.
    static func add(to button: NSButton) {
        guard Release.isDevBuild else { return }
        let dot = DevDot()
        dot.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(dot)
        button.setAccessibilityLabel("Archiviste Dev")
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),
            dot.centerXAnchor.constraint(equalTo: button.centerXAnchor, constant: 8),
            dot.centerYAnchor.constraint(equalTo: button.centerYAnchor, constant: -6),
        ])
    }
}
