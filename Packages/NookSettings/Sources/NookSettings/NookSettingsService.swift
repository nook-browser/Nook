// Licensed under GPL-3.0. See LICENSE.
//
//  NookSettingsService.swift
//  Nook
//
//  Created by Maciek Bagiński on 03/08/2025.
//  Updated by Aether Aurelia on 15/11/2025.
//

import Foundation
import Observation


@MainActor
@Observable
public final class NookSettingsService {
    private let userDefaults = UserDefaults.standard
    private let searchEngineKey = "settings.searchEngine"
    private let tabUnloadTimeoutKey = "settings.tabUnloadTimeout"
    private let tabManagementModeKey = "settings.tabManagementMode"
    private let startupLoadModeKey = "settings.startupLoadMode"
    private let enhancedFingerprintingProtectionKey = "settings.enhancedFingerprintingProtection"
    private let removeTrackingFromLinksKey = "settings.removeTrackingFromLinks"
    private let warnBeforeHTTPKey = "settings.warnBeforeHTTP"
    private let adBlockerEnabledKey = "settings.adBlockerEnabled"
    private let adBlockerWhitelistKey = "settings.adBlockerWhitelist"
    private let adBlockerLastUpdateKey = "settings.adBlockerLastUpdate"
    private let debugToggleUpdateNotificationKey = "settings.debugToggleUpdateNotification"
    private let lastSeenVersionKey = "settings.lastSeenVersion"
    private let askBeforeQuitKey = "settings.askBeforeQuit"
    private let allowNookURLsKey = "settings.allowNookURLs"
    private let sidebarPositionKey = "settings.sidebarPosition"
    private let topBarAddressViewKey = "settings.topBarAddressView"

    private let geminiApiKeyKey = "settings.geminiApiKey"
    private let geminiModelKey = "settings.geminiModel"
    private let showAIAssistantKey = "settings.showAIAssistant"
    private let browserControlServerKey = "settings.browserControlServer"
    private let developerModeKey = "settings.developerMode"
    private let aiProviderKey = "settings.aiProvider"
    private let openRouterApiKeyKey = "settings.openRouterApiKey"
    private let openRouterModelKey = "settings.openRouterModel"
    private let ollamaEndpointKey = "settings.ollamaEndpoint"
    private let ollamaModelKey = "settings.ollamaModel"
    private let webSearchEnabledKey = "settings.webSearchEnabled"
    private let webSearchEngineKey = "settings.webSearchEngine"
    private let webSearchMaxResultsKey = "settings.webSearchMaxResults"
    private let webSearchContextSizeKey = "settings.webSearchContextSize"
    private let showLinkStatusBarKey = "settings.showLinkStatusBar"
    private let favoritePreviewsKey = "settings.favoritePreviews"
    private let archiveAfterKey = "settings.archiveAfter"
    private let themeTranslucencyKey = "settings.themeTranslucency"
    private let searchPageTextInHistoryKey = "settings.searchPageTextInHistory"
    private let hideWebContentBorderKey = "settings.hideWebContentBorder"
    private let siteSearchEntriesKey = "settings.siteSearchEntries"
    private let didFinishOnboardingKey = "settings.didFinishOnboarding"
    private let tabLayoutKey = "settings.tabLayout"
    private let customSearchEnginesKey = "settings.customSearchEngines"
    private let appearanceModeKey = "settings.appearanceMode"
    private let appIconKey = "settings.appIcon"
    private let pinnedExtensionIDsKey = "settings.pinnedExtensionIDs"
    private let developerSitesKey = "settings.developerSites"
    private let tabOrganizerEnabledKey = "settings.tabOrganizerEnabled"
    private let syncEnabledKey = "settings.syncEnabled"
    private let syncOfferShownKey = "settings.syncOfferShown"
    private let syncDeviceIDKey = "settings.syncDeviceID"
    private let autoRenamePinnedTabsKey = "settings.autoRenamePinnedTabs"
    private let tidyDownloadsKey = "settings.tidyDownloads"
    private let didImportFromArcKey = "settings.didImportFromArc"
    private let linkPreviewsKey = "settings.linkPreviews"
    private let lookupEnabledKey = "settings.lookupEnabled"
    private let autoPictureInPictureKey = "settings.autoPictureInPicture"
    private let nestTabsFromLinksKey = "settings.nestTabsFromLinks"
    private let sponsorBlockEnabledKey = "settings.sponsorBlockEnabled"
    private let sponsorBlockCategoryOptionsKey = "settings.sponsorBlockCategoryOptions"
    private let externalLinksInMiniWindowKey = "settings.externalLinksInMiniWindow"
    private let siteRoutingRulesKey = "settings.siteRoutingRules"
    private let extensionSetsKey = "settings.extensionSets"
    private let boostsKey = "settings.boosts"
    private let sitePermissionsKey = "settings.sitePermissions"
    private let youTubeHideShortsKey = "settings.youTubeHideShorts"
    private let youTubeHiddenHomeSectionsKey = "settings.youTubeHiddenHomeSections"
    private let youTubeVideosPerRowKey = "settings.youTubeVideosPerRow"
    private let youTubeFrameThumbnailsKey = "settings.youTubeFrameThumbnails"
    private let youTubeNoHoverPreviewKey = "settings.youTubeNoHoverPreview"
    private let mediaDownloadSitesKey = "settings.mediaDownloadSites"
    private let facebookHideReelsKey = "settings.facebookHideReels"
    private let facebookHideSuggestedKey = "settings.facebookHideSuggested"
    private let redditSortHotKey = "settings.redditSortHot"

