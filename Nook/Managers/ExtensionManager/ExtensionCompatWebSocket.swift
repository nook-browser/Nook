// Licensed under GPL-3.0. See LICENSE.
//
//  ExtensionCompatWebSocket.swift
//  Nook
//
//  A WebSocket for an extension's service worker, which Nook opens. In the system WebKit of macOS 27.2 a worker
//  that constructs one freezes its whole extension (measured), so the shim's `WebSocket` reaches this instead, over one
//  native port per socket: the worker posts `{text}`, `{data: <base64>}` and `{close: {code?, reason?}}`; Nook
//  posts `{opened: {protocol}}`, `{text}`, `{data}`, `{sent: <bytes>}` and last `{closed: {code, reason, wasClean}}`.
//  Foundation and WebKit only.
//

import Foundation
import WebKit

@MainActor
final class ExtensionCompatWebSocket: ExtensionCompatAPI {
    static let apiName = "webSocket"
    let name = ExtensionCompatWebSocket.apiName
    let permission: String? = nil

    /// Open sockets per extension. The next one fails as a dropped connection does.
    static let limit = 64
    /// The largest message, either way: a larger one coming in fails the connection, one going out closes it with 1009.
    var maximumMessageSize = 64 << 20

    /// The browser's user agent, sent on each handshake.
    var userAgent: String?
    /// Whether a store proved the extension's Chrome id. The app answers; without it, no id is proven.
    var chromeIDVerified: (WKWebExtensionContext) -> Bool = { _ in false }
    /// Told, for the debug log, what a socket did: its origin, counts and close codes. Never its path or query (the
    /// Claude extension's path names the account and its first message carries a token), a header or a message.
    var log: ((String) -> Void)?

