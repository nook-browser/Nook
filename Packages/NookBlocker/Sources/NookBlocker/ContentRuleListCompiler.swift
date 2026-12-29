// Licensed under GPL-3.0. See LICENSE.
//
//  ContentRuleListCompiler.swift
//  Nook
//
//  Uses adblock-rust (MPL-2.0) to convert AdGuard/uBlock filter rules into
//  WKContentRuleList JSON. Compiles JSON via WKContentRuleListStore in chunks.
//  Cosmetic rules the rule list cannot express are looked up per-URL by
//  BlockerEngine instead of being carried here as text.
//
//  Caches compiled rule lists: if the rules hash hasn't changed since the last
//  compile, previously compiled WKContentRuleLists are looked up from the store
//  instead of recompiling, making subsequent launches near-instant.
//

import Foundation
import WebKit
import OSLog
import CryptoKit

private let cbLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Nook", category: "ContentBlocker")

@MainActor
final class ContentRuleListCompiler {

    // Bumped for the adblock-rust swap so the first launch after it recompiles
    // rather than adopting rule lists SafariConverterLib produced.
    private static let storeIdentifierPrefix = "NookAdBlockerRust"

    struct CompilationResult {
        let ruleLists: [WKContentRuleList]
        /// True when nothing changed since the last compile (rule lists and advanced text came from cache).
        var fromCache = false
        /// SHA-256 of the input rules; keys the caches of every engine built from them.
        var rulesHash = ""
    }

    // MARK: - Cache

