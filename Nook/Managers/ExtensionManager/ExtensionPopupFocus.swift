// Licensed under GPL-3.0. See LICENSE.
//
//  ExtensionPopupFocus.swift
//  Nook
//

import AppKit
import ObjectiveC

/// WebKit's extension popup hands its parent window's first responder to the window controller
/// as it closes. Nook's windows have none, so that cleared focus from the page behind the popup.
enum ExtensionPopupFocus {
    /// Makes that one step a no-op, once. Skips itself if WebKit drops or renames the method.
    static let keepParentFocus: Void = {
        let selector = NSSelectorFromString("popoverWillClose:")
        guard let popover = NSClassFromString("_WKWebExtensionActionPopover"),
              let method = class_getInstanceMethod(popover, selector),
              method != class_getInstanceMethod(class_getSuperclass(popover), selector) else { return }
        let nothing: @convention(block) (AnyObject, AnyObject?) -> Void = { _, _ in }
        method_setImplementation(method, imp_implementationWithBlock(nothing))
    }()
}