    public var searchEngineId: String {
        didSet {
            userDefaults.set(searchEngineId, forKey: searchEngineKey)
        }
    }

    public var customSearchEngines: [CustomSearchEngine] {
        didSet {
            if let data = try? JSONEncoder().encode(customSearchEngines) {
                userDefaults.set(data, forKey: customSearchEnginesKey)
            }
        }
    }

    /// Stored per-site choices (camera, microphone, Auto-Play, sidebar video), keyed by `SitePermissionRecord.key(for:)`.
    public var sitePermissions: [String: SitePermissionRecord] = [:] {
        didSet {
            if let data = try? JSONEncoder().encode(sitePermissions) {
                userDefaults.set(data, forKey: sitePermissionsKey)
            }
        }
    }

    /// The stored answer for `host`, or `.ask` when the site has none.
    public func permission(_ permission: SitePermission, for host: String) -> SitePermissionPolicy {
        sitePermissions[SitePermissionRecord.key(for: host)]?.policies[permission] ?? .ask
    }

    public func setPermission(_ permission: SitePermission, to policy: SitePermissionPolicy, for host: String) {
        sitePermissions.update(host) { $0.policies[permission] = policy == .ask ? nil : policy }
    }

    public func autoplay(for host: String?) -> SiteAutoplay { sitePermissions.autoplay(for: host) }

    public func setAutoplay(_ choice: SiteAutoplay, for host: String) {
        sitePermissions.update(host) { $0.autoplay = choice == .allowAll ? nil : choice }
    }

    /// Whether leaving a tab on `host` moves its playing video to the sidebar.
    public func autoPictureInPicture(for host: String?) -> Bool {
        sitePermissions.autoPictureInPicture(for: host, fallback: autoPictureInPicture)
    }

    /// Kept only while it differs from the switch in Settings, so the site follows that again.
    public func setAutoPictureInPicture(_ on: Bool, for host: String) {
        sitePermissions.update(host) { $0.autoPictureInPicture = on == autoPictureInPicture ? nil : on }
    }

    /// Empty until `waitForBoosts()` returns on a launch: the file loads off the main thread.
    public var boosts: [Boost] = [] {
        didSet {
            if boostsLoaded { boostStore.save(boosts) }
        }
    }
    @ObservationIgnored private let boostStore = BoostStore()
    @ObservationIgnored private var boostsLoad: Task<Void, Never>?
    public private(set) var boostsLoaded = false

    /// Waits for queued Boost writes; called at quit.
    public func flushBoosts() { boostStore.flush() }

    /// Starts the Boosts load on first use and returns once they are in `boosts`.
    public func waitForBoosts() async {
        if boostsLoad == nil {
            // The old defaults blob migrates into the file once and is left where it was.
            let legacy = userDefaults.data(forKey: boostsKey)
            boostsLoad = Task {
                let loaded = await boostStore.load(legacy: legacy)
                boosts = loaded
                boostsLoaded = true
            }
        }
        await boostsLoad?.value
    }

    public var externalLinksInMiniWindow: Bool {
        didSet {
            userDefaults.set(externalLinksInMiniWindow, forKey: externalLinksInMiniWindowKey)
        }
    }

    public var siteRoutingRules: [SiteRoutingRule] = [] {
        didSet {
            if let data = try? JSONEncoder().encode(siteRoutingRules) {
                userDefaults.set(data, forKey: siteRoutingRulesKey)
            }
        }
    }

    /// Which extension set each profile runs; see `ExtensionSets`.
    public var extensionSets = ExtensionSets() {
        didSet {
            if let data = try? JSONEncoder().encode(extensionSets) {
                userDefaults.set(data, forKey: extensionSetsKey)
            }
        }
    }

    /// Resolves the current `searchEngineId` to a query template string.
    /// Checks built-in `SearchProvider` cases first, then custom engines.
    public var resolvedSearchEngineTemplate: String {
        if let provider = SearchProvider(rawValue: searchEngineId) {
            return provider.queryTemplate
        }
        if let custom = customSearchEngines.first(where: { $0.id.uuidString == searchEngineId }) {
            return custom.urlTemplate
        }
        return SearchProvider.google.queryTemplate
    }
    
    public var tabManagementMode: TabManagementMode {
        didSet {
            userDefaults.set(tabManagementMode.rawValue, forKey: tabManagementModeKey)
            NotificationCenter.default.post(
                name: .tabManagementModeChanged,
                object: nil,
                userInfo: ["mode": tabManagementMode.rawValue]
            )
        }
    }

    public var startupLoadMode: StartupLoadMode {
        didSet {
            userDefaults.set(startupLoadMode.rawValue, forKey: startupLoadModeKey)
        }
    }

    public var tabUnloadTimeout: TimeInterval {
        tabManagementMode.unloadTimeout
    }

    public var enhancedFingerprintingProtection: ProtectionScope {
        didSet {
            userDefaults.set(enhancedFingerprintingProtection.rawValue, forKey: enhancedFingerprintingProtectionKey)
        }
    }

    /// Both the filter lists' `$removeparam` rules and WebKit's own link filtering.
    public var removeTrackingFromLinks: ProtectionScope {
        didSet {
            userDefaults.set(removeTrackingFromLinks.rawValue, forKey: removeTrackingFromLinksKey)
        }
    }

    public var warnBeforeHTTP: Bool {
        didSet {
            userDefaults.set(warnBeforeHTTP, forKey: warnBeforeHTTPKey)
        }
    }

