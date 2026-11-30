// Licensed under GPL-3.0. See LICENSE.
//
//  ExtensionCompatDownloads.swift
//  Nook
//
//  `chrome.downloads`, the part an export needs: `download` saves a file in the Downloads folder, `search` lists what the
//  extension saved, and `onChanged` says when each is done. The shim sends the bytes of a blob the calling page made; any
//  other `blob:` URL is read in the extension's page Nook hosts that made it, from the Blob the shim keeps
//  there, since the extension's CSP may forbid fetching it. Nook decodes a `data:` URL. An `http(s)` URL is not taken:
//  a fetch into the Downloads folder belongs to Nook's own downloads, where it shows and can be stopped.
//  Each download is written before `download` answers. Each extension sees only its own downloads, kept in memory for
//  the run. Foundation and WebKit only, so the bridge's check compiles this file as it is.
//

import Foundation
import WebKit

@MainActor
final class ExtensionCompatDownloads: ExtensionCompatAPI {
    let name = "downloads"
    let permission: String? = "downloads"

    /// Sends an event to one extension: through the bridge, except in the harness.
    var emit: (_ event: String, _ arguments: [Any], _ context: WKWebExtensionContext) -> Void
    /// Where files go: the folder Nook's own downloads use.
    var folder: () -> URL? = { FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first }
    /// The extension's pages Nook hosts, the offscreen document first: one of them made a `blob:` URL another context downloads.
    var pages: (WKWebExtensionContext) -> [WKWebView] = { _ in [] }
    /// A file was saved for `context`: the app lists it with its own downloads.
    var saved: ((_ file: URL, _ source: URL?, _ size: Int64, _ context: WKWebExtensionContext) -> Void)?

    init(bridge: ExtensionCompatBridge) {
        emit = { [weak bridge] event, arguments, context in bridge?.emit(event, arguments, to: context) }
    }

    /// A download, finished when it is made: the file is written before `download` answers.
    private struct Item {
        let id: Int
        let url: String
        let mime: String
        let path: String
        let state: String
        let size: Int64
        let start: Date
        let end = Date()
    }
    /// By context identifier, oldest first.
    private var items: [String: [Item]] = [:]
    /// Ids are never reused within a run, whichever extension downloaded.
    private var lastID = 0

    // MARK: - Rules

    /// The folders and name a `filename` asks for inside the Downloads folder, each part cleaned, or nil when it would leave
    /// the folder or names nothing: Chrome's `Invalid filename`.
    static func components(of filename: String) -> [String]? {
        let raw = filename.components(separatedBy: CharacterSet(charactersIn: "/\\"))
        // An absolute path, or a step up, would leave the folder.
        guard raw.first?.isEmpty == false, !raw.contains("..") else { return nil }
        let parts = raw.map(clean).filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts
    }

