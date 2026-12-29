// Licensed under GPL-3.0. See LICENSE.
//
//  BrowserWindowState+macOS.swift
//  Nook
//
//  The AppKit half of BrowserWindowState: typed accessors over the shared class's storage.
//

import AppKit
import NookWeb

extension NSWindow: WindowHandle {
    /// In full screen the frame is the screen's, so the saved one is kept, on this display.
    public func frameToSave(replacing saved: String?) -> String? {
        guard isFullScreen else { return NSStringFromRect(frame) }
        guard let saved, let screen else { return saved }
        return NSStringFromRect(NSRectFromString(saved).moved(onto: screen.frame, visible: screen.visibleFrame))
    }

    public func applyFrame(_ rectString: String) {
        let rect = NSRectFromString(rectString)
        guard rect.width > 0, rect.height > 0 else { return }
        // Two hops: the window restores its autosaved frame asynchronously after its own setup,
        // and would otherwise overwrite this one.
        DispatchQueue.main.async {
            DispatchQueue.main.async { [weak self] in
                self?.setFrame(rect, display: true)
            }
        }
    }

    public var isFullScreen: Bool { styleMask.contains(.fullScreen) }

    public func enterFullScreen() {
        // Same two hops as applyFrame, so this follows it.
        DispatchQueue.main.async {
            DispatchQueue.main.async { [weak self] in self?.tryFullScreen(attempts: 20) }
        }
    }

    /// macOS ignores the request while another window is on its way in, so ask again.
    private func tryFullScreen(attempts: Int) {
        guard attempts > 0, isVisible, !isFullScreen else { return }
        toggleFullScreen(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.tryFullScreen(attempts: attempts - 1)
        }
    }

    public func bringToFront() { makeKeyAndOrderFront(nil) }
}

extension BrowserWindowState {
    /// Reference to the actual NSWindow for this window state
    var window: NSWindow? {
        get { windowHandle as? NSWindow }
        set { windowHandle = newValue }
    }

    var sidebarPiPController: SidebarPiPController? {
        get { sidebarPiPStorage as? SidebarPiPController }
        set { sidebarPiPStorage = newValue }
    }

    /// Reference to this window's CommandPalette for global shortcuts
    var commandPalette: CommandPalette? {
        get { commandPaletteStorage as? CommandPalette }
        set { commandPaletteStorage = newValue }
    }

    /// Shortcut conflict info for this window's toast
    var shortcutConflictInfo: ShortcutConflictInfo? {
        get { shortcutConflictStorage as? ShortcutConflictInfo }
        set { shortcutConflictStorage = newValue }
    }
}
