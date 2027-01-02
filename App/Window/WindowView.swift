// Licensed under GPL-3.0. See LICENSE.
//
//  WindowView.swift
//  Nook
//
//  Created by Maciek Bagiński on 30/07/2025.
//  Updated by Aether Aurelia on 15/11/2025.
//

import AppKit
import SwiftUI
import NookDesign
import NookTabsCore
import NookWeb
import NookUI

/// Main window view that orchestrates the browser UI layout
struct WindowView: View {
    @EnvironmentObject var browserManager: BrowserManager
    @Environment(TabsController.self) private var tabs
    @Environment(BrowserWindowState.self) private var windowState
    @Environment(CommandPalette.self) private var commandPalette
    @Environment(WindowRegistry.self) private var windowRegistry
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(AIService.self) private var aiService
    @Environment(TabOrganizerManager.self) private var tabOrganizerManager
    @Environment(\.nookSettings) var nookSettings
    @Environment(\.openSettings) private var openSettings
    @StateObject private var hoverSidebarManager = HoverSidebarManager()
    @Environment(\.colorScheme) var colorScheme

    var body: some View {
        ZStack {
            WindowBackground()
                .contextMenu {
                    Button("Space Settings...") {
                        SettingsNavigation.shared.currentSettingsTab = .spaces
                        openSettings()
                    }
                    .disabled(windowState.spaceID.flatMap { tabs.space($0) } == nil)
                }

            // The library sits on the window background; the browser slides off it, as in Arc.
            // In its own view, so a swipe re-renders the push and not this whole window.
            // The window buttons sit in the sidebar's header, so they come and go with it, and
            // with the library while it is out (the container knows how far that is).
            LibraryPushContainer(lightsVisible: windowButtonsVisible) {
                SidebarWebViewStack()
            }
            .environmentObject(browserManager)
            .environment(windowState)

            // Hover-reveal Sidebar overlay (slides in over web content)
            SidebarHoverOverlayView()
                .environmentObject(hoverSidebarManager)
                .environment(windowState)

            CommandPaletteView()
            DialogView()

            // Peek overlay for external link previews
            PeekOverlayView()

            // Find bar - always rendered (24/7), visibility controlled via opacity
            FindBarView(findManager: browserManager.findManager)
                .zIndex(10000)

        }

        .overlayPreferenceValue(DownloadsButtonAnchorKey.self) { anchor in
            DownloadFlightOverlay(target: anchor)
                .zIndex(8000)
        }
        // In-window, not a panel; see ExtensionLibraryOverlay.
        .overlayPreferenceValue(ExtensionLibraryAnchorKey.self) { anchor in
            ExtensionLibraryOverlay(anchor: anchor)
                .zIndex(9000)
        }
        .overlay { BoostOverlay().zIndex(9500) }
        // Control-Tab's card of recent tabs.
        .overlay {
            TabSwitcherOverlay()
                .environment(windowState)
                .environment(tabs)
                .animation(NookDesign.Motion.quick, value: windowState.tabSwitcher == nil)
                .zIndex(9700)
        }
        // A download opened in place, in the window that is in front.
        .overlay {
            if let download = browserManager.downloadManager.previewing,
               windowRegistry.activeWindowId == windowState.id {
                DownloadPreviewOverlay(downloads: browserManager.downloadManager, download: download)
                    .zIndex(9600)
            }
        }

        .overlayPreferenceValue(FavoritePreviewAnchorKey.self) { anchor in
            FavoritePreviewOverlay(anchor: anchor)
                .zIndex(7000)
        }
        // System notification toasts - top trailing corner
        .overlay(alignment: .topTrailing) {
            VStack(spacing: 8) {
                // Tab closure toast
                if browserManager.showTabClosureToast && browserManager.tabClosureToastCount > 0 {
                    TabClosureToast()
                }

                // One-time iCloud sync offer
                if browserManager.showSyncOfferToast {
                    SyncOfferToast(
                        onTurnOn: {
                            browserManager.nookSettings?.syncEnabled = true
                            browserManager.tabs.syncEngine?.start()
                            browserManager.showSyncOfferToast = false
                        },
                        onDismiss: { browserManager.showSyncOfferToast = false }
                    )
                }

                // Tidy Downloads rename, in the window it started from
                if let tidied = browserManager.downloadManager.lastTidied,
                   windowRegistry.activeWindowId == windowState.id {
                    TidyDownloadToast(download: tidied, downloads: browserManager.downloadManager)
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topTrailing)))
                }

