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
    /// The patterns WebKit granted while `allow` ran, as text to save with the extension.
    static func granted(to context: WKWebExtensionContext, by allow: () -> Void) -> Set<String> {
        let before = Set(context.grantedPermissionMatchPatterns.keys.map(\.string))
        allow()
        return Set(context.grantedPermissionMatchPatterns.keys.map(\.string)).subtracting(before)
    }

    /// Grants saved sites again at load and returns the ones restored. A pattern for every
    /// host is not a site: only a manifest's own optional pattern is restored that wide.
    @discardableResult
    static func restore(_ saved: Set<String>, to context: WKWebExtensionContext) -> Set<String> {
        saved.filter { text in
            guard let pattern = try? WKWebExtension.MatchPattern(string: text), !pattern.matchesAllHosts else { return false }
            context.setPermissionStatus(.grantedExplicitly, for: pattern)
            return true
        }
    }
}