    public var adBlockerEnabled: Bool {
        didSet {
            userDefaults.set(adBlockerEnabled, forKey: adBlockerEnabledKey)
            NotificationCenter.default.post(name: .adBlockerEnabledChanged, object: nil, userInfo: ["enabled": adBlockerEnabled])
        }
    }

    public var adBlockerWhitelist: [String] {
        didSet {
            if let data = try? JSONEncoder().encode(adBlockerWhitelist) {
                userDefaults.set(data, forKey: adBlockerWhitelistKey)
            }
        }
    }

    /// Hosts with Arc-style Developer Mode on: the page gets the developer bar and its tab a
    /// dashed outline. Per host: it never turns the global Developer Mode (and its capture scripts) on.
    public var developerSites: [String] = [] {
        didSet {
            if let data = try? JSONEncoder().encode(developerSites) {
                userDefaults.set(data, forKey: developerSitesKey)
            }
        }
    }

    public func isDeveloperSite(_ host: String?) -> Bool {
        guard let host, !host.isEmpty else { return false }
        return developerSites.contains(host.lowercased())
    }

    public func setDeveloperSite(_ host: String, on: Bool) {
        let host = host.lowercased()
        developerSites.removeAll { $0 == host }
        if on {
            developerSites.append(host)
        }
    }

    public var pinnedExtensionIDs: [String] = [] {
        didSet {
            if let data = try? JSONEncoder().encode(pinnedExtensionIDs) {
                userDefaults.set(data, forKey: pinnedExtensionIDsKey)
            }
        }
    }

    public var adBlockerLastUpdate: Date? {
        didSet {
            userDefaults.set(adBlockerLastUpdate, forKey: adBlockerLastUpdateKey)
        }
    }

    public var enabledOptionalFilterLists: [String] {
        didSet {
            if let data = try? JSONEncoder().encode(enabledOptionalFilterLists) {
                userDefaults.set(data, forKey: "settings.enabledOptionalFilterLists")
            }
        }
    }
    
    /// Lets other apps drive Nook through nook:// links. Off until the person turns it on.
    public var allowNookURLs: Bool {
        didSet {
            userDefaults.set(allowNookURLs, forKey: allowNookURLsKey)
        }
    }

    public var askBeforeQuit: Bool {
        didSet {
            userDefaults.set(askBeforeQuit, forKey: askBeforeQuitKey)
        }
    }
    
    public var sidebarPosition: SidebarPosition {
        didSet {
            userDefaults.set(sidebarPosition.rawValue, forKey: sidebarPositionKey)
        }
    }
    
    public var topBarAddressView: Bool {
        didSet {
            userDefaults.set(topBarAddressView, forKey: topBarAddressViewKey)
        }
    }

    public var appearanceMode: AppearanceMode {
        didSet {
            userDefaults.set(appearanceMode.rawValue, forKey: appearanceModeKey)
            NotificationCenter.default.post(name: .appearanceModeChanged, object: nil)
        }
    }

    public var appIcon: AppIcon {
        didSet {
            guard appIcon != oldValue else { return }
            userDefaults.set(appIcon.rawValue, forKey: appIconKey)
            NotificationCenter.default.post(name: .appIconChanged, object: nil)
        }
    }

    public var debugToggleUpdateNotification: Bool {
        didSet {
            userDefaults.set(debugToggleUpdateNotification, forKey: debugToggleUpdateNotificationKey)
        }
    }

    /// The marketing version that last ran; nil on a fresh install. Drives the what's-new card.
    public var lastSeenVersion: String? {
        didSet {
            userDefaults.set(lastSeenVersion, forKey: lastSeenVersionKey)
        }
    }


    public var geminiApiKey: String

    public var geminiModel: GeminiModel {
        didSet {
            userDefaults.set(geminiModel.rawValue, forKey: geminiModelKey)
        }
    }

    public var showAIAssistant: Bool {
        didSet {
            userDefaults.set(showAIAssistant, forKey: showAIAssistantKey)
        }
    }

    /// Local MCP server (127.0.0.1:47823) that lets a coding agent drive this browser.
    /// Off by default: anything that can read the token file gets full control of the
    /// browser, including pages the user is signed in to. See DevMCPServer.
    public var browserControlServerEnabled: Bool {
        didSet {
            userDefaults.set(browserControlServerEnabled, forKey: browserControlServerKey)
        }
    }

    /// Gates every developer tool: capture scripts, the DevPanel tabs and Browser Control.
    public var developerModeEnabled: Bool {
        didSet {
            userDefaults.set(developerModeEnabled, forKey: developerModeKey)
        }
    }

    public var aiProvider: AIProvider {
        didSet {
            userDefaults.set(aiProvider.rawValue, forKey: aiProviderKey)
        }
    }

    public var openRouterApiKey: String

    public var openRouterModel: OpenRouterModel {
        didSet {
            userDefaults.set(openRouterModel.rawValue, forKey: openRouterModelKey)
        }
    }

    public var ollamaEndpoint: String {
        didSet {
            userDefaults.set(ollamaEndpoint, forKey: ollamaEndpointKey)
        }
    }

    public var ollamaModel: String {
        didSet {
            userDefaults.set(ollamaModel, forKey: ollamaModelKey)
        }
    }

    public var webSearchEnabled: Bool {
        didSet {
            userDefaults.set(webSearchEnabled, forKey: webSearchEnabledKey)
        }
    }

    public var webSearchEngine: String {
        didSet {
            userDefaults.set(webSearchEngine, forKey: webSearchEngineKey)
        }
    }

    public var webSearchMaxResults: Int {
        didSet {
            userDefaults.set(webSearchMaxResults, forKey: webSearchMaxResultsKey)
        }
    }

