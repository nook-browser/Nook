// Licensed under GPL-3.0. See LICENSE.
//
//  ExtensionCompatSiteCookies.swift
//  Nook
//
//  The cookies of an extension's own sites, the hosts its `externally_connectable.matches` names, mirrored
//  one way from a profile into the store the extension's pages run in. Those pages run in the extension
//  set's own store and never in a space's, so a page that checks the person's session on its site
//  with `credentials: "include"` finds none; with the cookies copied it does (measured), and so does a frame of
//  that site. Foundation and WebKit only.
//

import Foundation
import WebKit

@MainActor
enum ExtensionCompatSiteCookies {
    /// The hosts of the https patterns in `externally_connectable.matches`, each once, and whether its subdomains are in.
    /// A pattern with no real host (`<all_urls>`, `*://*/*`, `https://*/*`, `https://*.com/*`) gives none; a path or a
    /// port in a pattern narrows nothing, since a cookie belongs to a host.
    nonisolated static func hosts(inManifest manifest: [String: Any]) -> [(host: String, subdomains: Bool)] {
        let patterns = ((manifest["externally_connectable"] as? [String: Any])?["matches"] as? [Any] ?? []).compactMap { $0 as? String }
        var found: [(host: String, subdomains: Bool)] = []
        for pattern in patterns {
            guard let host = host(ofPattern: pattern) else { continue }
            if let index = found.firstIndex(where: { $0.host == host.host }) {
                found[index].subdomains = found[index].subdomains || host.subdomains
            } else {
                found.append(host)
            }
        }
        return found
    }

