// Licensed under GPL-3.0. See LICENSE.
//
//  ExtensionFrameHost.swift
//  Nook
//
//  A store build's side panel may frame its own site, and the site may demand `frame-ancestors
//  chrome-extension://<id>`: under Nook's `webkit-extension://` origin WebKit refuses the frame, and
//  under the Chrome origin it blocks every script of the framed page, since it applies its Manifest V3
//  policy to every document of an MV3 extension page's view. A view of an MV2 context with the
//  Chrome origin shows the site and runs it (all three measured). So Nook generates a companion extension for the
//  store build, loads it in the same controller, and shows the framed address in a view of it laid
//  over the panel's frame; the two pages talk through Nook (`hostedFrames` in the shim). Remove when
//  WebKit stops applying its MV3 policy to framed web documents.
//
//  `registerCustomURLScheme("chrome-extension")`, which `baseURL` requires (it throws otherwise), makes that
//  scheme one WebKit's match patterns take, for the whole process: the wrapper page is then an extension page
//  as any other, and `WKWebExtension.MatchPattern.mayBeGranted` says what keeps other extensions' scripts out
//  of those, and the one case that stays. `<all_urls>` and `*://*/*` scripts never run in the wrapper page, and
//  its tab is announced to the store build alone, so no other extension's `scripting.executeScript` can name it.
//  ponytail: the case that stays, stated at `WKWebExtension.MatchPattern.mayBeGranted`, reaches the wrapper page and
//  what the panel and its site say through it. An extension in that case by an http or https grant runs in the site's
//  own pages already; one in it by a `file://` grant does not. It goes when that case does.
//

import AppKit
import NookSettings
import NookWeb
import WebKit

@MainActor
final class ExtensionFrameHost {
    /// The message handler the panel's page and the wrapper page post to.
    static let handlerName = "nookFrameHost"
    /// Delivers `d` to the page as a `nook-frame` event and answers what a listener put in `d.answer`.
    static let dispatch = "dispatchEvent(new CustomEvent('nook-frame', { detail: d })); return d.answer === undefined ? null : d.answer;"

    private weak var manager: ExtensionManager?
    /// One per store build, by its id. Made the first time one of its panels needs it, and gone with the extension.
    private final class Companion {
        var context: WKWebExtensionContext?
        var waiting: [(WKWebExtensionContext?) -> Void] = []
    }

    /// The folder of a store build's companion.
    private func folder(for id: String) -> URL? {
        manager?.getExtensionsDirectory().appendingPathComponent("FrameHost", isDirectory: true).appendingPathComponent(id, isDirectory: true)
    }
    private var companions: [String: Companion] = [:]

    init(manager: ExtensionManager) {
        self.manager = manager
    }

    /// The hosts whose frames Nook shows for `context`: a store build's own sites. A sideload, even one with a store
    /// build's key, has none: the Chrome origin is given only to an id the store proved.
    func hosts(for context: WKWebExtensionContext) -> [(host: String, subdomains: Bool)] {
        guard let manager, manager.hasStoreVerifiedChromeID(context) else { return [] }
        return ExtensionCompatSiteCookies.hosts(inManifest: context.webExtension.manifest)
    }

    // MARK: - The companion

    /// The companion of `context`, made the first time it is asked for; nil when it cannot be made.
    func companion(for context: WKWebExtensionContext, _ done: @escaping (WKWebExtensionContext?) -> Void) {
        let id = context.uniqueIdentifier
        if let entry = companions[id] {
            if let made = entry.context { return done(made) }
            entry.waiting.append(done)
            return
        }
        let entry = Companion()
        entry.waiting = [done]
        companions[id] = entry
        Task { @MainActor [weak self] in
            let made = await self?.make(for: context)
            let current = self?.companions[id] === entry
            if current { entry.context = made }
            // The extension went meanwhile, or the companion could not be made: the next panel tries again.
            if !current || made == nil {
                if let made, !current { try? self?.manager?.extensionController?.unload(made) }
                if current { self?.companions[id] = nil }
                // Only with no newer companion of the extension, whose files these may be by now.
                if !current, self?.companions[id] == nil, let folder = self?.folder(for: id) {
                    try? FileManager.default.removeItem(at: folder)
                }
            }
            let waiting = entry.waiting
            entry.waiting = []
            waiting.forEach { $0(current ? made : nil) }
        }
    }

