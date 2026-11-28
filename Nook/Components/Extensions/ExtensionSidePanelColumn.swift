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
        let inset = bordered ? NookDesign.Chrome.pageInset : 0
        let onRight = nookSettings.sidebarPosition == .left

        VStack(spacing: 0) {
            // One header per panel: another panel in this column starts without the last one's page colour.
            PanelHeader(panel: panel, cornerRadius: radius, inset: inset)
                .id(panel.documentId)
            PanelPage(panel: panel, cornerRadius: radius)
        }
        .nookWebPageShadow(in: NookDesign.Radius.shape(radius), enabled: bordered)
        // In a narrow window the page gives way first, down to its least width, then the panel.
        .frame(minWidth: 0, maxWidth: width)
        // Top and bottom where the page card's are, and the page's gap on either side.
        .padding(inset)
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

/// The top of the card, as Chrome's side panel has: the extension's icon and name, and Close. Its colour is the page's,
/// as the top bar's is, so the card reads as one piece.
private struct PanelHeader: View {
    let panel: ExtensionSidePanelHost.Panel
    let cornerRadius: CGFloat
    /// How far the card sits from the window's top and sides.
    let inset: CGFloat
    @Environment(BrowserWindowState.self) private var windowState
    @Environment(\.nookSettings) private var nookSettings
    @EnvironmentObject private var hoverManager: HoverSidebarManager
    @Environment(\.colorScheme) private var colorScheme
    @State private var pageColor: NSColor?

    var body: some View {
        let topBar = nookSettings.topBarAddressView
        // With the sidebar on the right the panel is at the window's leading edge, where the window buttons show while
        // the sidebar does.
        let underWindowButtons = nookSettings.sidebarPosition == .right
            && (windowState.isSidebarVisible || hoverManager.isOverlayVisible)
        let favicon = CGSize(width: NookDesign.Size.favicon, height: NookDesign.Size.favicon)
        HStack(spacing: NookDesign.Spacing.md) {
            if let icon = panel.context?.webExtension.icon(for: favicon) {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: favicon.width, height: favicon.height)
                    // The name beside it says the same.
                    .accessibilityHidden(true)
            }
            Text(panel.context?.webExtension.displayName ?? "")
                .font(NookDesign.Font.body)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button("Close", systemImage: "xmark") { ExtensionSidePanelHost.shared.close(panel) }
                .nookIconButtons()
                .help("Close")
        }
        // The icon and the button's glyph sit as far from the card's sides as from its top. Past the window buttons the
        // icon starts as far into the title row as the sidebar's first symbol does.
        .padding(.leading, (underWindowButtons ? NookDesign.SidebarChrome.trafficLightsInset - inset : 0) + NookDesign.Spacing.md)
        .padding(.trailing, NookDesign.Spacing.xxs)
        // As tall as the page's top bar beside it; else centred on the window's title band, where the traffic lights and
        // the sidebar's buttons are, even with the card flush with the window's top.
        .frame(height: topBar ? TopBarMetrics.height : NookDesign.Spacing.sidebarTop - 2 * NookDesign.Chrome.pageInset)
        .padding(.top, topBar ? 0 : NookDesign.Chrome.pageInset - inset)
        .background(pageColor.map { Color(nsColor: $0) } ?? NookDesign.Surface.windowBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(NookDesign.Surface.hairline).frame(height: NookDesign.Size.hairlineWidth)
        }
        .environment(\.colorScheme, pageColor.map { $0.isPerceivedDark ? .dark : .light } ?? colorScheme)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: cornerRadius, topTrailingRadius: cornerRadius, style: .continuous))
        // A system colour, before the page paints, would resolve in the wrong appearance here: only the page's own counts.
        .onReceive(panel.view.publisher(for: \.underPageBackgroundColor)) { pageColor = $0?.type == .componentBased ? $0 : nil }
    }
}

/// The panel's page in a container whose own layer has the corners, as the page's does: a SwiftUI mask or
/// compositing group over a `WKWebView` makes its video flash black. The header has the top ones.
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
        // The bottom ones: the view is not flipped.
        layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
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
        // A handle that goes mid-drag (the panel closed, or a tab without it was selected) never hears `onEnded`.
        .onDisappear {
            startWidth = nil
            DragLockManager.shared.endDrag(ownerID: dragOwner)
        }
    }

    /// The width a drag under way gives, within the panel's range; nil when this handle is not the one dragging.
    private func width(after drag: DragGesture.Value) -> CGFloat? {
        guard let startWidth else { return nil }
        let moved = drag.location.x - drag.startLocation.x
        let range = ExtensionSidePanelColumn.widths
        return min(max(startWidth + (growsLeftward ? -moved : moved), range.lowerBound), range.upperBound)
    }
}