    /// `https://<host>[:port]/<path>`, the host optionally `*.` and a name of at least two labels.
    nonisolated private static func host(ofPattern pattern: String) -> (host: String, subdomains: Bool)? {
        let scheme = "https://"
        guard pattern.lowercased().hasPrefix(scheme) else { return nil }
        let rest = pattern.dropFirst(scheme.count)
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        var host = rest[..<slash].lowercased()
        if let colon = host.firstIndex(of: ":") {
            let port = host[host.index(after: colon)...]
            guard port == "*" || (!port.isEmpty && port.allSatisfy { $0.isASCII && $0.isNumber }) else { return nil }
            host = String(host[..<colon])
        }
        let subdomains = host.hasPrefix("*.")
        if subdomains { host.removeFirst(2) }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } })
        else { return nil }
        return (host, subdomains)
    }

    /// Whether `name`, an address's host or a cookie's domain (a leading dot ignored), is one of `hosts`.
    nonisolated static func covers(_ name: String, _ hosts: [(host: String, subdomains: Bool)]) -> Bool {
        var name = name.lowercased()
        if name.hasPrefix(".") { name.removeFirst() }
        return hosts.contains { name == $0.host || ($0.subdomains && name.hasSuffix("." + $0.host)) }
    }

    /// Whether `origin` is one a page of `hosts` has: https on its own port, as the patterns they come from, with no path,
    /// query, fragment or user. Another port is another origin, which may be another server.
    nonisolated static func isSiteOrigin(_ origin: String, _ hosts: [(host: String, subdomains: Bool)]) -> Bool {
        guard let url = URL(string: origin), url.scheme?.lowercased() == "https", let host = url.host, (url.port ?? 443) == 443
        else { return false }
        return covers(host, hosts) && url.path.isEmpty && url.query == nil && url.fragment == nil && url.user == nil
    }

    /// Calls `then(true)` once `task` has ended, or `then(false)` if it has not within `limit`: once, whichever comes first.
    static func whenDone(_ task: Task<Void, Never>, within limit: Duration, _ then: @escaping (Bool) -> Void) {
        var answered = false
        let answer = { (done: Bool) in
            guard !answered else { return }
            answered = true
            then(done)
        }
        Task { await task.value; answer(true) }
        Task { try? await Task.sleep(for: limit); answer(false) }
    }

    /// One extension's copy of its sites' cookies in `target`. It follows one source store at a time, never a private
    /// one. A cookie added or changed there is set here, one that went is deleted here, and while the source stays the
    /// same it deletes only cookies it wrote itself and nobody changed since: a cookie the extension's own pages set here
    /// stays until the source changes that same cookie. When the source changes (another store, or none) the copy starts
    /// clean: every cookie of the sites here that the new source does not have goes, whoever set it; so does a hold for a
    /// window that reads nothing, once, though nothing moved. A cookie of any other site is dropped as soon as it is read,
    /// and one in `target` is never touched. Counts may be logged, never a name or a value.
    ///
    /// A copy carries no SameSite attribute, but for one the mirror cannot rebuild without it (counted in the log): a
    /// cookie with Lax or Strict is copied rebuilt without it, the same in every other attribute, the expiry to the second;
    /// any other is written as the source's cookie. The site is framed in an extension page, so to WebKit every request of
    /// that frame is cross-site and a cookie with SameSite Lax or Strict is not sent: with the session's cookies copied as
    /// they were, the frame said it was signed out, and with the same cookies copied without the attribute it was signed
    /// in (measured). Chrome counts a page of an extension that has host access to a site as same-site with it; WebKit has
    /// no such rule and no public switch. For the same reason, while a hold keeps the copy on a store, a cookie of the
    /// sites that has the attribute here, as a response that refreshes the session inside the frame sets it, is rewritten
    /// without it about `copyDelay` after the store tells of it: the same cookie otherwise, and not taken for a copy, so
    /// the extension's own stays its own. Copy the attribute again, and stop rewriting, once WebKit treats an extension
    /// page's frame of a site the extension may access as same-site, or offers a switch for it.
    /// ponytail: in the set's store, where the extension pages run, the session cookies of the extension's sites now go
    /// with cross-site requests from every page loaded there, another extension's page of the set and frames inside
    /// extension pages (the framed site's own third-party subframes included), where Lax would have withheld them; upgrade
    /// to a store per extension, or to the attribute again once WebKit treats an extension page with host access to a site
    /// as same-site with it.
    final class Mirror: NSObject, WKHTTPCookieStoreObserver {
        private struct Key: Hashable {
            let name: String, domain: String, path: String
            init(_ cookie: HTTPCookie) { (name, domain, path) = (cookie.name, cookie.domain, cookie.path) }
            init(_ stored: String) {
                let parts = stored.components(separatedBy: "\t")
                (name, domain, path) = (parts[0], parts.count > 1 ? parts[1] : "", parts.count > 2 ? parts[2] : "")
            }
            var stored: String { [name, domain, path].joined(separator: "\t") }
        }
        /// Everything that tells two copies of a cookie apart, but when each was made, and SameSite, which the mirror drops.
        private struct Copy: Equatable {
            let value: String, expires: Date?, secure: Bool, httpOnly: Bool
            init(_ cookie: HTTPCookie) {
                (value, expires, secure, httpOnly) = (cookie.value, cookie.expiresDate, cookie.isSecure, cookie.isHTTPOnly)
            }
        }

        /// The SameSite attribute of `cookie`, Lax or Strict, else nil: a store reads a cookie set without one back as
        /// "none" (measured).
        nonisolated private static func sameSite(of cookie: HTTPCookie) -> HTTPCookieStringPolicy? {
            [HTTPCookieStringPolicy.sameSiteLax, .sameSiteStrict].first { $0 == cookie.sameSitePolicy }
        }

        /// `cookie` without its SameSite attribute and with every other one as it was, the expiry to the second, as
        /// `HTTPCookie(properties:)` keeps it: through a store its properties keep the domain, host-only or not, the path,
        /// Secure, HttpOnly and whether it expires (measured). Nil if they make no cookie.
        nonisolated private static func withoutSameSite(_ cookie: HTTPCookie) -> HTTPCookie? {
            guard var properties = cookie.properties else { return nil }
            properties[.sameSitePolicy] = nil
            return HTTPCookie(properties: properties)
        }

        /// The extension's hosts, as `hosts(inManifest:)` reads them. Set before `follow`, and `sync` after a change.
        var hosts: [(host: String, subdomains: Bool)] = []
        /// Whether the extension may reach a host now. Asked on every pass.
        var hasAccess: (String) -> Bool = { _ in false }
        /// Told when a pass is done; for the checks.
        var passed: (() -> Void)?
        private let target: WKHTTPCookieStore
        private let defaults: UserDefaults
        private let rememberKey: String
        private let log: (String) -> Void
        private var source: WKWebsiteDataStore?
        /// The store the last pass read: a pass that reads another starts the copy clean.
        private var copied: WKWebsiteDataStore?
        private var isHeld = false
        /// Whether the next pass starts the copy clean whatever store it reads: asked by a hold for a window that reads nothing.
        private var cleanNext = false
        /// Whether changes in the source are read as they come: only while held, as a panel needs its session current.
        private var isFollowing = false
        /// Whether changes in `target` are read as they come: while a hold keeps the copy on a store, so that a cookie the
        /// site sets there with SameSite loses it too.
        private var isWatchingCopy = false
        /// The cookies in scope of the store the last pass read (`copied`), as it read them.
        private var seen: [Key: Copy] = [:]
        /// What this mirror wrote, as it wrote it. The keys outlive a relaunch, the copies do not (nil).
        private var written: [Key: Copy?] = [:]
        private var queue: Task<Void, Never>?
        private var waiting = false
        /// The wait the waiting pass was asked with: a pass asked for sooner cuts it.
        private var waitingFor: Duration = .zero
        /// Passes asked for and passes ended, in order; each `whenCurrent` waits for the last one asked when it was called.
        private var asked = 0, ended = 0
        private var waiters: [UUID: (pass: Int, then: (Bool) -> Void)] = [:]
        private var observers: [NSObjectProtocol] = []

        /// `defaults` and `key` keep the names of the cookies written, so that a relaunch with another profile in
        /// front still takes out what came from the last one.
        init(into target: WKHTTPCookieStore, defaults: UserDefaults, key: String, log: @escaping (String) -> Void) {
            self.target = target
            self.defaults = defaults
            rememberKey = key
            self.log = log
            super.init()
            for stored in defaults.stringArray(forKey: key) ?? [] { written[Key(stored)] = .some(nil) }
            // Host access granted or taken away: what is in scope may have changed.
            let names = [WKWebExtensionContext.permissionMatchPatternsWereGrantedNotification,
                         WKWebExtensionContext.grantedPermissionMatchPatternsWereRemovedNotification,
                         WKWebExtensionContext.permissionMatchPatternsWereDeniedNotification]
            observers = names.map {
                NotificationCenter.default.addObserver(forName: $0, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.sync() }
                }
            }
        }

        deinit {
            observers.forEach(NotificationCenter.default.removeObserver)
        }

        /// For an extension that has no mirror: the cookies a mirror wrote into `target` in an earlier session, as `defaults`
        /// remembers them under `key`, are deleted and forgotten; nothing else in `target` is touched. `target` is the set's,
        /// shared by its extensions: each of the set's other mirrors writes its own copy of a deleted cookie again. `others`
        /// is asked once the deletes are done, so a mirror made while they ran is told too.
        /// Nil when none are remembered, else the deletion, which a panel of the extension waits for before its page loads.
        static func forgetCopies(in target: WKHTTPCookieStore, defaults: UserDefaults, key: String,
                                 others: @escaping () -> [Mirror]) -> Task<Void, Never>? {
            guard let stored = defaults.stringArray(forKey: key), !stored.isEmpty else { return nil }
            let remembered = Set(stored.map(Key.init))
            return Task {
                var deleted: [HTTPCookie] = []
                for cookie in await target.allCookies() where remembered.contains(Key(cookie)) {
                    await target.deleteCookie(cookie)
                    deleted.append(cookie)
                }
                defaults.removeObject(forKey: key)
                others().forEach { $0.recopy(deleted) }
            }
        }

        /// Cookies that left `target` for another reason than this mirror: its next pass, asked for now, sets its own copies
        /// of them again. The rest of the copy is left as it is, a cookie the site changed there included. A panel waiting
        /// now is answered after a pass that starts after this, at once rather than after the delay: a running pass read
        /// what it had seen before.
        func recopy(_ cookies: [HTTPCookie]) {
            guard !cookies.isEmpty else { return }
            cookies.forEach { seen[Key($0)] = nil }
            sync(after: waiters.isEmpty ? Mirror.delay : .zero)
            // `asked` is now that pass: a new one, or the one that was waiting and has not read anything yet.
            for (id, waiter) in waiters { waiters[id] = (asked, waiter.then) }
        }

        /// The profile store to copy from, or nil to stop: the copy starts clean, so nothing of the sites stays but the new
        /// store's cookies, whoever set the rest.
        /// A private store is never read. Nothing changes while the mirror is held. The store is read when the mirror
        /// moves to it, and its later changes wait for a hold: each pass reads the whole profile's cookies, and a busy page
        /// changes them several times a second (measured), while only a panel needs the copy current.
        /// ponytail: with no panel open, a sign-in or sign-out in a tab reaches the copy only when a panel opens, the front
        /// profile changes or host access changes; follow while the background runs too if an extension's worker ever
        /// reads its site's session by cookie.
        func follow(_ store: WKWebsiteDataStore?, isPrivate: Bool) {
            guard !isHeld else { return }
            move(to: store, isPrivate: isPrivate, following: false)
        }

        /// While a panel of the extension is open its session must not change under it: the first hold reads `store` at
        /// once and follows its changes, and those of the copy while it holds a store, and until `release` neither `follow`
        /// nor another hold moves the mirror. A hold for a window that reads nothing empties the copy of the sites at once,
        /// though the mirror read nothing before either: what an earlier such panel's site set here goes. Only that pass:
        /// what this panel's site sets stays, its SameSite attribute included.
        func hold(_ store: WKWebsiteDataStore?, isPrivate: Bool) {
            guard !isHeld else { return }
            move(to: store, isPrivate: isPrivate, following: true)
            isHeld = true
            watchCopy(isHeldOnStore)
            if isPrivate || store == nil {
                cleanNext = true
                sync(after: .zero)
            }
        }

        /// A hold's clean start that no pass has made yet goes with it: the copy stays what it was for whatever comes next.
        func release() {
            isHeld = false
            cleanNext = false
            watchCopy(false)
        }

        /// The extension unloads, or its mirror is about to be dropped: no hold, and neither store is watched any more, as
        /// a store does not retain its observers. The pass this asks for, with no source, empties the copy of the sites
        /// when the mirror stays.
        /// ponytail: that clean pass also deletes another mirror's copy of a host both extensions list, and does not tell it
        /// to copy again as `forgetCopies` does; upgrade when two installed extensions share a host.
        func stop() {
            release()
            follow(nil, isPrivate: false)
        }

        private func watchCopy(_ on: Bool) {
            guard on != isWatchingCopy else { return }
            isWatchingCopy = on
            if on { target.add(self) } else { target.remove(self) }
        }

        /// Whether a hold keeps the copy on a profile's store, so a panel of the extension shows that profile's session.
        var isHeldOnStore: Bool { isHeld && source != nil }

        private func move(to store: WKWebsiteDataStore?, isPrivate: Bool, following: Bool) {
            let store = isPrivate ? nil : store
            let moved = store !== source
            guard moved || following != isFollowing else { return }
            if isFollowing { source?.httpCookieStore.remove(self) }
            source = store
            isFollowing = following && store != nil
            if isFollowing { store?.httpCookieStore.add(self) }
            // Read now: a panel that opens checks its session at once.
            if moved || isFollowing { sync(after: .zero) }
        }

        /// A pass after the ones already asked for, `delay` from now. A burst of changes in the source, as a page load makes,
        /// is one pass.
        func sync(after delay: Duration = Mirror.delay) {
            guard !waiting else {
                // Asked for sooner, as now: the pass that waits stops waiting.
                if delay < waitingFor { queue?.cancel() }
                return
            }
            waiting = true
            waitingFor = delay
            asked += 1
            let previous = queue
            queue = Task { [weak self] in
                await previous?.value
                try? await Task.sleep(for: delay)
                await self?.pass()
            }
        }

        /// How long a change waits for the ones after it: a busy page made a pass about every 300 ms at 200 ms (measured).
        nonisolated static let delay: Duration = .seconds(1)

        /// How long a cookie the site sets in the copy with SameSite waits for its rewrite: the site may send its session
        /// cookie again with SameSite inside the frame, and until the rewrite the frame's requests go without it.
        /// ponytail: a frame that sends a cookie with SameSite on many responses costs one read of the profile's store about
        /// every 50 ms; upgrade to a pass that only rewrites, with no read of the source, if that shows.
        nonisolated static let copyDelay: Duration = .milliseconds(50)

        /// Calls `then` once the copy holds what the source holds now and, while a hold keeps it on a store, no cookie with
        /// SameSite the mirror has found in it keeps the attribute: at once when no pass is waiting or running, else when
        /// the pass asked for last, which reads the source and the copy as they are now, has ended. `then(false)` instead
        /// if that pass has not ended within `limit`; each call is answered once.
        /// ponytail: a panel that asks while the copy is being read for a change the store has just told of is not held for
        /// it (one read of the set's store); count the reads in flight if a second panel of one extension ever shows signed
        /// out for an instant.
        func whenCurrent(within limit: Duration, _ then: @escaping (Bool) -> Void) {
            guard ended < asked else { return then(true) }
            let id = UUID()
            waiters[id] = (asked, then)
            Task {
                try? await Task.sleep(for: limit)
                waiters.removeValue(forKey: id)?.then(false)
            }
        }

        /// The source while followed: a pass after `delay`. The copy while watched: see `copyChanged`.
        nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            MainActor.assumeIsolated { cookieStore === target ? copyChanged() : sync() }
        }

        /// A change in the copy: a pass after `copyDelay`, cutting the wait of one asked for the source, when a cookie of
        /// the sites there has SameSite and can be rebuilt without it. The mirror's own copies and rewrites carry none, so
        /// its own writes lead to no loop: at most one more pass, which writes nothing.
        private func copyChanged() {
            let target = target
            Task { [weak self] in
                let cookies = await target.allCookies()
                guard let self else { return }
                let hosts = hosts
                let due = cookies.contains {
                    Mirror.sameSite(of: $0) != nil && ExtensionCompatSiteCookies.covers($0.domain, hosts)
                        && Mirror.withoutSameSite($0) != nil
                }
                if due { sync(after: Mirror.copyDelay) }
            }
        }

        private func pass() async {
            waiting = false
            let hosts = hosts, hasAccess = hasAccess, store = source
            // Decided as the source is read, so a pass that began before a move leaves the clean start to the next one, and
            // a move away and back before any pass read the other store is no change.
            let clean = store !== copied || cleanNext
            copied = store
            cleanNext = false
            var now: [Key: HTTPCookie] = [:]
            if let store = store?.httpCookieStore {
                for cookie in await store.allCookies() {
                    var host = cookie.domain.lowercased()
                    if host.hasPrefix(".") { host.removeFirst() }
                    guard ExtensionCompatSiteCookies.covers(host, hosts), hasAccess(host) else { continue }
                    now[Key(cookie)] = cookie
                }
            }
            let changed = clean ? now : now.filter { seen[$0.key] != Copy($0.value) }
            let gone = Set(written.keys).subtracting(now.keys)
            seen = now.mapValues(Copy.init)
            // The cookies that keep their SameSite when the pass ends, as the mirror could not rebuild them without it.
            var kept = Set<Key>()
            for (key, cookie) in changed {
                // Rebuilt only to drop Lax or Strict: any other cookie is written as the source's, all it holds kept.
                var copy = cookie
                if Mirror.sameSite(of: cookie) != nil {
                    if let plain = Mirror.withoutSameSite(cookie) { copy = plain } else { kept.insert(key) }
                }
                await target.setCookie(copy)
                written[key] = .some(Copy(copy))
            }
            var deleted = 0
            if clean || !gone.isEmpty {
                for cookie in await target.allCookies() {
                    let key = Key(cookie)
                    if clean {
                        // Another source: of the sites, only its cookies stay, whatever set the others and whatever access says.
                        guard now[key] == nil, ExtensionCompatSiteCookies.covers(cookie.domain, hosts) else { continue }
                    } else {
                        guard gone.contains(key), let mine = written[key] else { continue }
                        // Changed here since it was written: the extension's own now.
                        if let mine, mine != Copy(cookie) { continue }
                    }
                    await target.deleteCookie(cookie)
                    deleted += 1
                }
                gone.forEach { written[$0] = nil }
            }
            var rewritten = 0
            if isHeldOnStore {
                // What the site set here with the attribute, the same without it, for as long as the hold lasts (asked again
                // after every write). `written` stays as it is: the site's cookie over a copy stays the extension's own,
                // unless it is that copy again but for SameSite.
                // ponytail: a change or a deletion made here between this read and the write of a cookie, by the site or by
                // another mirror, is undone, and that window spans the writes before it; compare and set if a store ever
                // offers that.
                for cookie in await target.allCookies()
                where isHeldOnStore && Mirror.sameSite(of: cookie) != nil && ExtensionCompatSiteCookies.covers(cookie.domain, hosts) {
                    guard let plain = Mirror.withoutSameSite(cookie) else {
                        kept.insert(Key(cookie))
                        continue
                    }
                    await target.setCookie(plain)
                    kept.remove(Key(cookie))
                    rewritten += 1
                }
            }
            let names = written.keys.map(\.stored).sorted()
            if names != (defaults.stringArray(forKey: rememberKey) ?? []).sorted() {
                if names.isEmpty { defaults.removeObject(forKey: rememberKey) } else { defaults.set(names, forKey: rememberKey) }
            }
            if !changed.isEmpty || deleted > 0 || rewritten > 0 || !kept.isEmpty {
                log("site cookies: set \(changed.count), deleted \(deleted), rewritten \(rewritten), mirrored \(written.count)"
                    + (kept.isEmpty ? "" : ", kept \(kept.count) with SameSite"))
            }
            ended += 1
            passed?()
            for (id, waiter) in waiters where waiter.pass <= ended {
                waiters[id] = nil
                waiter.then(true)
            }
        }
    }
}
