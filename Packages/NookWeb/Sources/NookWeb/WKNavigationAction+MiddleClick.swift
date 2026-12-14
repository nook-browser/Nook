// Licensed under GPL-3.0. See LICENSE.
//
//  WKNavigationAction+MiddleClick.swift
//  Nook
//

import WebKit

extension WKNavigationAction {
    /// A middle click on a link, which WebKit sends as a load in the link's own frame.
    var nookIsMiddleClickedLink: Bool {
        #if os(macOS)
        // WebKit's button numbers are a mask: left 1, right 2, middle 4.
        navigationType == .linkActivated && buttonNumber == 4
        #else
        false
        #endif
    }
}
