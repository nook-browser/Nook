// Licensed under GPL-3.0. See LICENSE.
//
//  BrowserManager+Tweaks.swift
//  Nook
//
//  Created by Bain Gurley on 17/09/2026.
//
//  The app side of NookTweaks' two seams: window and space work for Air Traffic
//  Control, and the download path for the social media download button.
//

import Foundation
import OSLog
import WebKit
import NookTabsCore
import NookTweaks
import NookWeb

private let tweaksLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Nook", category: "SiteRouting")

extension BrowserManager: SiteRoutingHost {
    func route(url: URL, toSpace spaceID: UUID, from page: AnyObject?) -> Bool {
        let session = page as? PageSession

        // An agent page stays in the Agent space: routing would show the person a new tab.
        guard session?.isPrivate != true, session?.isAgentPage != true else {
            return false
        }

        guard tabs.space(spaceID) != nil else {
            tweaksLog.debug("Route skipped: target space \(spaceID) no longer exists")

            return false
        }

        // Page navigation stays in its own window. External links can arrive with no window open.
        guard let window = session.flatMap({ tabs.window(for: $0) })
                ?? (page == nil ? openBrowserWindow() : nil),
              !window.isIncognito else {
            return false
        }

        // A page already in the target space loads in place. A link from another app has no
        // page, and still opens as a tab there.
        let pageSpace = session.flatMap { tabs.spaceID(of: $0.itemID) } ?? window.spaceID
        guard session == nil || pageSpace != spaceID else { return false }

        // A tab nobody is looking at must not switch the space the person is in.
        let unseen = session.map { !$0.isDetached && !tabs.isVisibleInAnyWindow($0.itemID) } ?? false

        // Deferred: callers are WebKit policy callbacks. Selecting the new tab shows its space.
        Task { @MainActor [tabs] in
            guard let id = tabs.open(
                url: url, in: window, placement: unseen ? .background : .newTab, parent: .tabs(spaceID: spaceID)) else { return }
            tabs.inheritGuard(id, from: session?.itemID)
            guard let session else { return }
            // A link that only passed through the background tab leaves nothing there to go back to.
            if unseen, session.openedInBackground, session.webView?.backForwardList.currentItem == nil {
                tabs.close(session.itemID, archive: false)
            } else {
                tabs.routedFrom[id] = session.itemID
            }
        }
        return true
    }

    func liveSpaceIDs() -> Set<UUID> {
        Set(tabs.orderedSpaces.map(\.id))
    }
}

extension BrowserManager: MediaDownloading {
    func downloadImage(at url: URL, from webView: WKWebView) {
        (webView as? FocusableWKWebView)?.downloadImage(from: url)
    }
}
