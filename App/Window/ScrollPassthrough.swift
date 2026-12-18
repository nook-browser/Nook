// Licensed under GPL-3.0. See LICENSE.
import AppKit

/// Hands an overlay's scroll events to the view under it. A gesture stays with the view it began
/// over. While `isPassing`, the overlay's `hitTest` returns nil, so this lookup and those of any
/// overlay further down the hand-off see past it.
@MainActor
final class ScrollPassthrough {
    private(set) var isPassing = false
    private weak var target: NSView?

    @discardableResult
    func forward(_ event: NSEvent, from overlay: NSView) -> Bool {
        isPassing = true
        defer { isPassing = false }

        let gestureBegins = event.phase.contains(.began) || event.phase.contains(.mayBegin)
        let isWheel = event.phase.isEmpty && event.momentumPhase.isEmpty

        if gestureBegins || isWheel || target == nil {
            target = view(beneath: overlay, at: event)
        }

        guard let target else {
            return false
        }

        target.scrollWheel(with: event)
        return true
    }

    private func view(beneath overlay: NSView, at event: NSEvent) -> NSView? {
        guard let content = overlay.window?.contentView else {
            return nil
        }

        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        let view = content.hitTest(point)

        return view === overlay ? nil : view
    }
}
