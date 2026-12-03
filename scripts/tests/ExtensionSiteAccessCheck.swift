// Licensed under GPL-3.0. See LICENSE.
//
//  swiftc Nook/Managers/ExtensionManager/ExtensionSiteAccess.swift scripts/tests/ExtensionSiteAccessCheck.swift -o /tmp/x && /tmp/x
//
//  An extension with "tabs" and no hosts makes WebKit ask for each tab's site. A site the person
//  allowed must be saved and, restored into a fresh context, must answer tabs.get with no prompt.
//  Cancel must stop the asking until quit, every website must cover sites never asked about, and
//  a reset must make all of them ask again.
//  Each launch is its own controller; the tab is an adapter that only reports a URL.

import AppKit
import WebKit

final class Window: NSObject, WKWebExtensionWindow {
    var tab: Tab?
    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { tab.map { [$0] } ?? [] }
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { tab }
}

final class Tab: NSObject, WKWebExtensionTab {
    var address: URL?
    weak var owner: Window?
    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { owner }
    func url(for context: WKWebExtensionContext) -> URL? { address }
    func isSelected(for context: WKWebExtensionContext) -> Bool { true }
}

/// One launch of the app: a controller, the extension loaded in it, one window with one tab.
@MainActor
final class Launch: NSObject, WKWebExtensionControllerDelegate {
    let controller = WKWebExtensionController(configuration: .nonPersistent())
    let window = Window()
    let tab = Tab()
    var context: WKWebExtensionContext!
    enum Answer { case allow, everyWebsite, cancel }
    var answer = Answer.allow
    var prompts = 0
    var saved: Set<String> = []
    var restored: Set<String> = []
    private var wantsGet = false
    private var waiting: CheckedContinuation<String?, Never>?

    func start(_ package: URL, restoring: Set<String>) async {
        let webExtension = try! await WKWebExtension(resourceBaseURL: package)
        context = WKWebExtensionContext(for: webExtension)
        for permission in webExtension.requestedPermissions { context.setPermissionStatus(.grantedExplicitly, for: permission) }
        for pattern in webExtension.allRequestedMatchPatterns { context.setPermissionStatus(.grantedExplicitly, for: pattern) }
        restored = ExtensionSiteAccess.restore(restoring, to: context)
        controller.delegate = self
        try! controller.load(context)
        try! await context.loadBackgroundContent()
        window.tab = tab
        tab.owner = window
        controller.didOpenWindow(window)
        controller.didFocusWindow(window)
        controller.didOpenTab(tab)
        controller.didActivateTab(tab, previousActiveTab: nil)
    }

    func stop() { try? controller.unload(context) }

    /// The URL the extension's tabs.get reports for the tab at `address`, nil when WebKit hides it.
    func tabsGet(_ address: String) async -> String? {
        tab.address = URL(string: address)
        controller.didChangeTabProperties([.URL], for: tab)
        return await withCheckedContinuation { waiting = $0; wantsGet = true }
    }

    func webExtensionController(_ controller: WKWebExtensionController, openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] { [window] }
    func webExtensionController(_ controller: WKWebExtensionController, focusedWindowFor extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { window }

    // Answers as ExtensionManager does: nothing for a request with no tab, `answer` for one with a tab.
    func webExtensionController(
        _ controller: WKWebExtensionController, promptForPermissionToAccess urls: Set<URL>, in tab: (any WKWebExtensionTab)?,
        for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Set<URL>, Date?) -> Void
    ) {
        guard tab != nil else { return completionHandler([], nil) }
        prompts += 1
        switch answer {
        case .cancel:
            ExtensionSiteAccess.refuse(urls, in: extensionContext)
            return completionHandler([], nil)
        case .everyWebsite:
            saved.formUnion(ExtensionSiteAccess.allowEveryWebsite(extensionContext))
        case .allow:
            break
        }
        saved.formUnion(ExtensionSiteAccess.granted(to: extensionContext) { completionHandler(urls, nil) })
    }

    // The background script asks what to do next and reports what tabs.get answered.
    func webExtensionController(
        _ controller: WKWebExtensionController, sendMessage message: Any, toApplicationWithIdentifier applicationIdentifier: String?,
        for extensionContext: WKWebExtensionContext, replyHandler: @escaping (Any?, (any Error)?) -> Void
    ) {
        let message = message as? [String: Any] ?? [:]
        if message["type"] as? String == "result" {
            waiting?.resume(returning: message["url"] as? String)
            waiting = nil
        }
        replyHandler(["get": wantsGet && message["type"] as? String == "next"], nil)
        if message["type"] as? String == "next" { wantsGet = false }
    }
}

