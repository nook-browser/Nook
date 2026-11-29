// Licensed under GPL-3.0. See LICENSE.
//
//  AuthenticationManager.swift
//  Nook
//
//  Created by Jonathan Caudill on 01/09/2025.
//

import AppKit
import CryptoKit
import Foundation
import WebKit
import NookBlocker
import NookWeb

@MainActor
final class AuthenticationManager: NSObject {
    private weak var browserManager: BrowserManager?
    private let credentialStore = BasicAuthCredentialStore()

    /// UserDefaults dictionary of accepted untrusted certificates: "host:port" to the leaf's SHA-256.
    private static let certificateExceptionsKey = "security.acceptedCertificateExceptions"
    /// Exceptions accepted in private windows; gone at quit.
    private var privateCertificateExceptions: [String: String] = [:]
    /// Connections waiting on a certificate alert that is already up, so one page load asks once.
    private var pendingCertificateDecisions: [String: [(Bool) -> Void]] = [:]
    /// Tabs an extension opened in the background and loaded at once (`ExtensionManager.loadAtOnce` adds them), until a
    /// browser window shows one (its page view goes into the window, `TabCompositorWrapper.webView(for:windowId:)`, or a
    /// challenge finds it selected or in a split pane) or it closes (`tabClosed`): their certificate and password
    /// questions are refused. Loaded out of any window, or in a driven page's off-screen panel, it stays unseen.
    var unseenExtensionTabs: Set<UUID> = []

    func attach(browserManager: BrowserManager) {
        self.browserManager = browserManager
    }