    /// The store build unloaded (disabled, removed, updated or reloaded): its companion goes too.
    func unload(_ context: WKWebExtensionContext) {
        guard let entry = companions.removeValue(forKey: context.uniqueIdentifier), let made = entry.context else { return }
        try? manager?.extensionController?.unload(made)
        // Written again the next time a panel needs it.
        if let folder = folder(for: context.uniqueIdentifier) { try? FileManager.default.removeItem(at: folder) }
    }

    /// A folder Nook writes: an MV2 manifest that asks for nothing and runs nothing in the background, and the wrapper
    /// page. Its context names itself as Nook's and takes the store build's Chrome origin. No list of Nook's knows it:
    /// those read the manager's contexts and the install store, and this one is in neither.
    private func make(for context: WKWebExtensionContext) async -> WKWebExtensionContext? {
        let id = context.uniqueIdentifier
        // The Chrome origin goes only to an id the store proved.
        guard let manager, manager.hasStoreVerifiedChromeID(context), let controller = manager.extensionController, context.isLoaded,
              let base = URL(string: "chrome-extension://\(id)"), let folder = folder(for: id) else { return nil }
        let name = "Nook frame host for \(context.webExtension.displayName ?? id)"
        let manifest: [String: Any] = [
            "manifest_version": 2, "name": name, "version": "1.0",
            "description": "Shows the site this extension frames in its side panel with the extension's own origin.",
        ]
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: manifest).write(to: folder.appendingPathComponent("manifest.json"))
            try Data(Self.wrapperPage.utf8).write(to: folder.appendingPathComponent(Self.wrapperFile))
            try Data(Self.wrapperScript.utf8).write(to: folder.appendingPathComponent("frame.js"))
        } catch {
            ExtensionManager.logger.error("Frame host for \(id, privacy: .public) not written: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        // WebKit takes a context's origin only in a scheme it knows.
        WKWebExtension.MatchPattern.registerCustomURLScheme("chrome-extension")
        guard let package = try? await WKWebExtension(resourceBaseURL: folder), context.isLoaded else { return nil }
        let companion = WKWebExtensionContext(for: package)
        // Never a Chrome id, so never mistaken for an installed extension.
        companion.uniqueIdentifier = "nook-frame-host-" + id
        companion.baseURL = base
        do {
            try controller.load(companion)
        } catch {
            ExtensionManager.logger.error("Frame host for \(id, privacy: .public) not loaded: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        ExtensionManager.logger.debug("Frame host for \(id, privacy: .public) loaded")
        return companion
    }

    static let wrapperFile = "frame.html"
    private static let wrapperPage = """
    <!doctype html><meta charset="utf-8"><title>Frame host</title>
    <style>html,body{margin:0;height:100%;overflow:hidden}iframe{display:block;border:0;width:100%;height:100%}</style>
    <body><script src="frame.js"></script></body>
    """
    /// Frames the address in its own query with the frame's attributes, and relays: what the framed page posts to its
    /// parent, and its ports, go to Nook as JSON; what Nook hands it is posted to the frame. It evaluates nothing.
    private static let wrapperScript = """
    (function () {
      'use strict';
      var nook = window.webkit && webkit.messageHandlers && webkit.messageHandlers.\(handlerName);
      var q = new URLSearchParams(location.search), frame = document.createElement('iframe'), ports = {}, made = 0;
      if (!nook || !q.get('src')) return;
      function send(m) { try { nook.postMessage(m); } catch (e) {} }
      // A message JSON cannot carry is dropped with one warning that names its type, as the panel's side does.
      function json(v) {
        try { var d = JSON.stringify(v); if (d !== undefined) return d; } catch (e) {}
        console.warn('Nook: a message from the hosted frame cannot cross as JSON and was dropped: ' +
          (v && typeof v === 'object' && typeof v.type === 'string' ? v.type : typeof v));
        return undefined;
      }
      function relay(port, key) {
        ports[key] = port;
        port.onmessage = function (e) { var d = json(e.data); if (d !== undefined) send({ op: 'port', key: key, data: d }); };
      }
      ['allow', 'sandbox', 'referrerpolicy', 'name'].forEach(function (k) { if (q.has(k)) frame.setAttribute(k, q.get(k)); });
      frame.src = q.get('src');
      frame.addEventListener('load', function () { send({ op: 'loaded' }); });
      // Only the frame Nook hosts speaks to the panel: a frame inside it is not its parent's.
      addEventListener('message', function (e) {
        if (e.source !== frame.contentWindow) return;
        var d = json(e.data);
        if (d === undefined) return;
        var keys = Array.prototype.map.call(e.ports || [], function (p) { var k = 'f' + made++; relay(p, k); return k; });
        send({ op: 'message', data: d, origin: e.origin, ports: keys });
      });
      addEventListener('nook-frame', function (e) {
        var m = e.detail || {};
        try {
          if (m.op === 'post') {
            var transfer = (m.ports || []).map(function (k) { var c = new MessageChannel(); relay(c.port1, k); return c.port2; });
            frame.contentWindow.postMessage(JSON.parse(m.data), m.targetOrigin, transfer);
          } else if (m.op === 'port' && ports[m.key]) {
            ports[m.key].postMessage(JSON.parse(m.data));
          }
        } catch (x) {}
      });
      document.body.appendChild(frame);
      send({ op: 'ready' });
    })();
    """

    // MARK: - A hosted frame

    /// The panel page's end of the relay. Its page posts here from the shim; this hands the message to the frame the
    /// panel hosts now. Only the panel's own document, never a frame in it.
    final class PanelLink: NSObject, WKScriptMessageHandler {
        weak var panelView: WKWebView?
        weak var hosted: HostedFrame?

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let panelView, message.webView === panelView, message.frameInfo.isMainFrame,
                  let body = message.body as? [String: Any], let hosted, body["token"] as? String == hosted.token
            else { return }
            hosted.fromPanel(body)
        }
    }

    /// One of the extension's own sites, framed in a panel, in a view of the companion laid over the frame's box. To
    /// WebKit the view is a tab in no window of the real extension, as the panel is, so a message the extension's content
    /// scripts send from the framed page reaches its worker with no `sender.tab`, as from Chrome's panel.
    final class HostedFrame: PopupUIDelegate, WKNavigationDelegate, WKScriptMessageHandler {
        let token: String
        let view: WKWebView
        /// Opens an address in a tab of the panel's window.
        var openTab: ((URL) -> Void)?
        /// The frame left the panel's page; the panel lets go of this.
        var gone: (() -> Void)?
        /// The page in front became visible: the panel may hand it the keyboard.
        var showed: (() -> Void)?
        /// It is about to hide: keys it has must go somewhere first, or AppKit leaves them with the window.
        var hiding: (() -> Void)?
        /// Its web process went.
        var crashed: (() -> Void)?
        private let wrapper: URL
        private let tab: ExtensionCompatOffscreen.HiddenTab
        /// The extension's own sites: the only origins a message from the framed page may carry.
        private let hosts: [(host: String, subdomains: Bool)]
        private weak var context: WKWebExtensionContext?
        private weak var panelView: WKWebView?
        private var ready = false, loaded = false, shown = false, ended = false
        /// What the panel sent before the wrapper page was ready, and its data's UTF-16 units in all.
        private var queued: [[String: Any]] = [], queuedUnits = 0

        /// Nil for an address that is not one of `hosts` over https, for a `sandbox` the wrapper cannot pass on, or when the
        /// companion has no configuration.
        init?(_ address: URL, hosts: [(host: String, subdomains: Bool)], attributes: [String: Any], token: String,
              context: WKWebExtensionContext, companion: WKWebExtensionContext, over panelView: WKWebView,
              sawTab: @escaping (UUID, WKWebExtensionContext) -> Void) {
            // The wrapper frames what is in its address: only an address of the extension's own sites goes there.
            guard address.scheme == "https", let host = address.host, ExtensionCompatSiteCookies.covers(host, hosts),
                  let query = ExtensionCompatSidePanel.hostedFrameQuery(address, attributes: attributes),
                  let configuration = companion.webViewConfiguration,
                  var components = URLComponents(url: companion.baseURL.appendingPathComponent(ExtensionFrameHost.wrapperFile),
                                                 resolvingAgainstBaseURL: false)
            else { return nil }
            components.percentEncodedQuery = query
            guard let wrapper = components.url else { return nil }
            // Handlers are keyed by name, so the view gets a controller of its own, as the panel's does.
            configuration.userContentController = WKUserContentController()
            // As the panel's: an agent run may live in it while another tab is selected.
            configuration.preferences.inactiveSchedulingPolicy = .none
            let view = PanelWebView(frame: .zero, configuration: configuration)
            view.isInspectable = true
            view.customUserAgent = PlatformUserAgent.custom
            self.token = token
            self.view = view
            self.wrapper = wrapper
            self.context = context
            self.panelView = panelView
            self.hosts = hosts
            tab = ExtensionCompatOffscreen.HiddenTab(view: view, owner: context.uniqueIdentifier, sawTab: sawTab)
            super.init(webView: view)
            extensionName = context.webExtension.displayName
            configuration.userContentController.add(WeakScriptHandler(self), name: ExtensionFrameHost.handlerName)
            view.navigationDelegate = self
            view.uiDelegate = self
            view.isHidden = true
            view.autoresizingMask = [.width, .height]
            panelView.addSubview(view)
            layout(attributes)
            // The real extension's tab, told to it alone, as the panel's is.
            context.didOpenTab(tab)
            view.load(URLRequest(url: wrapper))
        }

        /// The panel closed, the frame went, or another replaced it: the view, its tab and its handlers go.
        func end() {
            guard !ended else { return }
            ended = true
            context?.didCloseTab(tab, windowIsClosing: false)
            view.navigationDelegate = nil
            view.uiDelegate = nil
            view.configuration.userContentController.removeAllScriptMessageHandlers()
            view.stopLoading()
            let listed = !view.isHidden
            view.removeFromSuperview()
            if listed { childrenChanged() }
        }

        // Both pages are untrusted input here: every field is checked for its kind and its size before it is used.
        /// The most a message carries, in UTF-16 units: a tool result with a screenshot is a few megabytes.
        private static let dataLimit = 32 << 20
        private static let portLimit = 16
        /// A string field, or nil; one over its limit is dropped with a warning in the console of the page that sent it.
        private func text(_ value: Any?, _ name: String, limit: Int = 2048, from page: WKWebView?) -> String? {
            guard let string = value as? String else { return nil }
            guard string.utf16.count <= limit else {
                warn("its \(name) is over \(limit) UTF-16 units", in: page)
                return nil
            }
            return string
        }
        /// A message's port keys: none when the field is missing, nil when it is anything but a short list of short strings.
        private func portKeys(_ value: Any?, from page: WKWebView?) -> [String]? {
            guard let value else { return [] }
            guard let list = value as? [Any] else { return nil }
            guard list.count <= Self.portLimit else {
                warn("it carries more than \(Self.portLimit) ports", in: page)
                return nil
            }
            let keys = list.compactMap { $0 as? String }
            guard keys.count == list.count else { return nil }
            // One warning for the message, however many keys are too long.
            guard keys.allSatisfy({ $0.utf16.count <= 64 }) else {
                warn("a port key is over 64 UTF-16 units", in: page)
                return nil
            }
            return keys
        }
        private func warn(_ why: String, in page: WKWebView?) {
            page?.callAsyncJavaScript("console.warn(m)", arguments: ["m": "Nook: a message to or from the hosted frame was dropped: \(why)."],
                                      in: nil, in: .page, completionHandler: nil)
        }

        /// From the panel's page: the frame's box and whether it shows, a message for the framed page, or one on a port.
        fileprivate func fromPanel(_ body: [String: Any]) {
            switch body["op"] as? String {
            case "box":
                layout(body)
            case "post":
                guard let data = text(body["data"], "data", limit: Self.dataLimit, from: panelView),
                      let target = text(body["targetOrigin"], "target origin", from: panelView),
                      let ports = portKeys(body["ports"], from: panelView) else { return }
                toWrapper(["op": "post", "data": data, "targetOrigin": target, "ports": ports])
            case "port":
                guard let key = text(body["key"], "port key", limit: 64, from: panelView),
                      let data = text(body["data"], "data", limit: Self.dataLimit, from: panelView) else { return }
                toWrapper(["op": "port", "key": key, "data": data])
            default:
                break
            }
        }

        /// The frame's box from the panel's page, refused unless it is a finite rectangle (`hostedFrameBox`).
        private func layout(_ box: [String: Any]) {
            guard let panelView, !ended,
                  let (state, frame) = ExtensionCompatSidePanel.hostedFrameBox(
                      box, in: panelView.bounds, scale: panelView.pageZoom * panelView.magnification, flipped: panelView.isFlipped)
            else { return }
            if state == "gone" {
                gone?()
                return
            }
            view.frame = frame
            shown = state == "shown" && !frame.isEmpty
            updateVisibility()
        }

        /// Shown once its frame shows and the framed page has loaded: until then the panel's own page shows through.
        private func updateVisibility() {
            let visible = shown && loaded && !ended
            guard view.isHidden == visible else { return }
            if !visible { hiding?() }
            view.isHidden = !visible
            childrenChanged()
            if visible { showed?() }
        }

        /// The panel's view lists this one among its accessibility children while it shows. Without this post an
        /// observer of the app heard nothing when that list changed.
        private func childrenChanged() {
            guard let panelView else { return }
            NSAccessibility.post(element: panelView, notification: .layoutChanged)
        }

        private func toWrapper(_ detail: [String: Any]) {
            guard ready else {
                // A wrapper that never loads must not hold all a panel posts meanwhile.
                let size = (detail["data"] as? String)?.utf16.count ?? 0
                guard ExtensionCompatSidePanel.hostedFrameMayQueue(size, behind: queued.count, of: queuedUnits, limit: Self.dataLimit) else {
                    return warn("the frame is not ready, and as much as may wait for it already does", in: panelView)
                }
                queuedUnits += size
                return queued.append(detail)
            }
            view.callAsyncJavaScript(ExtensionFrameHost.dispatch, arguments: ["d": detail], in: nil, in: .page, completionHandler: nil)
        }

        private func toPanel(_ detail: [String: Any]) {
            var detail = detail
            detail["token"] = token
            panelView?.callAsyncJavaScript(ExtensionFrameHost.dispatch, arguments: ["d": detail], in: nil, in: .page, completionHandler: nil)
        }

        // MARK: WKScriptMessageHandler

        /// From the wrapper only: the site it frames sees the same handler and must not speak as it.
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard !ended, message.webView === view, message.frameInfo.isMainFrame,
                  message.frameInfo.securityOrigin.protocol == wrapper.scheme, message.frameInfo.securityOrigin.host == wrapper.host,
                  let body = message.body as? [String: Any] else { return }
            switch body["op"] as? String {
            case "ready":
                ready = true
                let waiting = queued
                queued = []
                queuedUnits = 0
                waiting.forEach(toWrapper)
            case "loaded":
                loaded = true
                updateVisibility()
            case "message":
                guard let data = text(body["data"], "data", limit: Self.dataLimit, from: view),
                      let origin = text(body["origin"], "origin", from: view),
                      let ports = portKeys(body["ports"], from: view) else { return }
                // Only an origin a framed page of the extension's own sites can have: a script that reached the wrapper
                // must not show the panel another, such as the panel's own.
                guard ExtensionCompatSiteCookies.isSiteOrigin(origin, hosts) else {
                    return warn("its origin is not one of the extension's sites", in: view)
                }
                toPanel(["op": "message", "data": data, "origin": origin, "ports": ports])
            case "port":
                guard let key = text(body["key"], "port key", limit: 64, from: view),
                      let data = text(body["data"], "data", limit: Self.dataLimit, from: view) else { return }
                toPanel(["op": "port", "key": key, "data": data])
            default:
                break
            }
        }

        // MARK: WKNavigationDelegate

        /// The wrapper stays the page Nook gave it, and the framed page anywhere its frame goes. Anything else for the top
        /// opens in a tab of the panel's window.
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard navigationAction.targetFrame?.isMainFrame == true, navigationAction.request.url != wrapper
            else { return decisionHandler(.allow) }
            decisionHandler(.cancel)
            if let url = navigationAction.request.url, !url.absoluteString.isEmpty, url.absoluteString != "about:blank" { openTab?(url) }
        }

        /// The panel decides what is left (it shares the panel's web process, measured).
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            crashed?()
        }

        // MARK: WKUIDelegate

        /// `window.open` and `target=_blank` open a tab.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = navigationAction.request.url, !url.absoluteString.isEmpty, url.absoluteString != "about:blank" { openTab?(url) }
            return nil
        }

        /// No "Reload Extension Popup": the site is the panel's, not a popup.
        override func webView(_ webView: WKWebView, contextMenu: NSMenu) -> NSMenu { contextMenu }

        /// The camera and the microphone as a tab of the site gets them: the person's answer for the host, else WebKit
        /// asks.
        func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                     initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                     decisionHandler: @escaping (WKPermissionDecision) -> Void) {
            guard let settings = ExtensionSetRegistry.shared.browserManager?.nookSettings else { return decisionHandler(.deny) }
            let needed: [SitePermission] = switch type {
            case .camera: [.camera]
            case .microphone: [.microphone]
            default: [.camera, .microphone]
            }
            // The frame that asks, whichever origin WebKit passes.
            let policies = needed.map { settings.permission($0, for: frame.securityOrigin.host) }
            decisionHandler(policies.contains(.block) ? .deny : policies.allSatisfy { $0 == .allow } ? .grant : .prompt)
        }
    }
}

/// Holds a message handler weakly: a user content controller keeps its handlers, and the handler keeps the view.
final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    private weak var target: (any WKScriptMessageHandler)?
    init(_ target: any WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
