import SwiftUI
import AppKit

class BezelSelectorWindowController: NSWindowController, NSWindowDelegate {

    init(rom: ROM, systemID: String, library: ROMLibrary, onBezelSelected: ((String) -> Void)? = nil) {
        let contentRect = NSRect(x: 0, y: 0, width: 800, height: 550)
        let window = NSWindow(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        let hostingView = NSHostingView(
            rootView: BezelSelectorSheet(
                rom: rom,
                systemID: systemID,
                onBezelSelected: onBezelSelected,
                onClose: { [weak window] in window?.performClose(nil) }
            )
                .environmentObject(library)
                .menuIconsAlwaysVisible()
        )
        window.center()
        window.title = "\(LocalizationManager.shared.localized("bezel.selectBezelFor")) \(rom.displayName)"
        window.minSize = NSSize(width: 700, height: 500)
        window.contentView = hostingView

        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