                // Copy URL toast
                if windowState.isShowingCopyURLToast {
                    CopyURLToast(title: windowState.copyToastText)
                        .environment(windowState)
                }
                
                let opened = windowState.backgroundOpened.filter { browserManager.tabs.item($0) != nil }
                if let id = opened.last, !hoverSidebarManager.isOverlayVisible,
                   let item = browserManager.tabs.item(id) {
                    BackgroundTabToast(
                        item: item, title: browserManager.tabs.title(for: item),
                        count: opened.count
                    ) {
                        browserManager.tabs.select(id, in: windowState)
                        windowState.backgroundOpened = []
                    }
                }

                // Shortcut conflict toast
                if windowState.isShowingShortcutConflictToast,
                   let conflictInfo = windowState.shortcutConflictInfo
                {
                    ShortcutConflictToast(
                        shortcut: conflictInfo.keyCombination.displayString,
                        websiteName: conflictInfo.websiteName,
                        nookActionName: conflictInfo.nookActionName
                    )
                        .environment(windowState)
                }
            }
            .padding(10)
            // Animate toast insertions/removals
            .animation(.smooth(duration: 0.25), value: browserManager.showTabClosureToast)
            .animation(.smooth(duration: 0.25), value: browserManager.showSyncOfferToast)
            .animation(.smooth(duration: 0.25), value: windowState.isShowingCopyURLToast)
            .animation(.smooth(duration: 0.25), value: browserManager.downloadManager.lastTidied?.id)
            .animation(.smooth(duration: 0.25), value: windowState.isShowingShortcutConflictToast)
            .animation(.smooth(duration: 0.25), value: windowState.backgroundOpened.isEmpty)
        }
        // Zoom control popup - separate from system toasts
        .overlay(alignment: .topTrailing) {
            if browserManager.shouldShowZoomPopup {
                ZoomPopupView(
                    zoomManager: browserManager.zoomManager,
                    onZoomIn: { browserManager.zoomInCurrentTab() },
                    onZoomOut: { browserManager.zoomOutCurrentTab() },
                    onZoomReset: { browserManager.resetZoomCurrentTab() },
                    onDismiss: { browserManager.shouldShowZoomPopup = false }
                )
                .transition(.scale(scale: 0.0, anchor: .top))
                .animation(.spring(response: 0.5, dampingFraction: 0.8), value: browserManager.shouldShowZoomPopup)
                .onTapGesture {
                    browserManager.shouldShowZoomPopup = false
                }
                .padding(10)
            }
        }
        // Lifecycle management
        .onAppear {
            browserManager.openSettingsAction = openSettings
            hoverSidebarManager.attach(browserManager: browserManager)
            hoverSidebarManager.windowRegistry = windowRegistry
            hoverSidebarManager.nookSettings = nookSettings
            hoverSidebarManager.start()
            applyAccent(spaceAccentHex)
        }
        .onDisappear {
            hoverSidebarManager.stop()
        }
        // Handle shortcut conflict notifications
        .onReceive(NotificationCenter.default.publisher(for: .shortcutConflictDetected)) { notification in
            if let conflictInfo = notification.userInfo?["conflictInfo"] as? ShortcutConflictInfo,
               conflictInfo.windowId == windowState.id {
                windowState.shortcutConflictInfo = conflictInfo
                windowState.isShowingShortcutConflictToast = true
                
                // Auto-dismiss after 1.5 seconds (slightly longer than the 1s timeout)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    if windowState.shortcutConflictInfo?.timestamp == conflictInfo.timestamp {
                        windowState.isShowingShortcutConflictToast = false
                    }
                }
            }
        }
        // Handle shortcut conflict dismissal
        .onReceive(NotificationCenter.default.publisher(for: .shortcutConflictDismissed)) { notification in
            if let windowId = notification.userInfo?["windowId"] as? UUID,
               windowId == windowState.id {
                windowState.isShowingShortcutConflictToast = false
            }
        }
        // The app-wide accent follows the active window's space.
        // Keep the shared accent available to controls outside this window.
        .onChange(of: spaceAccentHex) { _, hex in applyAccent(hex) }
        .onChange(of: windowRegistry.activeWindowId) { _, _ in applyAccent(spaceAccentHex) }
        // Handle organize tabs notification from keyboard shortcut manager
        .onReceive(NotificationCenter.default.publisher(for: .organizeTabsRequested)) { _ in
            guard windowRegistry.activeWindow?.id == windowState.id,
                  let spaceID = windowState.spaceID else { return }
            Task {
                await tabOrganizerManager.organizeTabs(in: spaceID, using: tabs)
            }
        }
        .environmentObject(browserManager)
        .environmentObject(browserManager.gradientColorManager)
        .environmentObject(browserManager.splitManager)
        .environmentObject(hoverSidebarManager)
        .preferredColorScheme(resolvedColorScheme)
        .environment(\.nookUsesDefaultSpaceTheme, spaceTheme == nil)
    }

    /// Accent of the space this window shows; nil for private windows, which keep their own look.
    private var spaceAccentHex: String? {
        guard !windowState.isIncognito, let spaceID = windowState.spaceID else { return nil }
        return tabs.space(spaceID)?.accentHex
    }

    /// The space's Edit Theme Color theme. Private windows and the Agent space never take one.
    private var spaceTheme: SpaceTheme? {
        guard !windowState.isIncognito else { return nil }
        if let draft = windowState.spaceDraftTheme { return draft }
        guard !showsAgentSpace, let spaceID = windowState.spaceID else { return nil }
        return tabs.space(spaceID)?.theme
    }

    private func applyAccent(_ hex: String?) {
        guard let hex, windowRegistry.activeWindowId == windowState.id else { return }
        browserManager.gradientColorManager.setImmediate(SpaceGradient.accent(hex: hex))
    }

    private var resolvedColorScheme: ColorScheme? {
        switch nookSettings.appearanceMode {
        case .light: return .light
        case .dark: return .dark
        case .system: return nil  // Follow system appearance
        }
    }

    private var showsAgentSpace: Bool {
        windowState.spaceID != nil && windowState.spaceID == tabs.agentSpaceID
    }

    private var windowButtonsVisible: Bool {
        windowState.isSidebarVisible || hoverSidebarManager.isOverlayVisible
    }

    // MARK: - Layout Components

    @ViewBuilder
    private func WindowBackground() -> some View {
        // Private windows keep the neutral incognito accent, never the space's color.
        let accent = windowState.isIncognito
            ? SpaceGradient.incognito.primaryColor
            : spaceAccentHex.map { SpaceGradient.accent(hex: $0).primaryColor } ?? SpaceGradient.default.primaryColor
        let isActive = windowRegistry.activeWindowId == windowState.id

        SpaceChromeBackground(theme: spaceTheme, accent: accent, isActive: isActive)
            .spaceThemeAppearance(spaceTheme)
            .animation(NookDesign.Motion.standard, value: windowState.spaceID)
            .animation(NookDesign.Motion.standard, value: windowState.spaceDraftTheme == nil)
            // Private windows tint all chrome so they are never mistaken for a regular window.
            .overlay(windowState.isIncognito ? NookDesign.Surface.privateTint : Color.clear)
            // So is the Agent space, with its fixed gradient.
            .overlay(Rectangle().fill(NookDesign.Surface.agentGradient).opacity(showsAgentSpace && windowState.spaceDraftTheme == nil ? NookDesign.Surface.agentChromeOpacity : 0))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .backgroundDraggable()
            .environment(windowState)
            .animation(NookDesign.Motion.standard, value: isActive)
    }

    @ViewBuilder
    private func SidebarWebViewStack() -> some View {
        let aiVisible = windowState.isSidebarAIChatVisible
        let aiAppearsOnTrailingEdge = nookSettings.sidebarPosition == .left
        let sidebarVisible = windowState.isSidebarVisible
        let sidebarOnRight = nookSettings.sidebarPosition == .right
        let sidebarOnLeft = nookSettings.sidebarPosition == .left
        let bordered = !nookSettings.hideWebContentBorder

        HStack(spacing: 0) {
            if aiAppearsOnTrailingEdge {
                SpacesSidebar()
                    .zIndex(10)
                WebContent()
                if aiVisible {
                    AISidebar()
                }
            } else {
                if aiVisible {
                    AISidebar()
                }
                WebContent()
                SpacesSidebar()
                    .zIndex(10)
            }
        }
        // Apply padding similar to regular sidebar: remove padding when sidebar/AI is visible on that side
        // When sidebar is on left, AI appears on right (trailing); when sidebar is on right, AI appears on left (leading)
        .padding(.trailing, !bordered || (sidebarVisible && sidebarOnRight) || (aiVisible && sidebarOnLeft) ? 0 : NookDesign.Chrome.pageInset)
        .padding(.leading, !bordered || (sidebarVisible && sidebarOnLeft) || (aiVisible && sidebarOnRight) ? 0 : NookDesign.Chrome.pageInset)
    }

    @ViewBuilder
    private func SpacesSidebar() -> some View {
        if windowState.isSidebarVisible {
            SpacesSideBarView()
                .environment(\.nookBaseColorScheme, systemColorScheme)
                .spaceThemeAppearance(spaceTheme)
                // Becomes its column in the library as the library comes out, as in Arc.
                .modifier(LibraryFade())
                .scrollIndicators(windowState.isSidebarResizeHovered ? .hidden : .automatic)
                .frame(width: windowState.sidebarWidth)
                .overlay(alignment: nookSettings.sidebarPosition == .left ? .trailing : .leading) {
                    // The expanded address panel extends across this edge. Suspend the
                    // native resize target so it cannot paint or steal clicks over the panel.
                    if !windowState.isAddressEditing {
                        SidebarResizeView()
                            .frame(maxHeight: .infinity)
                            .environmentObject(browserManager)
                            .environment(windowState)
                    }
                }
                .environmentObject(browserManager)
                .environment(windowState)
                .environment(commandPalette)
                .environmentObject(browserManager.gradientColorManager)
        }
    }

    @ViewBuilder
    private func WebContent() -> some View {
        let cornerRadius = NookDesign.Radius.page
        let hasTopBar = nookSettings.topBarAddressView
        let bordered = !nookSettings.hideWebContentBorder
        // With the sidebar on the right, the window buttons sit over the first bar above the page.
        let underButtons = nookSettings.sidebarPosition == .right && windowButtonsVisible && !windowState.isSidebarAIChatVisible
        let buttonsInset = underButtons
            ? NookDesign.SidebarChrome.trafficLightsInset - (bordered ? NookDesign.Chrome.pageInset : 0) : 0

        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                if bordered {
                    WebsiteLoadingIndicator()
                        .zIndex(3000)
                }

                VStack(spacing: 0) {
                if hasTopBar {
                    TopBarView(leadingInset: buttonsInset)
                        .environmentObject(browserManager)
                        .environment(windowState)
                        .zIndex(2500)
                }

                // Developer Mode on this site: Arc's address and tools bar over the page.
                if browserManager.showsDeveloperBar(in: windowState),
                   let session = browserManager.tabs.selectedSession(in: windowState) {
                    DeveloperBar(session: session, leadingInset: hasTopBar ? 0 : buttonsInset)
                        .environmentObject(browserManager)
                        .environment(windowState)
                        .clipShape(UnevenRoundedRectangle(
                            topLeadingRadius: hasTopBar ? 0 : cornerRadius, bottomLeadingRadius: 0,
                            bottomTrailingRadius: 0, topTrailingRadius: hasTopBar ? 0 : cornerRadius, style: .continuous))
                        .zIndex(2400)
                }

                WebsiteView()
                    .zIndex(2000)
                    .overlay(alignment: .topTrailing) {
                        if windowState.isPortraitCaptureVisible,
                           let session = browserManager.tabs.selectedSession(in: windowState) {
                            PortraitCaptureView(session: session)
                                .environmentObject(browserManager)
                                .environment(windowState)
                                .padding(NookDesign.Spacing.md)
                                .transition(.scale(scale: 0.92, anchor: .topTrailing).combined(with: .opacity))
                                .zIndex(2600)
                        }
                    }
                }
                // The loading indicator sits in the window's top inset, outside the frame
                // whose edges cast the shadow.
                .nookWebPageShadow(in: NookDesign.Radius.shape(cornerRadius), enabled: bordered)
            }

            // No inset to sit in, so it floats over the page's top edge.
            if !bordered {
                WebsiteLoadingIndicator()
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if aiService.isExecutingTools {
                ToolExecutionGlowView()
                    .transition(.opacity.animation(.easeInOut(duration: 0.3)))
                    .allowsHitTesting(false)
            }
        }
        .padding(.bottom, bordered ? NookDesign.Chrome.pageInset : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func AISidebar() -> some View {
        let handleAlignment: Alignment = nookSettings.sidebarPosition == .left ? .leading : .trailing
        
        DevPanelColumn()
            .frame(width: windowState.aiSidebarWidth)
            // On the left it starts below the window buttons, as the tab sidebar does there.
            .padding(.top, nookSettings.sidebarPosition == .right ? NookDesign.Spacing.sidebarTop : 0)
            .overlay(alignment: handleAlignment) {
                AISidebarResizeView()
                    .frame(maxHeight: .infinity)
                    .environmentObject(browserManager)
                    .environment(windowState)
            }
            .transition(
                .move(edge: nookSettings.sidebarPosition == .left ? .trailing : .leading)
                .combined(with: .opacity)
            )
            .environmentObject(browserManager)
            .environment(windowState)
            .environment(nookSettings)
    }

    private func websiteColumnClipShape(cornerRadius: CGFloat, hasTopBar: Bool) -> AnyShape {
        if hasTopBar {
            return AnyShape(UnevenRoundedRectangle(
                topLeadingRadius: 0,
                bottomLeadingRadius: cornerRadius,
                bottomTrailingRadius: cornerRadius,
                topTrailingRadius: 0,
                style: .continuous
            ))
        } else {
            return AnyShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }
}

struct TrafficLights: NSViewRepresentable, Animatable {
    let visible: Bool
    /// Fades them with whatever they belong to at the moment (the sidebar, then the library).
    var alpha: CGFloat = 1

    /// So the library's spring fades them frame by frame instead of jumping at the end.
    var animatableData: CGFloat {
        get { alpha }
        set { alpha = newValue }
    }

    func makeNSView(context: Context) -> TrafficLightsView { TrafficLightsView() }
    func updateNSView(_ view: TrafficLightsView, context: Context) {
        view.visible = visible
        view.alpha = alpha
    }
}

/// The only code that shows or hides the window buttons. Leaving full screen paints a frame with
/// them at the bare inset before the toolbar is back, so they stay hidden until the exit ends.
final class TrafficLightsView: NSView {
    var visible = true {
        didSet { if visible != oldValue { apply() } }
    }
    var alpha: CGFloat = 1 {
        didSet {
            guard alpha != oldValue else { return }
            for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                window?.standardWindowButton(type)?.alphaValue = alpha
            }
        }
    }
    private var exitingFullScreen = false
    private var observers: [any NSObjectProtocol] = []

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        guard let window else { return }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSWindow.willExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setExiting(true) }
            },
            center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setExiting(false) }
            },
        ]
        apply()
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    private func setExiting(_ exiting: Bool) {
        exitingFullScreen = exiting
        apply()
    }

    private func apply() {
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window?.standardWindowButton(type)?.isHidden = !visible || exitingFullScreen
            window?.standardWindowButton(type)?.alphaValue = alpha
        }
    }
}