    public var webSearchContextSize: String {
        didSet {
            userDefaults.set(webSearchContextSize, forKey: webSearchContextSizeKey)
        }
    }
    
    public var showLinkStatusBar: Bool {
        didSet {
            userDefaults.set(showLinkStatusBar, forKey: showLinkStatusBarKey)
        }
    }

    /// Themed spaces let the desktop show through (Arc). Off by default: the blur costs
    /// WindowServer about 6% of a core while anything moves behind the window.
    public var themeTranslucency: Bool {
        didSet {
            userDefaults.set(themeTranslucency, forKey: themeTranslucencyKey)
        }
    }

    /// The card under a favorite the pointer rests on.
    public var favoritePreviews: Bool {
        didSet {
            userDefaults.set(favoritePreviews, forKey: favoritePreviewsKey)
        }
    }

    /// Hours a tab can sit unopened before it moves to the Archive; 0 is never.
    public var archiveAfter: Int {
        didSet {
            userDefaults.set(archiveAfter, forKey: archiveAfterKey)
        }
    }

    /// Keep visited pages' text so the command palette can find them by their words.
    public var searchPageTextInHistory: Bool {
        didSet {
            userDefaults.set(searchPageTextInHistory, forKey: searchPageTextInHistoryKey)
        }
    }

    /// The inset, rounded corners and shadow around the web view.
    public var hideWebContentBorder: Bool {
        didSet {
            userDefaults.set(hideWebContentBorder, forKey: hideWebContentBorderKey)
        }
    }
    
    public var siteSearchEntries: [SiteSearchEntry] {
        didSet {
            if let data = try? JSONEncoder().encode(siteSearchEntries) {
                userDefaults.set(data, forKey: siteSearchEntriesKey)
            }
        }
    }
    
    public var tabLayout: TabLayout {
        didSet {
            userDefaults.set(tabLayout.rawValue, forKey: tabLayoutKey)
            // When tabs are on top, URL bar can't be in the sidebar
            if tabLayout == .topOfWindow && !topBarAddressView {
                topBarAddressView = true
            }
        }
    }

    public var didFinishOnboarding: Bool {
        didSet {
            userDefaults.set(didFinishOnboarding, forKey: didFinishOnboardingKey)
        }
    }

    public var autoRenamePinnedTabs: Bool {
        didSet {
            userDefaults.set(autoRenamePinnedTabs, forKey: autoRenamePinnedTabsKey)
        }
    }

    public var didImportFromArc: Bool {
        didSet {
            userDefaults.set(didImportFromArc, forKey: didImportFromArcKey)
        }
    }

    /// Renames downloads with meaningless names (ids, hashes) on the on-device model.
    public var tidyDownloads: Bool {
        didSet {
            userDefaults.set(tidyDownloads, forKey: tidyDownloadsKey)
        }
    }

    public static let linkPreviewsDidChange = Notification.Name("NookLinkPreviewsDidChange")

    /// Shift-Return in the command palette looks the typed text up and writes a page from what it read.
    public var lookupEnabled: Bool {
        didSet { userDefaults.set(lookupEnabled, forKey: lookupEnabledKey) }
    }

    /// Shift-hover over a link shows an on-device summary of the page it opens.
    public var linkPreviews: Bool {
        didSet {
            userDefaults.set(linkPreviews, forKey: linkPreviewsKey)
            if linkPreviews != oldValue {
                NotificationCenter.default.post(name: Self.linkPreviewsDidChange, object: nil, userInfo: ["enabled": linkPreviews])
            }
        }
    }

    public var tabOrganizerEnabled: Bool {
        didSet {
            userDefaults.set(tabOrganizerEnabled, forKey: tabOrganizerEnabledKey)
        }
    }

    public var syncEnabled: Bool {
        didSet {
            userDefaults.set(syncEnabled, forKey: syncEnabledKey)
        }
    }

    public var syncOfferShown: Bool {
        didSet {
            userDefaults.set(syncOfferShown, forKey: syncOfferShownKey)
        }
    }

    /// Stable identity for this Mac's Device record, created on first read and
    /// never synced.
    public var syncDeviceID: UUID {
        if let raw = userDefaults.string(forKey: syncDeviceIDKey), let id = UUID(uuidString: raw) {
            return id
        }
        let id = UUID()
        userDefaults.set(id.uuidString, forKey: syncDeviceIDKey)
        return id
    }



    /// Move a playing video into a panel above the sidebar media bar when its tab is left.
    public var autoPictureInPicture: Bool {
        didSet {
            userDefaults.set(autoPictureInPicture, forKey: autoPictureInPictureKey)
        }
    }

    /// A tab opened from a link sits under the page that opened it.
    public var nestTabsFromLinks: Bool {
        didSet {
            userDefaults.set(nestTabsFromLinks, forKey: nestTabsFromLinksKey)
        }
    }

    public var sponsorBlockEnabled: Bool {
        didSet {
            userDefaults.set(sponsorBlockEnabled, forKey: sponsorBlockEnabledKey)
        }
    }

    /// Per-category skip options: category rawValue → skip option rawValue ("auto", "manual", "disabled")
    public var sponsorBlockCategoryOptions: [String: String] {
        didSet {
            if let data = try? JSONEncoder().encode(sponsorBlockCategoryOptions) {
                userDefaults.set(data, forKey: sponsorBlockCategoryOptionsKey)
            }
        }
    }

    public var youTubeHideShorts: Bool {
        didSet { userDefaults.set(youTubeHideShorts, forKey: youTubeHideShortsKey) }
    }