    private static var cacheDir: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("\(Bundle.main.bundleIdentifier ?? "Nook")/ContentBlocker/Cache", isDirectory: true)
    }

    /// The hash of the input rules, then the store identifiers they compiled to, one per line in
    /// rule order. One file, so a quit between two writes cannot pair new rules with old lists.
    private static var chunkIDsFile: URL { cacheDir.appendingPathComponent("chunk-ids.txt") }
    /// Written only by saveCache. Its absence means the cache predates the adblock-rust swap.
    /// The hash is over the input rules, so bump this name when the converter's output changes.
    private static var converterStampFile: URL { cacheDir.appendingPathComponent("converter-adblock-rust-v4") }

    // MARK: - Public API

    /// Compile filter rules via adblock-rust.
    /// Returns WKContentRuleLists for network blocking. Cosmetic rules that cannot be
    /// expressed as rule list entries are looked up per-URL by BlockerEngine.
    /// Uses cached compiled lists when rules haven't changed since last compile.
    static func compile(rules: [String]) async -> CompilationResult {
        guard let store = WKContentRuleListStore.default() else {
            cbLog.error("No WKContentRuleListStore available")
            return CompilationResult(ruleLists: [])
        }

        // Compute hash off main thread
        let rulesHash = await Task.detached(priority: .userInitiated) {
            computeRulesHash(rules)
        }.value

        // Try cache
        if var cached = await loadFromCache(hash: rulesHash, store: store) {
            cbLog.info("Cache hit: loaded \(cached.ruleLists.count) rule list(s) without recompiling")
            cached.fromCache = true
            cached.rulesHash = rulesHash
            return cached
        }

        cbLog.info("Cache miss — converting \(rules.count) rules via adblock-rust")

        let (converted, chunks) = await Task.detached(priority: .userInitiated) {
            let (important, others) = ContentRuleChunks.separatingImportant(rules)
            let converted = [others, important].map(RustContentBlockingConverter.convert)
            return (converted, converted.flatMap { ContentRuleChunks.split($0.json) })
        }.value
        let ruleCount = converted.map(\.ruleCount).reduce(0, +)

        cbLog.info("adblock-rust: \(rules.count) source, \(ruleCount) safari, \(converted[0].skippedCount) skipped (cancel other rules), \(converted[0].unconvertedCount) no Safari equivalent")

        var compiled: [WKContentRuleList] = []
        var reused = 0
        var complete = true
        for chunk in chunks {
            if let list = await reuseOrCompile(chunk, store: store, reused: &reused) {
                compiled.append(list)
            } else {
                cbLog.info("Retrying chunk \(chunk.id, privacy: .public) as two halves")
                let halves = ContentRuleChunks.halves(of: chunk)
                if halves.isEmpty { complete = false }
                for half in halves {
                    if let list = await reuseOrCompile(half, store: store, reused: &reused) {
                        compiled.append(list)
                    } else {
                        complete = false
                    }
                }
            }
        }

        cbLog.info("\(compiled.count, privacy: .public) rule list(s) from \(ruleCount, privacy: .public) entries, \(reused, privacy: .public) already compiled")

        let identifiers = compiled.compactMap(\.identifier)
        await removeOldRuleLists(store: store, keeping: Set(identifiers))
        // With a piece missing, the next launch tries it again.
        if complete { saveCache(hash: rulesHash, identifiers: identifiers) } else { clearCache() }

        return CompilationResult(
            ruleLists: compiled,
            rulesHash: rulesHash
        )
    }

    /// The person's own cosmetic filters (Boost zaps) as one small list of its own, so editing
    /// them never recompiles the big lists. Its identifier is outside the prefix `removeAll` clears.
    /// `ok` is false when a compile failed, so the caller can try again.
    static func compileUser(rules: [String]) async -> (list: WKContentRuleList?, ok: Bool) {
        guard let store = WKContentRuleListStore.default() else { return (nil, false) }
        let identifier = "NookUserCosmetic"
        let defaults = UserDefaults.standard
        let key = userKey(rules)
        // Same zaps as the last successful compile: the list is already in the store.
        if !rules.isEmpty, defaults.string(forKey: userKeyDefaults) == key {
            let existing = await withCheckedContinuation { (cont: CheckedContinuation<WKContentRuleList?, Never>) in
                store.lookUpContentRuleList(forIdentifier: identifier) { list, _ in cont.resume(returning: list) }
            }
            if let existing { return (existing, true) }
        }
        let converted = rules.isEmpty ? nil : await Task.detached(priority: .userInitiated) {
            RustContentBlockingConverter.convert(rules: rules)
        }.value
        guard let converted, converted.ruleCount > 0 else {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                store.removeContentRuleList(forIdentifier: identifier) { _ in cont.resume() }
            }
            defaults.set(userKey([]), forKey: userKeyDefaults)
            return (nil, true)
        }
        let list = await compileChunk(converted.json, identifier: identifier, store: store)
        if list != nil { defaults.set(key, forKey: userKeyDefaults) }
        return (list, list != nil)
    }

    private static let userKeyDefaults = "NookUserCosmeticKey"

    /// Hash of the zap lines and the converter stamp, so a converter change recompiles.
    static func userKey(_ rules: [String]) -> String {
        rules.isEmpty ? "" : computeRulesHash([converterStampFile.lastPathComponent] + rules)
    }

    /// True when nothing was ever compiled for the empty set, so there is nothing to remove.
    static func userListIsAbsent(for rules: [String]) -> Bool {
        rules.isEmpty && UserDefaults.standard.string(forKey: userKeyDefaults) == ""
    }

    /// Remove all previously compiled rule lists from the store.
    static func removeAll() async {
        guard let store = WKContentRuleListStore.default() else { return }
        await removeOldRuleLists(store: store)
        clearCache()
    }

    // MARK: - Cache Implementation

    private static nonisolated func computeRulesHash(_ rules: [String]) -> String {
        var hasher = SHA256()
        for rule in rules {
            hasher.update(data: Data(rule.utf8))
            hasher.update(data: Data([0x0a])) // newline separator
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func loadFromCache(hash: String, store: WKContentRuleListStore) async -> CompilationResult? {
        let saved = (try? String(contentsOf: chunkIDsFile, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
        guard saved.count > 1, saved[0] == hash else { return nil }

        // The converter changed. A hash written by SafariConverterLib says nothing
        // about rule lists this build can use, and the hash is over the input rules
        // so it would otherwise still match.
        guard FileManager.default.fileExists(atPath: converterStampFile.path) else {
            cbLog.info("Cache invalid: predates the adblock-rust converter")
            return nil
        }

        // Look up all compiled rule lists from the store
        var lists: [WKContentRuleList] = []
        for identifier in saved.dropFirst() {
            guard let list = await lookupRuleList(identifier: identifier, store: store) else {
                cbLog.info("Cache invalid: rule list \(identifier, privacy: .public) not found in store")
                return nil
            }
            lists.append(list)
        }

        return CompilationResult(ruleLists: lists)
    }

    private static func saveCache(hash: String, identifiers: [String]) {
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try? ([hash] + identifiers).joined(separator: "\n").write(to: chunkIDsFile, atomically: true, encoding: .utf8)
        try? Data().write(to: converterStampFile)
    }

    private static func clearCache() {
        try? FileManager.default.removeItem(at: chunkIDsFile)
        try? FileManager.default.removeItem(at: converterStampFile)
    }

    private static func lookupRuleList(identifier: String, store: WKContentRuleListStore) async -> WKContentRuleList? {
        await withCheckedContinuation { (cont: CheckedContinuation<WKContentRuleList?, Never>) in
            store.lookUpContentRuleList(forIdentifier: identifier) { list, _ in
                cont.resume(returning: list)
            }
        }
    }

    // MARK: - Rule List Management

    private static func identifier(of chunk: ContentRuleChunk) -> String { "\(storeIdentifierPrefix)_\(chunk.id)" }

    private static func reuseOrCompile(
        _ chunk: ContentRuleChunk, store: WKContentRuleListStore, reused: inout Int
    ) async -> WKContentRuleList? {
        if let list = await lookupRuleList(identifier: identifier(of: chunk), store: store) {
            reused += 1
            return list
        }
        return await compileChunk(chunk.json, identifier: identifier(of: chunk), store: store)
    }

    private static func removeOldRuleLists(store: WKContentRuleListStore, keeping kept: Set<String> = []) async {
        let identifiers = await withCheckedContinuation { (cont: CheckedContinuation<[String]?, Never>) in
            store.getAvailableContentRuleListIdentifiers { ids in
                cont.resume(returning: ids)
            }
        }

        guard let ids = identifiers else { return }

        for id in ids where id.hasPrefix(storeIdentifierPrefix) && !kept.contains(id) {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                store.removeContentRuleList(forIdentifier: id) { _ in
                    cont.resume()
                }
            }
        }
    }

    private static func compileChunk(
        _ json: String,
        identifier: String,
        store: WKContentRuleListStore
    ) async -> WKContentRuleList? {
        return await withCheckedContinuation { (cont: CheckedContinuation<WKContentRuleList?, Never>) in
            store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json) { list, error in
                if let error {
                    cbLog.error("Compile error for \(identifier, privacy: .public) (\(json.utf8.count) bytes): \(error.localizedDescription, privacy: .public)")
                }
                cont.resume(returning: list)
            }
        }
    }
}
