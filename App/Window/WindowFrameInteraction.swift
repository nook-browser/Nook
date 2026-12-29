// Licensed under GPL-3.0. See LICENSE.
import AppKit

/// An event surface placed only over decorative window chrome, behind the browser's controls.
/// It owns no event monitor, so page and control events never travel through this handler.
@MainActor
final class WindowFrameInteractionView: NSView {
    var beginDrag: (() -> String?)?
    var endDrag: ((String) -> Void)?
    var clickAction: (() -> Void)?
    private var press: NSEvent?
    private var didDrag = false
    private var systemHandlesPress = false
    var doubleClickActionProvider: () -> String = { WindowFrameInteractionView.doubleClickAction() }
    private static let framesBeforeFill = NSMapTable<NSWindow, NSValue>.weakToStrongObjects()
    private let passthrough = ScrollPassthrough()

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        passthrough.isPassing ? nil : super.hitTest(point)
    }

    /// Only the palette's backdrop, the one with a click action, covers content that scrolls.
    override func scrollWheel(with event: NSEvent) {
        if clickAction == nil || !passthrough.forward(event, from: self) {
            super.scrollWheel(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        press = event
        didDrag = false
        // Asked now: by the release macOS may have resized the window already.
        systemHandlesPress = window.map { Self.systemHandlesDoubleClick(event, in: $0) } ?? false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press, let window, event.window === window, !didDrag,
              hypot(event.locationInWindow.x - press.locationInWindow.x,
                    event.locationInWindow.y - press.locationInWindow.y) >= 3 else { return }
        // Once movement exceeds the threshold this press is no longer a click, even if
        // another drag owns the lock and prevents us from moving the window.
        didDrag = true
        let owner: String?
        if let beginDrag {
            guard let acquired = beginDrag() else { return }
            owner = acquired
        } else { owner = nil }
        defer { if let owner { endDrag?(owner) } }
        // A drag of a full-screen window moves it off its space and blanks the display it left.
        guard !window.styleMask.contains(.fullScreen) else { return }
        window.performDrag(with: press)
    }

    override func mouseUp(with event: NSEvent) {
        defer { press = nil; didDrag = false }
        guard press != nil, !didDrag,
              let window, event.window === window else { return }
        if event.clickCount == 2 {
            guard !systemHandlesPress else { return }
            performDoubleClick(in: window, action: doubleClickActionProvider())
        } else {
            clickAction?()
        }
    }

    /// macOS 27 acts on a double-click anywhere in the title band, whatever view is under it, and
    /// acting here too would undo it.
    static func systemHandlesDoubleClick(_ event: NSEvent, in window: NSWindow) -> Bool {
        event.locationInWindow.y >= window.contentLayoutRect.maxY
            && window.contentView?.superview?.gestureRecognizers.contains {
                $0.action == NSSelectorFromString("_handleTitledFrameDoubleClickGesture:")
            } == true
    }

    static func doubleClickAction(defaults: UserDefaults = .standard) -> String {
        if let action = defaults.string(forKey: "AppleActionOnDoubleClick") { return action }
        return defaults.bool(forKey: "AppleMiniaturizeOnDoubleClick") ? "Minimize" : "Zoom"
    }

    func performDoubleClick(in window: NSWindow, action: String) {
        guard !window.styleMask.contains(.fullScreen) else { return }
        switch action.lowercased() {
        case "minimize", "miniaturize": window.performMiniaturize(nil)
        case "none": break
        case "fill":
            guard window.styleMask.contains(.resizable), let screen = window.screen else { return }
            if let previous = Self.framesBeforeFill.object(forKey: window), window.frame == screen.visibleFrame {
                window.setFrame(previous.rectValue, display: true, animate: true)
                Self.framesBeforeFill.removeObject(forKey: window)
            } else {
                Self.framesBeforeFill.setObject(NSValue(rect: window.frame), forKey: window)
                window.setFrame(screen.visibleFrame, display: true, animate: true)
            }
        case "zoom", "maximize": window.performZoom(nil)
        default: break
        }
    }
}

extension NSRect {
    /// This frame when its center is on `screen`, else the same size (or what fits) centered there.
    func moved(onto screen: NSRect, visible: NSRect) -> NSRect {
        guard !screen.contains(NSPoint(x: midX, y: midY)) else { return self }
        let size = NSSize(width: min(width, visible.width), height: min(height, visible.height))
        return NSRect(x: (visible.midX - size.width / 2).rounded(), y: (visible.midY - size.height / 2).rounded(),
                      width: size.width, height: size.height)
    }
}
