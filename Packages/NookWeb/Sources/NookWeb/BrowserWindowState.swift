// Licensed under GPL-3.0. See LICENSE.
//
//  BrowserWindowState.swift
//  NookWeb
//
//  Created by Jonathan Caudill on 12/09/2024.
//

import Foundation
import OSLog
import NookTabsCore
import SwiftUI

/// The platform window behind a `BrowserWindowState`. AppKit's `NSWindow` conforms in the app.
@MainActor
public protocol WindowHandle: AnyObject {
    /// The frame to reopen at, given the one saved before, as a string the same platform can
    /// parse back (`NSStringFromRect` on macOS).
    func frameToSave(replacing saved: String?) -> String?
    func applyFrame(_ rectString: String)
    var isFullScreen: Bool { get }
    func enterFullScreen()
    func bringToFront()
}

/// Represents the state of a single browser window, allowing multiple windows
/// to have independent tab selections and UI states while sharing the same tab data.
@MainActor
@Observable
public class BrowserWindowState {
    /// Unique identifier for this window instance
    public let id: UUID

    /// Sidebar width for this window
    public var sidebarWidth: CGFloat = SidebarWidth.standard
    public var isSidebarResizeHovered = false
    public var isAddressEditing = false

    /// Last non-zero sidebar width so we can restore when toggling visibility
    public var savedSidebarWidth: CGFloat = SidebarWidth.standard

    /// Width for the AI assistant sidebar when visible
    public var aiSidebarWidth: CGFloat = 350

    /// Usable width for sidebar content (excludes padding)
    public var sidebarContentWidth: CGFloat = 234

    /// Whether the sidebar is visible in this window
    public var isSidebarVisible: Bool = true

    /// Whether the sidebar menu is visible in this window
    public var isSidebarMenuVisible: Bool = false

    /// The theme of the space being made while the sidebar's Create a Space flow is open, nil
    /// otherwise. The window shows it as a preview before the space exists.
    public var spaceDraftTheme: SpaceTheme?

    /// How far the library has been pulled open by a swipe in progress, in points; nil while no
    /// swipe drives it and `isSidebarMenuVisible` alone says where it sits.
    public var libraryDrag: CGFloat?

    /// Whether the Portrait capture card (a framed screenshot of the page) is open.
    public var isPortraitCaptureVisible: Bool = false

    /// The Control-Tab switcher while it is open over this window.
    public var tabSwitcher: TabSwitcherState?

    /// Whether the full History page covers the web content (Cmd-Y), as Arc's history tab does.
    public var isHistoryPageVisible: Bool = false

    public func closeHistoryPage() {
        if isHistoryPageVisible { isHistoryPageVisible = false }
    }

    /// The selected tab in the sidebar menu (history or downloads)
    public var sidebarMenuSelectedTab: SidebarMenuTab = .history

    /// Whether the AI chat panel is visible in this window
    public var isSidebarAIChatVisible: Bool = false

    /// The right column's tab while Developer Mode is on. The column is the AI chat otherwise.
    public var devPanelTab: DevPanelTab = .agent
    /// Text a pick or Send to Agent put in the Agent tab's compose box; the chat takes it and clears it.
    public var agentDraft: String?

    /// Whether the extension library panel is visible in this window
    public var isExtensionLibraryVisible: Bool = false

    /// Whether the Boost panel for the selected page is open in this window
    public var isBoostPanelVisible: Bool = false

    // MARK: - App-side objects
    //
    // Typed accessors live in the app (`BrowserWindowState+macOS.swift`); the storage is here so
    // one window state carries them. Observed storage keeps views that read the typed accessor
    // updating; `@ObservationIgnored` storage is for references nothing renders from.

    /// Read inside the sidebar's PiP view body, so it stays observed.
    public var sidebarPiPStorage: Any?
    @ObservationIgnored public weak var commandPaletteStorage: AnyObject?
    /// Read inside the toast view body, so it stays observed.
    public var shortcutConflictStorage: Any?

    /// Frame of the URL bar within this window
    public var urlBarFrame: CGRect = .zero

    /// Toast info for this window
    var toastInfo: WindowToastInfo?

    /// Presentation flag for the copy URL toast
    public var isShowingCopyURLToast: Bool = false
    /// Replaces the copy toast's text for one showing; nil is the URL wording.
    public var copyToastText: String?

    /// Tabs opened in the background while the sidebar was hidden; non-empty shows the toast.
    public var backgroundOpened: [UUID] = []

    /// Presentation flag for the shortcut conflict toast
    public var isShowingShortcutConflictToast: Bool = false

    /// Compositor version counter for this window (incremented when tab ownership changes)
    public var compositorVersion: Int = 0

    /// The sidebar tab row the pointer is over, for middle-click to close.
    /// Observation-ignored on purpose: this changes on every hover and nothing
    /// renders from it, so tracking it would invalidate views for nothing.
    @ObservationIgnored public var hoveredItemID: UUID?