    /// `YouTubeHomeSection` raw values.
    public var youTubeHiddenHomeSections: [String] {
        didSet { userDefaults.set(youTubeHiddenHomeSections, forKey: youTubeHiddenHomeSectionsKey) }
    }

    /// 0 leaves YouTube's automatic layout; otherwise `YouTubeTweaks.videosPerRowRange`.
    public var youTubeVideosPerRow: Int {
        didSet { userDefaults.set(youTubeVideosPerRow, forKey: youTubeVideosPerRowKey) }
    }

    /// Replace video thumbnails with a frame from the video.
    public var youTubeFrameThumbnails: Bool {
        didSet { userDefaults.set(youTubeFrameThumbnails, forKey: youTubeFrameThumbnailsKey) }
    }

    /// Stop YouTube playing a video preview when the pointer rests on a card.
    public var youTubeNoHoverPreview: Bool {
        didSet { userDefaults.set(youTubeNoHoverPreview, forKey: youTubeNoHoverPreviewKey) }
    }

    /// Domains that show the download button over photos and videos. Suffix match, so
    /// "instagram.com" covers "www.instagram.com".
    public var mediaDownloadSites: [String] {
        didSet { userDefaults.set(mediaDownloadSites, forKey: mediaDownloadSitesKey) }
    }

    /// Remove the Reels carousel from Facebook's news feed.
    public var facebookHideReels: Bool {
        didSet { userDefaults.set(facebookHideReels, forKey: facebookHideReelsKey) }
    }

    /// Remove posts and units from groups, pages, and people the viewer does not follow.
    public var facebookHideSuggested: Bool {
        didSet { userDefaults.set(facebookHideSuggested, forKey: facebookHideSuggestedKey) }
    }

    /// Open Reddit feeds sorted by Hot instead of Best.
    public var redditSortHot: Bool {
        didSet { userDefaults.set(redditSortHot, forKey: redditSortHotKey) }
    }