    private var sockets: [String: [Socket]] = [:]
    /// By the task itself: a task id is unique only within its session, and a session's last callbacks may come after the
    /// next session has made a task of the same id.
    private var byTask: [ObjectIdentifier: Socket] = [:]
    /// Made for the first socket and invalidated with the last, which lets its delegate go.
    private(set) var session: URLSession?
    private func connections() -> URLSession {
        if let session { return session }
        let configuration = URLSessionConfiguration.ephemeral
        // ponytail: no cookies on the handshake: the Claude extension's bridge authenticates in its first
        // message. Send the profile's cookies when an extension's server needs them.
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: SessionDelegate(owner: self), delegateQueue: .main)
        self.session = session
        return session
    }

    private static let dropped: [String: Any] = ["closed": ["code": 1006, "reason": "", "wasClean": false]]

    // MARK: - Rules

    /// wss: anywhere, ws: to this machine only. The extension's own policy is applied by the shim alone: an extension
    /// that opens a socket port itself skips only its own policy, and Nook's rules (these, and no redirect) hold here.
    static func mayConnect(to url: URL) -> Bool {
        guard let host = url.host?.lowercased(), !host.isEmpty, url.fragment == nil else { return false }
        switch url.scheme?.lowercased() {
        case "wss": return true
        case "ws": return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
        default: return false
        }
    }

    /// A protocol name is a token, so that none can add a header line.
    static func isToken(_ name: String) -> Bool {
        !name.isEmpty && name.unicodeScalars.allSatisfy { $0.isASCII && $0.value > 32 && $0.value < 127 && !"()<>@,;:\\\"/[]?={}".unicodeScalars.contains($0) }
    }

    /// What the log may say of an address: its origin.
    static func label(_ url: URL) -> String {
        "\(url.scheme ?? "?")://\(url.host ?? "?")" + (url.port.map { ":\($0)" } ?? "")
    }

    // MARK: - ExtensionCompatAPI

    func call(_ method: String, _ arguments: [Any], from context: WKWebExtensionContext,
              reply: @escaping (Result<Any?, ExtensionCompatError>) -> Void) {
        reply(.failure(ExtensionCompatError("webSocket.\(method) is not available")))
    }

    func contextUnloaded(_ context: WKWebExtensionContext) {
        sockets.removeValue(forKey: context.uniqueIdentifier)?.forEach { $0.finish(nil) }
    }

    // MARK: - Sockets

    /// A port whose first message was `{socket: request}`, `request` being `{url, protocols}`. `post` reaches the
    /// worker; `end` posts its message, if any, and disconnects the port. The socket takes what the port carries next.
    func open(_ request: Any?, for context: WKWebExtensionContext, post: @escaping ([String: Any]) -> Void,
              end: @escaping ([String: Any]?) -> Void) -> Socket {
        let id = context.uniqueIdentifier
        let fields = request as? [String: Any]
        let url = (fields?["url"] as? String).flatMap(URL.init(string:))
        let protocols = fields?["protocols"] as? [String] ?? []
        let socket = Socket(owner: self, contextID: id, label: url.map(Self.label) ?? "no address", post: post, end: end)
        let count = sockets[id]?.count ?? 0
        guard let url, Self.mayConnect(to: url), protocols.allSatisfy(Self.isToken), count < Self.limit else {
            log?("WebSocket to \(socket.label) refused, \(count) open")
            socket.finish(Self.dropped)
            return socket
        }
        var handshake = URLRequest(url: url)
        // What the same extension sends in Chrome, for an id a store proved; any other sends its own WebKit origin,
        // as WebKit would. A Chrome-format id is otherwise only a claim: a sideload can copy a store build's key.
        let base = context.baseURL
        let origin = chromeIDVerified(context) ? "chrome-extension://\(id)" : "\(base.scheme ?? "webkit-extension")://\(base.host ?? id)"
        handshake.setValue(origin, forHTTPHeaderField: "Origin")
        if let userAgent { handshake.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        if !protocols.isEmpty { handshake.setValue(protocols.joined(separator: ", "), forHTTPHeaderField: "Sec-WebSocket-Protocol") }
        let task = connections().webSocketTask(with: handshake)
        task.maximumMessageSize = maximumMessageSize
        socket.task = task
        sockets[id, default: []].append(socket)
        byTask[ObjectIdentifier(task)] = socket
        task.resume()
        socket.receiveNext()
        log?("WebSocket to \(socket.label) connecting, \(protocols.count) protocols, \(count + 1) open")
        return socket
    }

    fileprivate func socket(for task: URLSessionTask) -> Socket? { byTask[ObjectIdentifier(task)] }

    fileprivate func forget(_ socket: Socket) {
        sockets[socket.contextID]?.removeAll { $0 === socket }
        if sockets[socket.contextID]?.isEmpty == true { sockets[socket.contextID] = nil }
        if let task = socket.task { byTask[ObjectIdentifier(task)] = nil }
        if sockets.isEmpty {
            session?.finishTasksAndInvalidate()
            session = nil
        }
    }

    /// One socket: the worker's port on one side, the connection on the other. Nothing of it outlives the port.
    @MainActor
    final class Socket {
        private weak var owner: ExtensionCompatWebSocket?
        fileprivate let contextID: String
        fileprivate let label: String
        fileprivate var task: URLSessionWebSocketTask?
        private var post: (([String: Any]) -> Void)?
        private var end: (([String: Any]?) -> Void)?
        private var isOpen = false
        /// The close frame the server sent, or answered the worker's with.
        private var closeFrame: [String: Any]?
        private var taskDone = false
        private var receiveDone = false

        fileprivate init(owner: ExtensionCompatWebSocket, contextID: String, label: String,
                         post: @escaping ([String: Any]) -> Void, end: @escaping ([String: Any]?) -> Void) {
            self.owner = owner
            self.contextID = contextID
            self.label = label
            self.post = post
            self.end = end
        }

        /// What the worker posted after its first message.
        func receive(_ message: Any?) {
            guard let task, end != nil, let body = message as? [String: Any] else { return }
            if let text = body["text"] as? String {
                send(.string(text), bytes: text.utf8.count)
            } else if let encoded = body["data"] as? String, let data = Data(base64Encoded: encoded) {
                send(.data(data), bytes: data.count)
            } else if let close = body["close"] as? [String: Any] {
                // Before the socket opened there is nothing to close: it fails, as a browser's does.
                guard isOpen else { return finish(ExtensionCompatWebSocket.dropped) }
                let asked = (close["code"] as? NSNumber)?.intValue
                // 1005 is a close frame without a code, which is what close() with none sends.
                let code = asked.flatMap { $0 == 1000 || (3000 ... 4999).contains($0) ? $0 : nil } ?? 1005
                let reason = Data((close["reason"] as? String ?? "").utf8.prefix(123))
                task.cancel(with: URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure, reason: reason.isEmpty ? nil : reason)
            }
        }

        /// The port went: the worker stopped, or the extension unloaded. The connection closes with 1001.
        func portGone() {
            end = nil
            finish(nil)
        }

        private func send(_ message: URLSessionWebSocketTask.Message, bytes: Int) {
            guard bytes <= owner?.maximumMessageSize ?? 0 else { return task?.cancel(with: .messageTooBig, reason: nil) ?? () }
            task?.send(message) { [weak self] error in
                guard error == nil else { return }
                // In order: the main queue keeps it, and sends complete in the order they were made.
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.post?(["sent": bytes]) } }
            }
        }

        fileprivate func receiveNext() {
            task?.receive { [weak self] result in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.post != nil else { return }
                        switch result {
                        case .success(.string(let text)): self.post?(["text": text])
                        case .success(.data(let data)): self.post?(["data": data.base64EncodedString()])
                        case .success: break
                        case .failure:
                            self.receiveDone = true
                            return self.finishIfDone()
                        }
                        self.receiveNext()
                    }
                }
            }
        }

        fileprivate func opened(_ chosen: String?) {
            guard !isOpen, post != nil else { return }
            isOpen = true
            post?(["opened": ["protocol": chosen ?? ""]])
            owner?.log?("WebSocket to \(label) open")
        }

        fileprivate func closeFrameArrived(_ code: Int, _ reason: Data?) {
            // 1006 is no frame at all: the connection dropped.
            guard code != 1006 else { return }
            closeFrame = ["code": code, "reason": String(decoding: reason ?? Data(), as: UTF8.self), "wasClean": true]
            finishIfDone()
        }

        fileprivate func completed() {
            taskDone = true
            finishIfDone()
        }

        /// The connection is over once it completed and every message it received was posted.
        private func finishIfDone() {
            guard taskDone, receiveDone else { return }
            finish(closeFrame.map { ["closed": $0] } ?? ExtensionCompatWebSocket.dropped)
        }

        /// Ends the socket, once: a connection still up closes with 1001, the worker is told `last` while its port is
        /// there, and the port goes.
        fileprivate func finish(_ last: [String: Any]?) {
            let end = self.end
            guard post != nil else { return }
            post = nil
            self.end = nil
            if !taskDone { task?.cancel(with: .goingAway, reason: nil) }
            end?(last)
            let code = ((last?["closed"] as? [String: Any])?["code"] as? Int).map(String.init) ?? "1001, its port gone or going"
            owner?.log?("WebSocket to \(label) closed: \(code)")
            owner?.forget(self)
        }
    }

    /// URLSession's callbacks, on the main queue.
    @MainActor
    private final class SessionDelegate: NSObject, URLSessionWebSocketDelegate {
        weak var owner: ExtensionCompatWebSocket?
        init(owner: ExtensionCompatWebSocket) { self.owner = owner }

        nonisolated func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol chosen: String?) {
            MainActor.assumeIsolated { owner?.socket(for: webSocketTask)?.opened(chosen) }
        }

        nonisolated func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
            MainActor.assumeIsolated { owner?.socket(for: webSocketTask)?.closeFrameArrived(closeCode.rawValue, reason) }
        }

        /// A browser fails a handshake that redirects: followed, it would take the worker's next message (the Claude
        /// worker's is its access token) to an address the policy never allowed. Refused, the task fails (-1011).
        nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            MainActor.assumeIsolated { owner?.socket(for: task)?.completed() }
        }
    }
}