    func handleAuthenticationChallenge(
        _ challenge: URLAuthenticationChallenge,
        for tab: PageSession,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) -> Bool {
        switch challenge.protectionSpace.authenticationMethod {
        case NSURLAuthenticationMethodDefault, NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest:
            let space = challenge.protectionSpace

            // Without a host the prompt could only show text the server chose.
            guard !space.host.isEmpty else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return true
            }

            // An image or frame from another host must not raise a prompt over this page or
            // draw out a saved password. Rejecting the space lets the 401 stand without any
            // credential storage being consulted, which default handling would do. A proxy
            // is set by the system, not the page, and its host never matches.
            guard space.isProxy() || Self.isPageHost(space.host, of: tab) else {
                completionHandler(.rejectProtectionSpace, nil)
                return true
            }

            if challenge.previousFailureCount == 0,
               let account = credentialAccount(for: space, tab: tab),
               let stored = credentialStore.credential(for: account) {
                completionHandler(.useCredential, stored.asURLCredential)
                return true
            }

            presentBasicCredentialPrompt(for: challenge, tab: tab) { credential in
                if let credential {
                    completionHandler(.useCredential, credential)
                } else {
                    completionHandler(.performDefaultHandling, nil)
                }
            }
            return true
        case NSURLAuthenticationMethodServerTrust:
            if let trust = challenge.protectionSpace.serverTrust {
                var error: CFError?
                if SecTrustEvaluateWithError(trust, &error) {
                    completionHandler(.useCredential, URLCredential(trust: trust))
                } else if LocalNetworkHost.contains(challenge.protectionSpace.host) {
                    // Local network hosts (routers, NAS devices, IoT, etc.) are usually
                    // self-signed: accept once the user has confirmed this certificate
                    confirmUntrustedCertificate(trust, for: challenge.protectionSpace, tab: tab) { accepted in
                        if accepted {
                            completionHandler(.useCredential, URLCredential(trust: trust))
                        } else {
                            completionHandler(.performDefaultHandling, nil)
                        }
                    }
                } else {
                    // Default handling rejects the trust as a certificate error, which lets WebKit
                    // fall back to HTTP on an upgraded load. Cancelling (-999) leaves the tab stuck.
                    completionHandler(.performDefaultHandling, nil)
                }
            } else {
                completionHandler(.performDefaultHandling, nil)
            }
            return true
        case NSURLAuthenticationMethodClientCertificate:
            completionHandler(.performDefaultHandling, nil)
            return true
        default:
            return false
        }
    }

    /// True when `host` serves the page in `tab`: the committed one, or the one a main-frame
    /// navigation is loading (the web view's url moves as soon as that starts).
    private static func isPageHost(_ host: String, of tab: PageSession) -> Bool {
        let host = host.lowercased()
        return tab.url.host?.lowercased() == host || tab.activeWebView.url?.host?.lowercased() == host
    }

    /// Keychain account for this challenge, or nil when nothing may be read or saved: private
    /// sessions leave no trace, and a proxy's password is never replayed without asking.
    private func credentialAccount(for space: URLProtectionSpace, tab: PageSession) -> String? {
        guard !tab.isPrivate, !space.isProxy(), let scope = tab.profile?.id else { return nil }
        return BasicAuthCredentialStore.account(for: space, scope: scope)
    }

    /// False for an extension's background tab that no window has shown yet: a question would come up over the page the
    /// person is using, or block the app, for a page they never saw. Once a window shows it, it asks as any page does.
    private func mayAsk(for tab: PageSession) -> Bool {
        guard unseenExtensionTabs.contains(tab.itemID) else { return true }
        guard browserManager?.tabs.isVisibleInAnyWindow(tab.itemID) == true else { return false }
        unseenExtensionTabs.remove(tab.itemID)
        return true
    }

    // MARK: - Untrusted Certificates

    /// Trust on first use: a certificate the user accepted for `host:port` is accepted again,
    /// anything else asks, and a certificate that replaced an accepted one says so.
    private func confirmUntrustedCertificate(
        _ trust: SecTrust,
        for space: URLProtectionSpace,
        tab: PageSession,
        completion: @escaping (Bool) -> Void
    ) {
        guard let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else {
            return completion(false)
        }
        let fingerprint = SHA256.hash(data: SecCertificateCopyData(leaf) as Data)
            .map { String(format: "%02x", $0) }.joined()
        let key = "\(space.host.lowercased()):\(space.port)"
        let isPrivate = tab.isPrivate

        let persisted = UserDefaults.standard.dictionary(forKey: Self.certificateExceptionsKey) as? [String: String]
        let known = (isPrivate ? privateCertificateExceptions[key] : nil) ?? persisted?[key]
        if known == fingerprint { return completion(true) }

        // Same rule as credential prompts: no alert over a page for another host's resource, nor over one nobody sees.
        guard Self.isPageHost(space.host, of: tab), tab.activeWebView.canShowDialogs, mayAsk(for: tab)
        else { return completion(false) }

        let pendingKey = "\(key) \(fingerprint) \(isPrivate)"
        if pendingCertificateDecisions[pendingKey] != nil {
            pendingCertificateDecisions[pendingKey]?.append(completion)
            return
        }
        pendingCertificateDecisions[pendingKey] = [completion]

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "The certificate for \(key) cannot be verified"
        alert.informativeText = known == nil
            ? "Nook cannot confirm that this is really \(space.host). Someone on your network could be answering in its place. Continue only if you expect this device to use a self-signed certificate."
            : "The certificate has CHANGED since it was last accepted. A reset or replaced device does that, and so does someone intercepting the connection."
        // Cancel first, so Return takes the safe choice.
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Continue")

        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return completion(false) }
            let accepted = response == .alertSecondButtonReturn
            if accepted, isPrivate {
                self.privateCertificateExceptions[key] = fingerprint
            } else if accepted {
                var exceptions = UserDefaults.standard.dictionary(forKey: Self.certificateExceptionsKey) as? [String: String] ?? [:]
                exceptions[key] = fingerprint
                UserDefaults.standard.set(exceptions, forKey: Self.certificateExceptionsKey)
            }
            self.pendingCertificateDecisions.removeValue(forKey: pendingKey)?.forEach { $0(accepted) }
        }

        if let window = tab.activeWebView.window {
            alert.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(alert.runModal())
        }
    }

    // MARK: - Basic Auth Prompt

    /// Completes with nil, as a cancelled prompt does, when no prompt may come up for `tab`: one nobody has seen, or a
    /// driven page no browser window shows (`canShowDialogs`), where the dialog would come up over the page the person
    /// is using.
    private func presentBasicCredentialPrompt(
        for challenge: URLAuthenticationChallenge,
        tab: PageSession,
        completion: @escaping (URLCredential?) -> Void
    ) {
        guard let manager = browserManager, tab.activeWebView.canShowDialogs, mayAsk(for: tab) else {
            completion(nil)
            return
        }

        let space = challenge.protectionSpace
        let host = space.host
        let scheme = space.protocol ?? "http"
        let isDefaultPort = space.port == 0 || (scheme == "http" && space.port == 80) || (scheme == "https" && space.port == 443)
        let displayHost = host.contains(":") ? "[\(host)]" : host
        let origin = "\(scheme)://\(displayHost)" + (isDefaultPort ? "" : ":\(space.port)")

        // The realm is the server's own text: drop control and bidi characters and keep it short.
        let unprintable = CharacterSet.controlCharacters.union(.newlines)
        let realmScalars = (space.realm ?? "").unicodeScalars.filter { !unprintable.contains($0) }
        let realm = String(String(String.UnicodeScalarView(realmScalars)).prefix(64))

        let account = credentialAccount(for: space, tab: tab)
        let prefilledCredential = account.flatMap { credentialStore.credential(for: $0) }
        let model = BasicAuthDialogModel(
            origin: origin,
            realm: realm,
            isProxy: space.isProxy(),
            isInsecure: scheme == "http" || !space.receivesCredentialSecurely,
            canRemember: account != nil,
            username: prefilledCredential?.username ?? "",
            password: prefilledCredential?.password ?? "",
            rememberCredential: prefilledCredential != nil
        )

        var didComplete = false
        func finish(with credential: URLCredential?) {
            guard didComplete == false else { return }
            didComplete = true
            completion(credential)
        }

        let dialog = BasicAuthDialog(
            model: model,
            onSubmit: { [weak self] username, password, remember in
                guard let self else { return }
                NSApp.mainWindow?.makeFirstResponder(nil)

                if let account {
                    if remember {
                        self.credentialStore.saveCredential(.init(username: username, password: password), for: account)
                    } else {
                        self.credentialStore.deleteCredential(for: account)
                    }
                    // Entries from before accounts carried scheme, port and realm were keyed
                    // by bare host. Nothing reads them any more; do not leave the secret behind.
                    self.credentialStore.deleteCredential(for: host)
                }

                manager.dialogManager.closeDialog()
                finish(with: URLCredential(user: username, password: password, persistence: .forSession))
            },
            onCancel: {
                NSApp.mainWindow?.makeFirstResponder(nil)
                manager.dialogManager.closeDialog()
                finish(with: nil)
            }
        )

        manager.dialogManager.showDialog(dialog)
    }
}