    public init() {
        // A new install starts with the blocker on; anyone who has run Nook keeps their choice.
        // Checked before register(defaults:), which would make both keys read as present.
        if userDefaults.object(forKey: didFinishOnboardingKey) == nil,
           userDefaults.object(forKey: adBlockerEnabledKey) == nil {
            userDefaults.set(true, forKey: adBlockerEnabledKey)
        }

        // Register default values
        userDefaults.register(defaults: [
            searchEngineKey: SearchProvider.google.rawValue,
            tabManagementModeKey: TabManagementMode.standard.rawValue,
            adBlockerEnabledKey: false,
            debugToggleUpdateNotificationKey: false,
            askBeforeQuitKey: true,
            allowNookURLsKey: false,
            externalLinksInMiniWindowKey: true,
            sidebarPositionKey: SidebarPosition.left.rawValue,
            topBarAddressViewKey: false,

            geminiModelKey: GeminiModel.flash.rawValue,
            showAIAssistantKey: true,
            browserControlServerKey: false,
            aiProviderKey: AIProvider.gemini.rawValue,
            openRouterModelKey: OpenRouterModel.gpt4o.rawValue,
            ollamaEndpointKey: "http://localhost:11434",
            ollamaModelKey: "llama3",
            webSearchEnabledKey: false,
            webSearchEngineKey: "auto",
            webSearchMaxResultsKey: 5,
            webSearchContextSizeKey: "medium",
            showLinkStatusBarKey: true,
            favoritePreviewsKey: true,
            archiveAfterKey: 12,
            themeTranslucencyKey: false,
            searchPageTextInHistoryKey: true,
            hideWebContentBorderKey: false,
            didFinishOnboardingKey: false,
            tabLayoutKey: TabLayout.sidebar.rawValue,
            appearanceModeKey: AppearanceMode.system.rawValue,
            tabOrganizerEnabledKey: false,
            syncEnabledKey: false,
            syncOfferShownKey: false,
            autoRenamePinnedTabsKey: true,
            tidyDownloadsKey: false,
            didImportFromArcKey: false,
            linkPreviewsKey: false,
            lookupEnabledKey: true,
            sponsorBlockEnabledKey: false,
            autoPictureInPictureKey: false,
            nestTabsFromLinksKey: true,
        ])

        // Initialize properties from UserDefaults
        // This will use the registered defaults if no value is set

        // searchEngineId: backward compatible — existing "google" string still works
        self.searchEngineId = userDefaults.string(forKey: searchEngineKey) ?? SearchProvider.google.rawValue

        if let ceData = userDefaults.data(forKey: customSearchEnginesKey),
           let decoded = try? JSONDecoder().decode([CustomSearchEngine].self, from: ceData) {
            self.customSearchEngines = decoded
        } else {
            self.customSearchEngines = []
        }

        if let spData = userDefaults.data(forKey: sitePermissionsKey),
           let decodedPermissions = try? JSONDecoder().decode([String: SitePermissionRecord].self, from: spData) {
            self.sitePermissions = decodedPermissions
        } else {
            self.sitePermissions = [:]
        }

        if let srData = userDefaults.data(forKey: siteRoutingRulesKey),
           let decoded = try? JSONDecoder().decode([SiteRoutingRule].self, from: srData) {
            self.siteRoutingRules = decoded
        } else {
            self.siteRoutingRules = []
        }
        if let data = userDefaults.data(forKey: extensionSetsKey),
           let decoded = try? JSONDecoder().decode(ExtensionSets.self, from: data) {
            self.extensionSets = decoded
        }

        // Initialize tab management mode (with migration from old timeout)
        let resolvedMode: TabManagementMode
        if userDefaults.object(forKey: tabManagementModeKey) == nil,
           let oldTimeout = userDefaults.object(forKey: tabUnloadTimeoutKey) as? Double {
            if oldTimeout <= 600 {
                resolvedMode = .powerSaving
            } else if oldTimeout <= 3600 {
                resolvedMode = .standard
            } else {
                resolvedMode = .performance
            }
            userDefaults.set(resolvedMode.rawValue, forKey: tabManagementModeKey)
        } else {
            resolvedMode = TabManagementMode(
                rawValue: userDefaults.string(forKey: tabManagementModeKey) ?? TabManagementMode.standard.rawValue
            ) ?? .standard
        }
        self.tabManagementMode = resolvedMode
        self.startupLoadMode = StartupLoadMode(
            rawValue: userDefaults.string(forKey: startupLoadModeKey) ?? ""
        ) ?? .favoritesAndSpace
        let legacyBlockCrossSiteTrackingKey = "settings.blockCrossSiteTracking"
        if userDefaults.bool(forKey: legacyBlockCrossSiteTrackingKey) {
            userDefaults.set(true, forKey: adBlockerEnabledKey)
        }
        userDefaults.removeObject(forKey: legacyBlockCrossSiteTrackingKey)
        self.adBlockerEnabled = userDefaults.bool(forKey: adBlockerEnabledKey)
        self.enhancedFingerprintingProtection = ProtectionScope(
            rawValue: userDefaults.string(forKey: enhancedFingerprintingProtectionKey) ?? ""
        ) ?? .privateWindows
        if userDefaults.string(forKey: removeTrackingFromLinksKey) == nil {
            let migrated: ProtectionScope = userDefaults.bool(forKey: adBlockerEnabledKey) ? .allWindows : .privateWindows
            userDefaults.set(migrated.rawValue, forKey: removeTrackingFromLinksKey)
        }
        self.removeTrackingFromLinks = ProtectionScope(
            rawValue: userDefaults.string(forKey: removeTrackingFromLinksKey) ?? ""
        ) ?? .privateWindows
        self.warnBeforeHTTP = userDefaults.bool(forKey: warnBeforeHTTPKey)
        if let wlData = userDefaults.data(forKey: adBlockerWhitelistKey),
           let decoded = try? JSONDecoder().decode([String].self, from: wlData) {
            self.adBlockerWhitelist = decoded
        } else {
            self.adBlockerWhitelist = []
        }
        if let sitesData = userDefaults.data(forKey: developerSitesKey),
           let sites = try? JSONDecoder().decode([String].self, from: sitesData) {
            self.developerSites = sites
        }
        if let pinnedData = userDefaults.data(forKey: pinnedExtensionIDsKey),
           let pinnedIDs = try? JSONDecoder().decode([String].self, from: pinnedData) {
            self.pinnedExtensionIDs = pinnedIDs
        } else {
            self.pinnedExtensionIDs = []
        }
        self.adBlockerLastUpdate = userDefaults.object(forKey: adBlockerLastUpdateKey) as? Date
        if let optData = userDefaults.data(forKey: "settings.enabledOptionalFilterLists"),
           let optDecoded = try? JSONDecoder().decode([String].self, from: optData) {
            self.enabledOptionalFilterLists = optDecoded
        } else {
            self.enabledOptionalFilterLists = ["ublock-annoyances-cookies.txt"]
        }
        self.debugToggleUpdateNotification = userDefaults.bool(forKey: debugToggleUpdateNotificationKey)
        self.lastSeenVersion = userDefaults.string(forKey: lastSeenVersionKey)
        self.externalLinksInMiniWindow = userDefaults.bool(forKey: externalLinksInMiniWindowKey)
        self.askBeforeQuit = userDefaults.bool(forKey: askBeforeQuitKey)
        self.allowNookURLs = userDefaults.bool(forKey: allowNookURLsKey)
        self.sidebarPosition = SidebarPosition(rawValue: userDefaults.string(forKey: sidebarPositionKey) ?? "left") ?? SidebarPosition.left
        self.topBarAddressView = userDefaults.bool(forKey: topBarAddressViewKey)
        self.geminiApiKey = ""  // In-memory only; persistent storage via AIKeychainStorage
        self.geminiModel = GeminiModel(rawValue: userDefaults.string(forKey: geminiModelKey) ?? GeminiModel.flash.rawValue) ?? .flash
        self.showAIAssistant = userDefaults.bool(forKey: showAIAssistantKey)
        let browserControlOn = userDefaults.bool(forKey: browserControlServerKey)
        self.browserControlServerEnabled = browserControlOn
        // Browser Control predates Developer Mode, so anyone who had it on keeps it reachable.
        self.developerModeEnabled = userDefaults.object(forKey: developerModeKey) as? Bool ?? browserControlOn
        // "Agent uses its own window" is gone: agents always browse in the Agent space now.
        userDefaults.removeObject(forKey: "settings.agentWindow")
        self.aiProvider = AIProvider(rawValue: userDefaults.string(forKey: aiProviderKey) ?? AIProvider.gemini.rawValue) ?? .gemini
        self.openRouterApiKey = ""  // In-memory only; persistent storage via AIKeychainStorage
        self.openRouterModel = OpenRouterModel(rawValue: userDefaults.string(forKey: openRouterModelKey) ?? OpenRouterModel.gpt4o.rawValue) ?? .gpt4o
        self.ollamaEndpoint = userDefaults.string(forKey: ollamaEndpointKey) ?? "http://localhost:11434"
        self.ollamaModel = userDefaults.string(forKey: ollamaModelKey) ?? "llama3"
        self.webSearchEnabled = userDefaults.bool(forKey: webSearchEnabledKey)
        self.webSearchEngine = userDefaults.string(forKey: webSearchEngineKey) ?? "auto"
        self.webSearchMaxResults = userDefaults.integer(forKey: webSearchMaxResultsKey)
        self.webSearchContextSize = userDefaults.string(forKey: webSearchContextSizeKey) ?? "medium"
        self.showLinkStatusBar = userDefaults.bool(forKey: showLinkStatusBarKey)
        self.favoritePreviews = userDefaults.bool(forKey: favoritePreviewsKey)
        self.archiveAfter = userDefaults.integer(forKey: archiveAfterKey)
        self.themeTranslucency = userDefaults.bool(forKey: themeTranslucencyKey)
        self.searchPageTextInHistory = userDefaults.bool(forKey: searchPageTextInHistoryKey)
        self.hideWebContentBorder = userDefaults.bool(forKey: hideWebContentBorderKey)
        self.tabLayout = TabLayout(rawValue: userDefaults.string(forKey: tabLayoutKey) ?? TabLayout.sidebar.rawValue) ?? .sidebar
        self.appearanceMode = AppearanceMode(rawValue: userDefaults.string(forKey: appearanceModeKey) ?? AppearanceMode.system.rawValue) ?? .system
        self.appIcon = userDefaults.string(forKey: appIconKey).flatMap(AppIcon.init) ?? .classic
        self.didFinishOnboarding = userDefaults.bool(forKey: didFinishOnboardingKey)
        self.tabOrganizerEnabled = userDefaults.bool(forKey: tabOrganizerEnabledKey)
        self.syncEnabled = userDefaults.bool(forKey: syncEnabledKey)
        self.syncOfferShown = userDefaults.bool(forKey: syncOfferShownKey)
        self.autoRenamePinnedTabs = userDefaults.bool(forKey: autoRenamePinnedTabsKey)
        self.tidyDownloads = userDefaults.bool(forKey: tidyDownloadsKey)
        self.didImportFromArc = userDefaults.bool(forKey: didImportFromArcKey)
        self.linkPreviews = userDefaults.bool(forKey: linkPreviewsKey)
        self.lookupEnabled = userDefaults.bool(forKey: lookupEnabledKey)
        self.autoPictureInPicture = userDefaults.bool(forKey: autoPictureInPictureKey)
        self.nestTabsFromLinks = userDefaults.bool(forKey: nestTabsFromLinksKey)
        self.sponsorBlockEnabled = userDefaults.bool(forKey: sponsorBlockEnabledKey)
        if let sbData = userDefaults.data(forKey: sponsorBlockCategoryOptionsKey),
           let sbDecoded = try? JSONDecoder().decode([String: String].self, from: sbData) {
            self.sponsorBlockCategoryOptions = sbDecoded
        } else {
            self.sponsorBlockCategoryOptions = SponsorBlockCategory.defaultCategoryOptions
        }
        self.youTubeHideShorts = userDefaults.bool(forKey: youTubeHideShortsKey)
        self.youTubeHiddenHomeSections = userDefaults.stringArray(forKey: youTubeHiddenHomeSectionsKey) ?? []
        self.youTubeVideosPerRow = userDefaults.integer(forKey: youTubeVideosPerRowKey)
        self.youTubeFrameThumbnails = userDefaults.bool(forKey: youTubeFrameThumbnailsKey)
        self.youTubeNoHoverPreview = userDefaults.bool(forKey: youTubeNoHoverPreviewKey)
        self.mediaDownloadSites = userDefaults.stringArray(forKey: mediaDownloadSitesKey) ?? []
        self.facebookHideReels = userDefaults.bool(forKey: facebookHideReelsKey)
        self.facebookHideSuggested = userDefaults.bool(forKey: facebookHideSuggestedKey)
        self.redditSortHot = userDefaults.bool(forKey: redditSortHotKey)

        if let data = userDefaults.data(forKey: siteSearchEntriesKey),
           let decoded = try? JSONDecoder().decode([SiteSearchEntry].self, from: data) {
            self.siteSearchEntries = decoded
        } else {
            self.siteSearchEntries = SiteSearchEntry.defaultSites
        }

        // Remove any leftover plaintext API keys from before Keychain migration
        cleanupPlaintextApiKeys()
    }

