// Licensed under GPL-3.0. See LICENSE.
//
//  ExtensionSidePanelColumn.swift
//  Nook
//
//  An extension's side panel docked beside the page, on the side the developer column uses: a card
//  like the page's, as wide as the person last dragged it for that extension.
//

import AppKit
import NookDesign
import NookSettings
import NookUI
import NookWeb
import SwiftUI
import WebKit

struct ExtensionSidePanelColumn: View {
    let panel: ExtensionSidePanelHost.Panel
    @Environment(BrowserWindowState.self) private var windowState
    @Environment(\.nookSettings) private var nookSettings

    static let widths: ClosedRange<CGFloat> = 320...640
    private static let defaultWidth: CGFloat = 400
    /// The width last dragged for each extension, in any window: a new window's panel starts there.
    private static let rememberedKey = "ExtensionSidePanelWidths"

    private var width: CGFloat {
        windowState.sidePanelWidths[panel.extensionID]
            ?? (UserDefaults.standard.dictionary(forKey: Self.rememberedKey)?[panel.extensionID] as? Double).map { CGFloat($0) }
            ?? Self.defaultWidth
    }

    var body: some View {
        let bordered = !nookSettings.hideWebContentBorder
        let radius = bordered ? NookDesign.Radius.page : 0
        let onRight = nookSettings.sidebarPosition == .left

        PanelPage(panel: panel, cornerRadius: radius)
            .nookWebPageShadow(in: NookDesign.Radius.shape(radius), enabled: bordered)
            // In a narrow window the page gives way first, down to its least width, then the panel.
            .frame(minWidth: 0, maxWidth: width)
            // Top and bottom where the page card's are, and the page's gap on either side.
            .padding(bordered ? NookDesign.Chrome.pageInset : 0)
            .overlay(alignment: onRight ? .leading : .trailing) {
                PanelResizeHandle(width: width, growsLeftward: onRight) { width, done in
                    windowState.sidePanelWidths[panel.extensionID] = width
                    guard done else { return }
                    var remembered = UserDefaults.standard.dictionary(forKey: Self.rememberedKey) ?? [:]
                    remembered[panel.extensionID] = Double(width)
                    UserDefaults.standard.set(remembered, forKey: Self.rememberedKey)
                }
                .frame(width: NookDesign.Chrome.pageInset)
            }
            .layoutPriority(1)
            .transition(.move(edge: onRight ? .trailing : .leading).combined(with: .opacity))
    }
}

/// The panel's page in a container whose own layer has the corners, as the page's does: a SwiftUI mask or
/// compositing group over a `WKWebView` makes its video flash black.
private struct PanelPage: NSViewRepresentable {
    let panel: ExtensionSidePanelHost.Panel
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> PanelContainer { PanelContainer() }

    func updateNSView(_ container: PanelContainer, context: Context) {
        container.layer?.cornerRadius = cornerRadius
        container.show(panel)
    }
}

private final class PanelContainer: NSView {
    private var panel: ExtensionSidePanelHost.Panel?
    /// Containers made later are newer: a column still sliding out never takes a page back from its successor.
    private static var made = 0
    private let generation: Int

    init() {
        Self.made += 1
        generation = Self.made
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Puts this panel's page in, in place of another's. A page that leaves stays loaded.
    func show(_ panel: ExtensionSidePanelHost.Panel) {
        guard generation >= panel.holder else { return }
        panel.holder = generation
        self.panel = panel
        guard panel.view.superview !== self else { return }
        subviews.forEach { $0.removeFromSuperview() }
        panel.view.frame = bounds
        panel.view.autoresizingMask = [.width, .height]
        addSubview(panel.view)
        ExtensionSidePanelHost.shared.didShow(panel)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        paintBackground()
        if let panel { ExtensionSidePanelHost.shared.didShow(panel) }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paintBackground()
    }

    /// The page's colour until it draws, in the window's appearance.
    private func paintBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
    }
}

/// Dragged at the panel's inner edge, as the developer column's handle is.
private struct PanelResizeHandle: View {
    let width: CGFloat
    let growsLeftward: Bool
    /// The new width, and whether the drag ended.
    let resized: (CGFloat, Bool) -> Void
    @State private var isHovering = false
    @State private var startWidth: CGFloat?
    @State private var dragOwner = UUID().uuidString

    var body: some View {
        ZStack {
            if isHovering || startWidth != nil {
                NookDesign.Radius.shape(NookDesign.Radius.xs)
                    .fill(Color.accentColor)
                    .frame(width: 2)
                    .padding(.vertical, 30)
            }
            Rectangle()
                .fill(Color.clear)
                .padding(.vertical, 30)
                .contentShape(.interaction, .rect)
                .onHoverTracking { hovering in
                    isHovering = hovering
                    if startWidth == nil { (hovering ? NSCursor.resizeLeftRight : NSCursor.arrow).set() }
                }
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .onChanged { value in
                            if startWidth == nil {
                                guard DragLockManager.shared.startDrag(ownerID: dragOwner) else { return }
                                startWidth = width
                                NSCursor.resizeLeftRight.set()
                            }
                            if let new = width(after: value) { resized(new, false) }
                        }
                        .onEnded { value in
                            guard let new = width(after: value) else { return }
                            startWidth = nil
                            DragLockManager.shared.endDrag(ownerID: dragOwner)
                            (isHovering ? NSCursor.resizeLeftRight : NSCursor.arrow).set()
                            resized(new, true)
                        }
                )
        }
        .animation(NookDesign.Motion.quick, value: isHovering || startWidth != nil)
    }

    /// The width a drag under way gives, within the panel's range; nil when this handle is not the one dragging.
    private func width(after drag: DragGesture.Value) -> CGFloat? {
        guard let startWidth else { return nil }
        let moved = drag.location.x - drag.startLocation.x
        let range = ExtensionSidePanelColumn.widths
        return min(max(startWidth + (growsLeftward ? -moved : moved), range.lowerBound), range.upperBound)
    }
}