    /// Sidebar views under the pointer, for the mouse back and forward buttons to switch spaces.
    /// A count, since the hover overlay and the docked sidebar briefly overlap when one replaces
    /// the other. Observation-ignored for the same reason as `hoveredItemID`.
    @ObservationIgnored public var sidebarHoverCount = 0
    public var isSidebarHovered: Bool { sidebarHoverCount > 0 }

    /// The platform window, set by the app once it exists.
    @ObservationIgnored public weak var windowHandle: WindowHandle? {
        didSet { applyPendingFrame() }
    }

    /// Saved frame to apply once the platform window exists.
    @ObservationIgnored var pendingFrame: String?
    /// Whether the saved window was in full screen, applied with `pendingFrame`.
    @ObservationIgnored var pendingFullScreen = false

    /// Applies `pendingFrame` after the window's own setup, which restores the autosaved frame
    /// asynchronously and would otherwise overwrite the saved one.
    func applyPendingFrame() {
        guard let handle = windowHandle else { return }
        // The frame first: it is the size the window has once it leaves full screen.
        if let frame = pendingFrame { handle.applyFrame(frame) }
        if pendingFullScreen { handle.enterFullScreen() }
        pendingFrame = nil
        pendingFullScreen = false
    }

    // MARK: - Incognito/Ephemeral State

    /// Whether this window is an incognito/private browsing window
    public var isIncognito: Bool = false

    /// The ephemeral, non-persistent data store this incognito window's pages use.
    /// Only set when isIncognito is true.
    public var ephemeralProfile: Profile?
    /// A private window's extension set, that of the window it was opened from. Nil is the default.
    @ObservationIgnored public var privateExtensionSetID: UUID?

    /// Whether the download warning has been shown in this incognito session
    var hasShownDownloadWarning: Bool = false

    // MARK: - Tab Model (TabsController)

    /// The space this window shows.
    public var spaceID: UUID?

    /// While a swipe moves the space pages: the spaces either side of it and how far it is between them.
    public var spaceSwipe: SpaceSwipe?

    /// The selected item per space in this window.
    var selectedItemBySpace: [UUID: UUID] = [:]

    /// Items this window selected in each space, most recent last. Closing the selected item
    /// returns to the one before it. In memory only.
    var recentItemsBySpace: [UUID: [UUID]] = [:]

    /// Spaces whose last open tab was closed in this window. Returning to one shows the empty
    /// space instead of selecting its first tab. In memory only.
    var emptiedSpaces: Set<UUID> = []

    /// The selected item in the current space. There is no global current tab.
    public var selectedItemID: UUID? {
        spaceID.flatMap { selectedItemBySpace[$0] }
    }

    /// The tab the person sees chosen: none while the History page covers it.
    public var shownItemID: UUID? { isHistoryPageVisible ? nil : selectedItemID }

    /// Tab rows picked with Cmd-click or Shift-click. Never saved.
    public var multiSelection = TabSelection()

    /// The split pair shown in this window, if any.
    public var split: SplitRecord?

    /// A private window's in-memory tree: one temporary space. Never saved. nil for regular windows.
    public var privateTree: TabTree?

    /// Live pages of a private window, by item id.
    var privateSessions: [UUID: PageSession] = [:]

    /// A private window's reopen-closed history, newest last. Memory only.
    var privateClosed: [ClosedEntry] = []

    public init(id: UUID = UUID()) {
        self.id = id
    }

    /// Increment the compositor version to trigger UI updates
    public func refreshCompositor() {
        compositorVersion += 1
    }

    /// Open `TabSwitch` signpost: from a selection to its page sitting in the window.
    @ObservationIgnored private var tabSwitch: OSSignpostIntervalState?

    public func beginTabSwitch() {
        endTabSwitch()
        tabSwitch = BrowserPerformance.signposter.beginInterval("TabSwitch")
    }

    public func endTabSwitch() {
        guard let tabSwitch else { return }
        BrowserPerformance.signposter.endInterval("TabSwitch", tabSwitch)
        self.tabSwitch = nil
    }
}

/// The sidebar menu's tabs. The app aliases its own `Tabs` to this.
public enum SidebarMenuTab: Hashable, Sendable {
    case history
    case downloads
    case devices
    case spaces
    case archive
}

/// Toast information specific to a window
struct WindowToastInfo: Equatable {
    public let message: String
    public let timestamp: Date
    public let duration: TimeInterval

    public init(message: String, duration: TimeInterval = 2.0) {
        self.message = message
        self.timestamp = Date()
        self.duration = duration
    }
}

/// `progress` of the way from space `from` to space `to`, while a swipe is under way.
public struct SpaceSwipe: Equatable, Sendable {
    public let from: UUID
    public let to: UUID
    public let progress: Double

    public init(from: UUID, to: UUID, progress: Double) {
        self.from = from
        self.to = to
        self.progress = progress
    }
}
