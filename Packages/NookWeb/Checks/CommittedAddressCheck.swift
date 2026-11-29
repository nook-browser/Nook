// Licensed under GPL-3.0. See LICENSE.
//
//  CommittedAddressCheck.swift
//  Nook
//
//  The address of the document a page shows, which chrome.debugger decides access on, while the
//  page changes it itself and while another load is pending. Real web views, a server on this Mac:
//
//    swiftc -parse-as-library Packages/NookWeb/Sources/NookWeb/CommittedAddress.swift \
//           Packages/NookWeb/Checks/CommittedAddressCheck.swift -o /tmp/committed-address && /tmp/committed-address
//

import AppKit
import Network
import WebKit

@main
struct CommittedAddressCheck {
    @MainActor static func main() async {
        rules()
        await sameDocumentChangeKeepsCommittedOrigin()
        print("CommittedAddressCheck passed")
        exit(0)
    }

    @MainActor static func rules() {
        func after(_ new: String, from committed: String?) -> String? {
            CommittedAddress.afterSameDocumentChange(to: URL(string: new)!, from: committed.map { URL(string: $0)! })?.absoluteString
        }
        precondition(after("https://bank.test/b#x", from: "https://bank.test/a") == "https://bank.test/b#x")
        precondition(after("HTTPS://BANK.test/b", from: "https://bank.test/a") == "HTTPS://BANK.test/b")
        precondition(after("about:blank#x", from: "about:blank") == "about:blank#x")
        // Another origin is a load still pending, never the document.
        for other in ["https://attacker.test/hang", "http://bank.test/a", "https://bank.test:8443/a", "https://sub.bank.test/a"] {
            precondition(after(other, from: "https://bank.test/a") == "https://bank.test/a", other)
        }
        precondition(after("https://bank.test/a", from: nil) == nil, "nothing committed, nothing to follow")

        // The session's address follows the view; the committed one follows the page's history item, also when the
        // session already shows what the view names: a pending load's address.
        let bank = URL(string: "https://bank.test/a")!, pushed = URL(string: "https://bank.test/b")!
        let hang = URL(string: "https://attacker.test/hang")!
        var change = CommittedAddress.afterSameDocumentChange(view: pushed, item: pushed, shown: bank, committed: bank)
        precondition(change.shown == pushed && change.committed == pushed)
        change = CommittedAddress.afterSameDocumentChange(view: hang, item: pushed, shown: hang, committed: bank)
        precondition(change.shown == nil && change.committed == pushed, "with a load pending: \(change)")
        change = CommittedAddress.afterSameDocumentChange(view: hang, item: nil, shown: bank, committed: bank)
        precondition(change.shown == hang && change.committed == bank, "the pending load's address is never committed")
    }

    /// sameDocumentChangeKeepsCommittedOrigin: a page that changes its own address while a load to another origin is
    /// pending. WebKit then names the pending load as the view's address; the committed address keeps the page's origin.
    @MainActor static func sameDocumentChangeKeepsCommittedOrigin() async {
        _ = NSApplication.shared
        let page = serve(), pending = serve()
        while page.state != .ready || pending.state != .ready {
            for listener in [page, pending] {
                if case .failed(let error) = listener.state { preconditionFailure("a fixture server failed: \(error)") }
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        let origin = "http://127.0.0.1:\(page.port!.rawValue)"
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
        let loaded = Loaded()
        view.navigationDelegate = loaded
        if let error = await loaded.load(URL(string: origin + "/a")!, in: view) {
            preconditionFailure("the fixture did not load: \(error)")
        }
        var committed = loaded.committed
        precondition(committed?.absoluteString == origin + "/a", "\(String(describing: committed))")

        // The load is pending once its provisional navigation has started (the view names its address before that, and a
        // change of the page's own address then still replaces it).
        let provisional = loaded.provisionalStarts
        view.load(URLRequest(url: URL(string: "http://127.0.0.1:\(pending.port!.rawValue)/hang")!))
        let started = Date()
        while loaded.provisionalStarts == provisional, Date().timeIntervalSince(started) < 10 {
            try? await Task.sleep(for: .milliseconds(20))
        }
        _ = try? await view.evaluateJavaScript("history.pushState({}, '', '/pushed'); 1")
        precondition(view.isLoading && view.url?.port == Int(pending.port!.rawValue), "WebKit names the pending load: \(String(describing: view.url))")
        // What PageSession hands the rule. The session shows the pending load's address since its provisional start.
        let change = CommittedAddress.afterSameDocumentChange(
            view: view.url!, item: view.backForwardList.currentItem?.url, shown: view.url!, committed: committed)
        committed = change.committed
        precondition(change.shown == nil && committed?.absoluteString == origin + "/pushed", "\(String(describing: committed))")
        committed = CommittedAddress.afterSameDocumentChange(to: view.url!, from: committed)
        precondition(committed?.absoluteString == origin + "/pushed", "the pending load's address is ignored")
        view.stopLoading()
        page.cancel()
        pending.cancel()
    }

    /// A server on 127.0.0.1 that answers every path with a page, except `/hang`, which it never answers.
    @MainActor static func serve() -> NWListener {
        let local = NWParameters.tcp
        local.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try! NWListener(using: local)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                let path = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                if path == "/hang" { return }
                let body = "<p>\(path)"
                let answer = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                connection.send(content: Data(answer.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: .main)
        return listener
    }
}

@MainActor
final class Loaded: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Error?, Never>?
    /// The address at the last commit, as PageSession reads it.
    var committed: URL?
    var provisionalStarts = 0

    /// Nil once the load finished, else why it failed.
    func load(_ url: URL, in view: WKWebView) async -> Error? {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            view.load(URLRequest(url: url))
        }
    }

    private func end(_ error: Error?) {
        continuation?.resume(returning: error)
        continuation = nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        provisionalStarts += 1
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        committed = webView.backForwardList.currentItem?.url ?? webView.url
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { end(nil) }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { end(error) }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { end(error) }
}