    /// One part of a name without controls or direction marks, which can make "x\u{202E}fig.app" read as a GIF, and
    /// without the leading dots that would hide it.
    static func clean(_ part: String) -> String {
        let kept = String(String.UnicodeScalarView(part.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
        return String(kept.drop { $0 == "." })
    }

    /// Where `parts` lands in `folder`, its folders made and its name made unique, or nil when a link already in the folder
    /// would take it out.
    static func destination(for parts: [String], in folder: URL) -> URL? {
        let fileManager = FileManager.default
        let directory = parts.dropLast().reduce(folder) { $0.appendingPathComponent($1, isDirectory: true) }
        // A link can lead out only from what exists already: the deepest such part is checked before anything is made.
        var existing = directory
        while existing.pathComponents.count > folder.pathComponents.count, !fileManager.fileExists(atPath: existing.path) {
            existing.deleteLastPathComponent()
        }
        let root = folder.resolvingSymlinksInPath().path, reached = existing.resolvingSymlinksInPath().path
        guard reached == root || reached.hasPrefix(root + "/"),
              (try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)) != nil
        else { return nil }
        let name = parts.last ?? "download"
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var file = directory.appendingPathComponent(name), n = 0
        // lstat, so a dangling link counts as taken.
        while (try? fileManager.attributesOfItem(atPath: file.path)) != nil {
            n += 1
            file = directory.appendingPathComponent("\(base) (\(n))" + (ext.isEmpty ? "" : ".\(ext)"))
        }
        return file
    }

    // MARK: - ExtensionCompatAPI

    func call(_ method: String, _ arguments: [Any], from context: WKWebExtensionContext,
              reply: @escaping (Result<Any?, ExtensionCompatError>) -> Void) {
        switch method {
        case "download":
            download(arguments.first as? [String: Any] ?? [:], from: context, reply: reply)
        case "search":
            // ponytail: exact matches on an item's own fields; orderBy, limit and the range keys are ignored. Upgrade when an extension needs them.
            let query = arguments.first as? [String: Any] ?? [:]
            reply(.success((items[context.uniqueIdentifier] ?? []).map(info).filter { item in
                query.allSatisfy { key, value in item[key].map { ($0 as AnyObject).isEqual(value) } ?? true }
            }))
        default:
            reply(.failure(ExtensionCompatError("downloads.\(method) is not available")))
        }
    }

    func contextUnloaded(_ context: WKWebExtensionContext) {
        items[context.uniqueIdentifier] = nil
    }

    /// ponytail: a data: URL over 1024 characters is kept as its header only, since it is the file again, and search
    /// reports that. Upgrade if an extension compares the whole URL of a large data: download.
    static func kept(_ address: String) -> String {
        guard address.utf8.count > 1024, address.lowercased().hasPrefix("data:") else { return address }
        return String(address.prefix { $0 != "," }) + ","
    }

    // MARK: - Downloading

    /// `saveAs` shows no panel: the file is saved as for `false`.
    private func download(_ options: [String: Any], from context: WKWebExtensionContext,
                          reply: @escaping (Result<Any?, ExtensionCompatError>) -> Void) {
        // As the URL standard reads it: white space around the address is no part of it.
        let address = (options["url"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r\u{0C}"))
        let scheme = address.contains(":") ? address.prefix { $0 != ":" }.lowercased() : ""
        if scheme == "http" || scheme == "https" {
            return reply(.failure(ExtensionCompatError("downloads.download is not available for http(s) addresses")))
        }
        guard scheme == "blob" || scheme == "data" else { return reply(.failure(ExtensionCompatError("Invalid URL"))) }
        var name: [String]?
        if let filename = options["filename"] as? String {
            guard let parts = Self.components(of: filename) else { return reply(.failure(ExtensionCompatError("Invalid filename"))) }
            name = parts
        }
        guard let folder = folder() else { return reply(.failure(ExtensionCompatError("The Downloads folder is not available."))) }
        // Bytes come only for a blob the calling page made: a source URL of any other kind would be unchecked.
        if scheme == "blob", let encoded = options["data"] as? String {
            guard let data = Data(base64Encoded: encoded) else { return reply(.failure(ExtensionCompatError("Invalid URL"))) }
            return save(data, mime: options["mime"] as? String ?? "", from: address, as: name, in: folder, for: context, reply: reply)
        }
        if scheme == "data" {
            // No context of an extension whose CSP forbids data: can fetch one (measured), so Nook decodes it.
            guard let data = URL(string: address).flatMap({ try? Data(contentsOf: $0) }) else {
                return reply(.failure(ExtensionCompatError("Invalid URL")))
            }
            let mime = String(address.dropFirst(5).prefix { $0 != ";" && $0 != "," })
            return save(data, mime: mime, from: address, as: name, in: folder, for: context, reply: reply)
        }
        // Only a view that still shows a page of the extension: a panel that moved to the web must not answer.
        let base = context.baseURL
        let own = pages(context).filter { $0.url?.scheme == base.scheme && $0.url?.host == base.host }
        Self.read(address, in: own) { [weak self] found in
            guard let self, let found else { return reply(.failure(ExtensionCompatError("Invalid URL"))) }
            self.save(found.data, mime: found.mime, from: address, as: name, in: folder, for: context, reply: reply)
        }
    }

    /// Bytes Nook holds: written before `download` answers, so the file is complete when the extension hears of it.
    private func save(_ data: Data, mime: String, from address: String, as name: [String]?, in folder: URL,
                      for context: WKWebExtensionContext, reply: @escaping (Result<Any?, ExtensionCompatError>) -> Void) {
        guard let file = Self.destination(for: name ?? ["download"], in: folder) else {
            return reply(.failure(ExtensionCompatError("Invalid filename")))
        }
        let start = Date()
        let written = (try? data.write(to: file, options: .withoutOverwriting)) != nil
        lastID += 1
        let item = Item(id: lastID, url: Self.kept(address), mime: mime, path: file.path, state: written ? "complete" : "interrupted",
                        size: Int64(data.count), start: start)
        items[context.uniqueIdentifier, default: []].append(item)
        // A data: URL is its bytes: the list keeps its header only.
        let source = item.url.lowercased().hasPrefix("data:") ? String(item.url.prefix { $0 != "," }) + "," : item.url
        if written { saved?(file, URL(string: source), item.size, context) }
        reply(.success(item.id))
        // onChanged, to every context of the extension that listens.
        emit("downloads.onChanged", [["id": item.id, "state": ["previous": "in_progress", "current": item.state]]], context)
    }

    private func info(_ item: Item) -> [String: Any] {
        let exists = FileManager.default.fileExists(atPath: item.path)
        return ["id": item.id, "url": item.url, "filename": item.path, "state": item.state, "mime": item.mime, "exists": exists,
                "bytesReceived": item.state == "complete" ? item.size : 0, "totalBytes": item.size,
                "startTime": Self.time(item.start), "endTime": Self.time(item.end)]
    }

    private static func time(_ date: Date) -> String { date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }

    // MARK: - Reading where the URL was made

    /// Reads a `blob:` URL in the first of `views` that made it, in order.
    static func read(_ address: String, in views: [WKWebView], done: @escaping ((data: Data, mime: String)?) -> Void) {
        guard let view = views.first else { return done(nil) }
        view.callAsyncJavaScript(reader, arguments: ["url": address], in: nil, in: .page) { result in
            if case .success(let value) = result, let found = value as? [String], found.count == 2,
               let data = Data(base64Encoded: found[1]) {
                return done((data, found[0]))
            }
            read(address, in: Array(views.dropFirst()), done: done)
        }
    }

    /// Runs in the page: the Blob the shim kept for the URL, its type and its bytes as base64, in slices, since fromCharCode
    /// takes only so many arguments. No fetch: the page's CSP may forbid blob: (Claude 1.0.109's does, measured).
    private static let reader = """
        const blob = globalThis.__nookCompat && globalThis.__nookCompat.blobs && globalThis.__nookCompat.blobs[url];
        if (!blob) throw new Error('not made here');
        const bytes = new Uint8Array(await blob.arrayBuffer()), parts = [];
        for (let i = 0; i < bytes.length; i += 0x8000) parts.push(String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000)));
        return [blob.type, btoa(parts.join(''))];
        """
}