@main
struct ExtensionSiteAccessCheck {
    static let background = """
    async function step() {
      try {
        const next = await chrome.runtime.sendNativeMessage('check', {type: 'next'});
        if (next && next.get) {
          let url = null;
          try { url = (await chrome.tabs.get((await chrome.tabs.query({}))[0].id)).url || null; } catch (e) {}
          await chrome.runtime.sendNativeMessage('check', {type: 'result', url});
        }
      } catch (e) {}
      setTimeout(step, 50);
    }
    step();
    """

    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let package = FileManager.default.temporaryDirectory.appendingPathComponent("site-access-\(getpid())")
        try! FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try! #"{"manifest_version":3,"name":"Tabs only","version":"1","permissions":["tabs","nativeMessaging"],"host_permissions":["https://own.test/*"],"background":{"service_worker":"bg.js"}}"#
            .write(to: package.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try! background.write(to: package.appendingPathComponent("bg.js"), atomically: true, encoding: .utf8)

        Task { @MainActor in
            // First launch: one prompt for the site, none for its next page, and the site is saved.
            let first = Launch()
            await first.start(package, restoring: [])
            let allowed = await first.tabsGet("https://site-a.test/one")
            precondition(allowed == "https://site-a.test/one", "an allowed tab's URL stayed hidden")
            precondition(first.prompts == 1, "expected one prompt for a new site, got \(first.prompts)")
            _ = await first.tabsGet("https://site-a.test/two")
            precondition(first.prompts == 1, "the same site asked again within a launch")
            precondition(!first.saved.isEmpty, "nothing to save after Allow")
            let site = first.saved

            // Cancel: the site stays hidden, stops asking for this launch, and nothing is saved.
            first.answer = .cancel
            let refused = await first.tabsGet("https://site-c.test/one")
            precondition(refused == nil && first.prompts == 2, "Cancel showed the URL or did not ask")
            let refusedAgain = await first.tabsGet("https://site-c.test/two")
            precondition(refusedAgain == nil && first.prompts == 2, "a cancelled site asked again within a launch")
            precondition(first.saved == site, "Cancel saved \(first.saved.subtracting(site))")
            first.stop()

            // Next launch with the saved sites: no prompt for that site, and the cancelled one asks again.
            let second = Launch()
            await second.start(package, restoring: site.union(["*://*/*", "<all_urls>", "nonsense"]))
            precondition(second.restored == site, "restored \(second.restored.sorted()), saved \(site.sorted())")
            let kept = await second.tabsGet("https://site-a.test/three")
            precondition(kept == "https://site-a.test/three", "a restored site's URL stayed hidden")
            precondition(second.prompts == 0, "a saved site asked again after relaunch")
            second.answer = .cancel
            _ = await second.tabsGet("https://site-c.test/")
            precondition(second.prompts == 1, "a cancelled site must ask again after relaunch, got \(second.prompts) prompts")
            let relaunchPrompts = second.prompts

            // Every website: answered at one site, it covers a site never asked about and the cancelled one.
            second.answer = .everyWebsite
            _ = await second.tabsGet("https://site-b.test/")
            precondition(second.prompts == 2 && second.saved.contains(ExtensionSiteAccess.everyWebsite), "every website was not saved")
            let other = await second.tabsGet("https://site-d.test/")
            let cancelled = await second.tabsGet("https://site-c.test/")
            precondition(other == "https://site-d.test/" && cancelled == "https://site-c.test/", "every website left a site hidden")
            precondition(second.prompts == 2, "a site asked after every website was allowed")
            second.stop()

            // Every website survives a relaunch, and a reset makes every site ask again. The manifest's own
            // host does not, even after the wider grant a navigation adds for it (grantExtensionAccessToURL).
            let third = Launch()
            await third.start(package, restoring: site.union(second.saved))
            let everywhere = await third.tabsGet("https://site-e.test/")
            precondition(everywhere == "https://site-e.test/" && third.prompts == 0, "every website was not restored")
            third.context.setPermissionStatus(.grantedExplicitly, for: URL(string: "https://own.test/page")!)
            ExtensionSiteAccess.reset(third.context)
            third.answer = .cancel
            _ = await third.tabsGet("https://site-e.test/")
            _ = await third.tabsGet("https://site-a.test/")
            precondition(third.prompts == 2, "after a reset both sites must ask, got \(third.prompts) prompts")
            let own = await third.tabsGet("https://own.test/page")
            precondition(own == "https://own.test/page" && third.prompts == 2, "a reset took the manifest's own host")
            ExtensionSiteAccess.reset(third.context)
            _ = await third.tabsGet("https://site-a.test/")
            precondition(third.prompts == 3, "a reset must also forget a Cancel")
            third.stop()

            // A launch that restores nothing shows what the save is for.
            let bare = Launch()
            await bare.start(package, restoring: [])
            _ = await bare.tabsGet("https://site-a.test/one")
            if bare.prompts == 0 { print("note: this WebKit kept the grant itself; saving it may be redundant") }

            print("saved \(site.sorted()); relaunch prompts: restored \(relaunchPrompts - 1), not restored \(bare.prompts)")
            print("ExtensionSiteAccessCheck passed")
            exit(0)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { fatalError("timed out") }
        app.run()
    }
}