    /// Call once after ExtensionManager is ready on first launch to pin all existing extensions.
    public func migrateExtensionPinStateIfNeeded(installedExtensionIDs: [String]) {
        let migrationKey = "settings.pinnedExtensionIDsMigrated"
        guard !userDefaults.bool(forKey: migrationKey) else { return }
        userDefaults.set(true, forKey: migrationKey)

        // Pin all currently installed extensions so existing users
        // see the same URL bar they had before the library button was added
        if pinnedExtensionIDs.isEmpty {
            pinnedExtensionIDs = installedExtensionIDs
        }
    }

    /// Remove plaintext API keys that may exist from before Keychain migration
    public func cleanupPlaintextApiKeys() {
        userDefaults.removeObject(forKey: geminiApiKeyKey)
        userDefaults.removeObject(forKey: openRouterApiKeyKey)
    }
}

// MARK: - AI Provider

public enum AIProvider: String, CaseIterable, Identifiable {
    case gemini = "gemini"
    case openRouter = "openrouter"
    case ollama = "ollama"
    
    public var id: String { rawValue }
    
    public var displayName: String {
        switch self {
        case .gemini: return "Google Gemini"
        case .openRouter: return "OpenRouter"
        case .ollama: return "Ollama (Local)"
        }
    }
    
