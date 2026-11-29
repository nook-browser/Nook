// Licensed under GPL-3.0. See LICENSE.
//
//  PopupUIDelegate.swift
//  Nook
//
//  UI delegate for extension pages outside a tab: the toolbar popup, popup windows and side panels.
//  Includes clipboard bridge for extensions that use web Clipboard APIs.
//

import AppKit
import NookWeb
import os
import WebKit

// MARK: - Popup Clipboard Handler

/// Bridges JavaScript clipboard operations to the native NSPasteboard.
/// Handles extensions that use navigator.clipboard or document.execCommand('copy')
/// instead of native messaging. (Safari-style extensions like Bitwarden use native
/// messaging, which is handled in ExtensionManager+Delegate.swift.)
class PopupClipboardHandler: NSObject, WKScriptMessageHandler {
    static let handlerName = "nookClipboard"

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        // Only the popup's own page: an iframe in it must not write the pasteboard.
        guard message.frameInfo.isMainFrame,
              ["webkit-extension", "safari-web-extension"].contains(message.frameInfo.securityOrigin.protocol),
              let text = message.body as? String, !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// JS polyfill that overrides clipboard APIs to use the native bridge.
    /// Covers extensions that use web APIs instead of native messaging.
    static let polyfillSource = """
    (function() {
        if (window.__nookClipboardInstalled) return;
        window.__nookClipboardInstalled = true;

        var bridge = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(handlerName);
        if (!bridge) return;

        function nookCopy(text) {
            try { bridge.postMessage(text); return true; } catch(e) { return false; }
        }

        // Override navigator.clipboard.writeText
        if (navigator.clipboard) {
            var _origWrite = navigator.clipboard.writeText;
            navigator.clipboard.writeText = function(text) {
                return nookCopy(text) ? Promise.resolve()
                    : (_origWrite ? _origWrite.call(navigator.clipboard, text) : Promise.reject());
            };
        }

        // Override document.execCommand('copy') — check both selection and active textarea/input
        var _origExec = document.execCommand.bind(document);
        document.execCommand = function(cmd) {
            if (cmd === 'copy' || cmd === 'cut') {
                var text = '';
                var sel = window.getSelection();
                if (sel && sel.toString()) {
                    text = sel.toString();
                } else if (document.activeElement) {
                    var el = document.activeElement;
                    if (el.tagName === 'TEXTAREA' || el.tagName === 'INPUT') {
                        text = el.value.substring(el.selectionStart, el.selectionEnd) || el.value;
                    }
                }
                if (text && nookCopy(text)) return true;
            }
            return _origExec.apply(document, arguments);
        };

        // Capture-phase copy event listener as fallback
        document.addEventListener('copy', function(e) {
            var text = '';
            if (document.activeElement) {
                var el = document.activeElement;
                if ((el.tagName === 'TEXTAREA' || el.tagName === 'INPUT') && el.value) {
                    text = el.value.substring(el.selectionStart, el.selectionEnd) || el.value;
                }
            }
            if (!text) {
                var sel = window.getSelection();
                if (sel) text = sel.toString();
            }
            if (text) nookCopy(text);
        }, true);
    })();
    """

    /// Install the clipboard bridge on a popup webview.
    static func install(on webView: WKWebView, retainedBy manager: ExtensionManager) {
        let handler = manager.popupClipboardHandler ?? PopupClipboardHandler()
        manager.popupClipboardHandler = handler

        let ucc = webView.configuration.userContentController
        ucc.removeScriptMessageHandler(forName: handlerName)
        ucc.add(handler, name: handlerName)

        // Inject polyfill after page loads (evaluateJavaScript for current load)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak webView] in
            webView?.evaluateJavaScript(polyfillSource, completionHandler: nil)
        }
    }

    /// The bridge in a user content controller a view will own alone: the polyfill runs at the end of every document
    /// it loads, so a slow or reloaded page keeps it.
    static func install(in controller: WKUserContentController, retainedBy manager: ExtensionManager) {
        let handler = manager.popupClipboardHandler ?? PopupClipboardHandler()
        manager.popupClipboardHandler = handler
        controller.add(handler, name: handlerName)
        controller.addUserScript(WKUserScript(source: polyfillSource, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    }
}

// MARK: - Popup UI Delegate

class PopupUIDelegate: NSObject, WKUIDelegate {
    weak var webView: WKWebView?
    /// Who the extension's own pages speak as in their dialogs.
    var extensionName: String?
    /// Off for the toolbar popover: a sheet on its window took no clicks while the browser window was key, so there an
    /// alert returns at once, a confirm gets false and a prompt nil, and no file picker opens, as before.
    var presentsDialogs = true
    /// From the second dialog on, the person may stop them, so `while(1) alert()` cannot hold the window.
    private var dialogCount = 0
    private var dialogsSuppressed = false

    init(webView: WKWebView) {
        self.webView = webView
        super.init()
    }

    // MARK: - Dialogs and file pickers, as a tab's page has them

    /// The app's presenter, while this page shows dialogs and the person has not stopped them.
    private var dialogs: AlertPresenter? {
        presentsDialogs && !dialogsSuppressed ? ExtensionSetRegistry.shared.browserManager : nil
    }

    /// The extension for its own frames, else the frame's host, so an embedded site cannot speak as the extension.
    private func speaker(_ frame: WKFrameInfo) -> String {
        ["webkit-extension", "safari-web-extension"].contains(frame.securityOrigin.protocol)
            ? extensionName ?? "" : frame.securityOrigin.host
    }

    private func nextSuppressor() -> (() -> Void)? {
        dialogCount += 1
        return dialogCount > 1 ? { [weak self] in self?.dialogsSuppressed = true } : nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        guard let dialogs else { return completionHandler() }
        dialogs.presentAlert(message: message, host: speaker(frame), over: webView, onSuppress: nextSuppressor(),
                             completion: completionHandler)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        guard let dialogs else { return completionHandler(false) }
        dialogs.presentConfirm(message: message, host: speaker(frame), over: webView, onSuppress: nextSuppressor(),
                               completion: completionHandler)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        guard let dialogs else { return completionHandler(nil) }
        dialogs.presentPrompt(prompt: prompt, defaultText: defaultText, host: speaker(frame), over: webView,
                              onSuppress: nextSuppressor(), completion: completionHandler)
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        guard presentsDialogs, let presenter = ExtensionSetRegistry.shared.browserManager else { return completionHandler(nil) }
        presenter.presentOpenPanel(allowsMultipleSelection: parameters.allowsMultipleSelection,
                                   allowsDirectories: parameters.allowsDirectories, over: webView,
                                   completion: completionHandler)
    }

    #if os(macOS)
    func webView(_ webView: WKWebView, contextMenu: NSMenu) -> NSMenu {
        let reloadItem = NSMenuItem(
            title: "Reload Extension Popup",
            action: #selector(reloadPopup),
            keyEquivalent: "r"
        )
        reloadItem.target = self

        let menu = NSMenu()
        menu.addItem(reloadItem)
        menu.addItem(.separator())
        for item in contextMenu.items {
            menu.addItem(item.copy() as! NSMenuItem)
        }
        return menu
    }
    #endif

    @objc private func reloadPopup() {
        webView?.reload()
    }
}
