// Licensed under GPL-3.0. See LICENSE.
//
//  ExtensionSiteAccess.swift
//  Nook
//

import Foundation
import WebKit

/// Site access a person allowed from a URL prompt. WebKit grants the allowed URL's site
/// (`*://*.host/*`) until quit and saves nothing, so every launch asked for each site again.
enum ExtensionSiteAccess {
    /// Saved in place of a pattern when the person allowed every website from a URL prompt.
    static let everyWebsite = "nook:every-website"

    /// The patterns WebKit granted while `allow` ran, as text to save with the extension.
    static func granted(to context: WKWebExtensionContext, by allow: () -> Void) -> Set<String> {
        let before = Set(context.grantedPermissionMatchPatterns.keys.map(\.string))
        allow()
        return Set(context.grantedPermissionMatchPatterns.keys.map(\.string)).subtracting(before)
    }

    /// Grants every website, over any site refused earlier, and returns the text to save.
    static func allowEveryWebsite(_ context: WKWebExtensionContext) -> Set<String> {
        for pattern in context.deniedPermissionMatchPatterns.keys { context.setPermissionStatus(.unknown, for: pattern) }
        context.setPermissionStatus(.grantedExplicitly, for: .allHostsAndSchemes())
        return [everyWebsite]
    }

    /// Refuses the sites of `urls` until quit, so a site the person said no to stops asking.
    static func refuse(_ urls: Set<URL>, in context: WKWebExtensionContext) {
        for url in urls { context.setPermissionStatus(.deniedExplicitly, for: url) }
    }

    /// Grants saved sites again at load and returns the ones restored. A pattern for every
    /// host is not a site: only `everyWebsite` or a manifest's own pattern is that wide.
    @discardableResult
    static func restore(_ saved: Set<String>, to context: WKWebExtensionContext) -> Set<String> {
        saved.filter { text in
            let everywhere = text == everyWebsite
            guard let pattern = everywhere ? .allHostsAndSchemes() : try? WKWebExtension.MatchPattern(string: text),
                  everywhere || !pattern.matchesAllHosts else { return false }
            context.setPermissionStatus(.grantedExplicitly, for: pattern)
            return true
        }
    }

    /// Forgets every site allowed or refused since install, leaving the manifest's own hosts.
    static func reset(_ context: WKWebExtensionContext) {
        let webExtension = context.webExtension
        let own = webExtension.allRequestedMatchPatterns.subtracting(webExtension.optionalPermissionMatchPatterns)
        let answered = Set(context.grantedPermissionMatchPatterns.keys).subtracting(own).union(context.deniedPermissionMatchPatterns.keys)
        for pattern in answered { context.setPermissionStatus(.unknown, for: pattern) }
        // Clearing a site also clears a narrower pattern of the manifest's that it covers.
        for pattern in own { context.setPermissionStatus(.grantedExplicitly, for: pattern) }
    }
}