    public var isRecommended: Bool {
        return false
    }
}

// MARK: - Gemini Model

public enum GeminiModel: String, CaseIterable, Identifiable {
    case flash = "gemini-flash-latest"
    case pro = "gemini-2.5-pro"
    
    public var id: String { rawValue }
    
    public var displayName: String {
        switch self {
        case .flash: return "Gemini Flash"
        case .pro: return "Gemini 2.5 Pro"
        }
    }
    
    public var description: String {
        switch self {
        case .flash: return "Fast responses, great for quick questions"
        case .pro: return "Most capable model, best for complex analysis"
        }
    }
    
    public var icon: String {
        switch self {
        case .flash: return "bolt.fill"
        case .pro: return "star.fill"
        }
    }
}

// MARK: - OpenRouter Model

public enum OpenRouterModel: String, CaseIterable, Identifiable {
    case deepseekChatV31 = "deepseek/deepseek-chat-v3.1:free"
    case glm45air = "z-ai/glm-4.5-air:free"
    case llama4scout = "meta-llama/llama-4-scout:free"
    case llama4maverick = "meta-llama/llama-4-maverick:free"
    case grok4fast = "openai/grok-4-fast"
    case gpt4o = "openai/gpt-4o"
    case claudesonnet45 = "anthropic/claude-sonnet-4.5"
    case llama370b = "meta-llama/llama-3-70b-instruct"
    case gpt5mini = "openai/gpt-5-mini"
    case gpt5 = "openai/gpt-5"

    
    public var id: String { rawValue }
    
    public var displayName: String {
        switch self {
        case .deepseekChatV31: return "DeepSeek Chat V3.1 (Free)"
        case .glm45air: return "GLM 4.5 Air (Free)"
        case .llama4scout: return "Llama 4 Scout (Free)"
        case .llama4maverick: return "Llama 4 Maverick (Free)"
        case .grok4fast: return "Grok 4 Fast"
        case .gpt4o: return "GPT-4o"
        case .claudesonnet45: return "Claude Sonnet 4.5"
        case .llama370b: return "Llama 3 70B"
        case .gpt5mini: return "GPT-5 Mini"
        case .gpt5: return "GPT-5"
        }
    }
}

// MARK: - Notification Names
extension Notification.Name {
    public static let tabManagementModeChanged = Notification.Name("tabManagementModeChanged")
    public static let appearanceModeChanged = Notification.Name("appearanceModeChanged")
    public static let appIconChanged = Notification.Name("appIconChanged")
    public static let adBlockerEnabledChanged = Notification.Name("adBlockerEnabledChanged")
    public static let adBlockerStateChanged = Notification.Name("adBlockerStateChanged")
}

// MARK: - Tab Layout

public enum AppearanceMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}

public enum TabLayout: String, CaseIterable, Identifiable {
    case sidebar
    case topOfWindow

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sidebar: return "Sidebar"
        case .topOfWindow: return "Top of Window"
        }
    }
}

// MARK: - Tab Management Mode

public enum TabManagementMode: String, CaseIterable, Identifiable {
    case powerSaving
    case standard
    case performance

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .powerSaving: return "Power Saving"
        case .standard: return "Standard"
        case .performance: return "Performance"
        }
    }

    public var description: String {
        switch self {
        case .powerSaving: return "Aggressively unloads tabs to minimize memory and battery usage. Best for laptops on battery."
        case .standard: return "Balanced tab management for everyday browsing."
        case .performance: return "Keeps tabs loaded longer for power users with many tabs open."
        }
    }

    public var icon: String {
        switch self {
        case .powerSaving: return "leaf.fill"
        case .standard: return "speedometer"
        case .performance: return "bolt.fill"
        }
    }

    public var unloadTimeout: TimeInterval {
        switch self {
        case .powerSaving: return 300       // 5 minutes
        case .standard: return 1800         // 30 minutes
        case .performance: return 14400     // 4 hours
        }
    }

    public var maxLoadedTabs: Int? {
        switch self {
        case .powerSaving: return 8
        case .standard: return nil
        case .performance: return nil
        }
    }

    public var unloadsOnBackground: Bool {
        switch self {
        case .powerSaving: return true
        case .standard: return false
        case .performance: return false
        }
    }

    /// Number of tabs to keep loaded (in addition to current) under memory pressure.
    /// nil means use fraction-based approach instead.
    public var memoryPressureKeepCount: Int? {
        switch self {
        case .powerSaving: return 2
        case .standard: return nil
        case .performance: return nil
        }
    }

    /// Fraction of loaded tabs to unload under memory pressure (used when keepCount is nil).
    public var memoryPressureUnloadFraction: Double {
        switch self {
        case .powerSaving: return 1.0  // Not used — keepCount takes precedence for powerSaving
        case .standard: return 0.5
        case .performance: return 0.25
        }
    }
}

// MARK: - Startup Load Mode

public enum StartupLoadMode: String, CaseIterable, Identifiable {
    case nothing
    case favorites
    case favoritesAndSpace

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .nothing: return "Last Tab Only"
        case .favorites: return "Last Tab & Favorites"
        case .favoritesAndSpace: return "Last Tab, Favorites & Space"
        }
    }

    public var description: String {
        switch self {
        case .nothing: return "Only your last open tab is loaded. Other tabs load when selected."
        case .favorites: return "Your last open tab and favorites are loaded on start. Space tabs load when selected."
        case .favoritesAndSpace: return "Your last open tab, favorites, and current space tabs are loaded on start."
        }
    }
}
