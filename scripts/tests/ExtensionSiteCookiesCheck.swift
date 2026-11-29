// Licensed under GPL-3.0. See LICENSE.
//
//  ExtensionSiteCookiesCheck.swift
//  Nook
//
//  The mirror of an extension's site cookies (`ExtensionCompatSiteCookies.Mirror`), run against real cookie stores.
//  Compiles the shipped source:
//
//    swiftc Nook/Managers/ExtensionManager/ExtensionCompatSiteCookies.swift \
//           scripts/tests/ExtensionSiteCookiesCheck.swift \
//           -o /tmp/extension-site-cookies-check && /tmp/extension-site-cookies-check
//

import Foundation
import WebKit

@main
struct ExtensionSiteCookiesCheck {
    @MainActor
    static func main() {
        siteCookiesMirror()
        siteCookiesNeverFromPrivate()
        siteCookiesHeldWhileAPanelIsOpen()
        siteCookiesFollowedOnlyWhileHeld()
        siteCookiesCurrentBeforeAPanelLoads()
        siteCookiesTellWhetherHeldOnAStore()
        siteCookiesHoldCutsAWaitingPass()
        siteCookiesStartCleanOnAMove()
        siteCookiesHoldDuringARunningPass()
        siteCookiesPrivateHoldStartsEmpty()
        siteCookiesHoldReleasedBeforeItsPass()
        siteCookiesPrivateHoldDuringARunningPass()
        siteCookiesForgottenWithoutAMirror()
        siteCookiesWaitIsBounded()
        siteCookiesForgettingLeavesAnotherExtensionsCopy()
        siteCookiesRecopyDuringARunningPass()
        siteCookiesCopiesCarryNoSameSite()
        siteCookiesSetInTheCopyLoseSameSite()
        siteCookiesCopySentAgainWithSameSiteIsStillACopy()
        siteCookiesCopyNotWatchedOnceReleased()
        siteCookiesStoppedWatchesNothing()
        siteCookiesTwoMirrorsShareTheCopy()
        siteCookiesWithoutSameSiteCopiedAsTheyAre()
        siteCookiesSetInTheCopyRewrittenAtOnce()
        print("ExtensionSiteCookiesCheck passed")
    }

    @MainActor
    static func spin(_ seconds: TimeInterval, until done: () -> Bool) {
        let end = Date() + seconds
        while !done() && Date() < end { RunLoop.main.run(until: Date() + 0.02) }
    }

    /// A cookie for a test store.
    static func siteCookie(_ name: String, _ value: String, domain: String = ".claude.ai", httpOnly: Bool = false,
                           expires: Date? = nil, sameSite: HTTPCookieStringPolicy? = nil) -> HTTPCookie {
        var properties: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: "/", .secure: "TRUE"]
        if httpOnly { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        if let expires { properties[.expires] = expires }
        if let sameSite { properties[.sameSitePolicy] = sameSite.rawValue }
        return HTTPCookie(properties: properties)!
    }

    /// The cookies of a store.
    @MainActor
    static func siteCookieList(in store: WKWebsiteDataStore) -> [HTTPCookie] {
        var all: [HTTPCookie]?
        store.httpCookieStore.getAllCookies { all = $0 }
        spin(10) { all != nil }
        return all ?? []
    }

    /// The cookies of a store, by name.
    @MainActor
    static func siteCookies(in store: WKWebsiteDataStore) -> [String: HTTPCookie] {
        Dictionary(siteCookieList(in: store).map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// Whether a cookie read from a store carries a SameSite attribute: one set without it reads back as "none" (measured).
    static func hasSameSite(_ cookie: HTTPCookie?) -> Bool {
        cookie?.sameSitePolicy == .sameSiteLax || cookie?.sameSitePolicy == .sameSiteStrict
    }

    /// The attributes in which two cookies differ, SameSite left out.
    static func attributesDiffering(_ a: HTTPCookie?, _ b: HTTPCookie?) -> [String] {
        func attributes(_ cookie: HTTPCookie?) -> [String: String] {
            var found: [String: String] = [:]
            for (key, value) in cookie?.properties ?? [:] where key != .sameSitePolicy { found[key.rawValue] = "\(value)" }
            return found
        }
        let x = attributes(a), y = attributes(b)
        return Set(x.keys).union(y.keys).filter { x[$0] != y[$0] }.sorted()
    }

    @MainActor
    static func setSiteCookie(_ cookie: HTTPCookie, in store: WKWebsiteDataStore) {
        var done = false
        store.httpCookieStore.setCookie(cookie) { done = true }
        spin(10) { done }
    }

    @MainActor
    static func deleteSiteCookie(_ name: String, in store: WKWebsiteDataStore) {
        guard let cookie = siteCookies(in: store)[name] else { return }
        var done = false
        store.httpCookieStore.delete(cookie) { done = true }
        spin(10) { done }
    }

    /// The names and values of a store's cookies once they read `expected`, or as they are after 10 s.
    @MainActor
    static func siteCookieValues(in store: WKWebsiteDataStore, becoming expected: [String: String]) -> [String: String] {
        var now: [String: String] = [:]
        let end = Date() + 10
        repeat {
            now = siteCookies(in: store).mapValues(\.value)
            if now == expected { break }
            spin(0.2) { false }
        } while Date() < end
        return now
    }

    @MainActor
    static func siteMirror(into target: WKWebsiteDataStore, defaults: UserDefaults) -> ExtensionCompatSiteCookies.Mirror {
        let mirror = ExtensionCompatSiteCookies.Mirror(into: target.httpCookieStore, defaults: defaults, key: "mirror", log: { _ in })
        mirror.hosts = [("claude.ai", true)]
        mirror.hasAccess = { _ in true }
        return mirror
    }

    /// siteCookiesMirror: copied with their attributes, then followed while held, as while a panel is open: a change is set,
    /// a cookie that went is deleted. A cookie of another site is never copied, one the extension's pages set is left alone
    /// until the source changes it, a new source replaces everything of the sites, and a relaunch with no source yet takes
    /// out what the last launch wrote.
    @MainActor
    static func siteCookiesMirror() {
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        let defaults = UserDefaults(suiteName: "nook-site-cookies-check-\(UUID().uuidString)")!
        let later = Date() + 3600
        setSiteCookie(siteCookie("session", "s1", httpOnly: true), in: source)
        setSiteCookie(siteCookie("active", "a1", domain: "claude.ai", expires: later), in: source)
        setSiteCookie(siteCookie("tracker", "t1", domain: ".example.com"), in: source)
        setSiteCookie(siteCookie("lookalike", "l1", domain: "notclaude.ai"), in: source)
        let mirror = siteMirror(into: target, defaults: defaults)
        mirror.hold(source, isPrivate: false)
        var values = siteCookieValues(in: target, becoming: ["session": "s1", "active": "a1"])
        precondition(values == ["session": "s1", "active": "a1"], "copy: \(values)")
        let copied = siteCookies(in: target)
        precondition(copied["session"]?.isHTTPOnly == true && copied["session"]?.isSessionOnly == true, "HttpOnly and session cookies keep both")
        precondition(copied["active"]?.isSessionOnly == false && copied["active"]?.domain == "claude.ai", "a host cookie stays one")

        // Followed: a change and a deletion in the source.
        setSiteCookie(siteCookie("active", "a2", domain: "claude.ai", expires: later), in: source)
        values = siteCookieValues(in: target, becoming: ["session": "s1", "active": "a2"])
        precondition(values == ["session": "s1", "active": "a2"], "change: \(values)")
        deleteSiteCookie("session", in: source)
        values = siteCookieValues(in: target, becoming: ["active": "a2"])
        precondition(values == ["active": "a2"], "delete: \(values)")

        // The extension's own pages set cookies here: those stay while the source leaves them alone, even when the
        // source deletes a cookie the extension has changed since it was copied.
        setSiteCookie(siteCookie("own", "o1"), in: target)
        setSiteCookie(siteCookie("active", "mine", domain: "claude.ai", expires: later), in: target)
        setSiteCookie(siteCookie("fresh", "f1"), in: source)
        values = siteCookieValues(in: target, becoming: ["own": "o1", "active": "mine", "fresh": "f1"])
        precondition(values == ["own": "o1", "active": "mine", "fresh": "f1"], "own cookies: \(values)")
        deleteSiteCookie("active", in: source)
        spin(2) { false }
        values = siteCookieValues(in: target, becoming: ["own": "o1", "active": "mine", "fresh": "f1"])
        precondition(values == ["own": "o1", "active": "mine", "fresh": "f1"], "a changed cookie is not the mirror's: \(values)")
        // The source changes that cookie: its value wins.
        setSiteCookie(siteCookie("active", "a3", domain: "claude.ai", expires: later), in: source)
        values = siteCookieValues(in: target, becoming: ["own": "o1", "active": "a3", "fresh": "f1"])
        precondition(values == ["own": "o1", "active": "a3", "fresh": "f1"], "the source's change: \(values)")

        // Another profile comes in front: the copy starts clean, the extension's own cookies included, with the second's.
        let second = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "s2", httpOnly: true), in: second)
        mirror.release()
        mirror.follow(second, isPrivate: false)
        values = siteCookieValues(in: target, becoming: ["session": "s2"])
        precondition(values == ["session": "s2"], "switched: \(values)")

        // Host access taken away: nothing of the site stays but the extension's own.
        setSiteCookie(siteCookie("own", "o2"), in: target)
        mirror.hasAccess = { _ in false }
        mirror.sync()
        values = siteCookieValues(in: target, becoming: ["own": "o2"])
        precondition(values == ["own": "o2"], "no access: \(values)")
        mirror.hasAccess = { _ in true }
        mirror.sync()
        values = siteCookieValues(in: target, becoming: ["own": "o2", "session": "s2"])
        precondition(values == ["own": "o2", "session": "s2"], "access again: \(values)")

        // A relaunch whose first pass has no source yet: the mirror of the new launch knows what the last one wrote, and
        // leaves the extension's own.
        let relaunched = siteMirror(into: target, defaults: defaults)
        relaunched.sync()
        values = siteCookieValues(in: target, becoming: ["own": "o2"])
        precondition(values == ["own": "o2"], "relaunched: \(values)")
        spin(1) { false }
        precondition(defaults.stringArray(forKey: "mirror") == nil, "nothing left to remember")
        relaunched.follow(WKWebsiteDataStore.nonPersistent(), isPrivate: false)
        values = siteCookieValues(in: target, becoming: [:])
        precondition(values.isEmpty, "a new source after the relaunch: \(values)")
    }

    /// siteCookiesNeverFromPrivate: a private store is never read, and moving to one takes out what was mirrored.
    @MainActor
    static func siteCookiesNeverFromPrivate() {
        let regular = WKWebsiteDataStore.nonPersistent(), privateStore = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "regular"), in: regular)
        setSiteCookie(siteCookie("session", "private"), in: privateStore)
        let mirror = siteMirror(into: target, defaults: UserDefaults(suiteName: "nook-site-cookies-private-\(UUID().uuidString)")!)
        var passes = 0
        mirror.passed = { passes += 1 }
        mirror.follow(privateStore, isPrivate: true)
        spin(2) { false }
        precondition(siteCookies(in: target).isEmpty, "a private store was read")
        mirror.follow(regular, isPrivate: false)
        var values = siteCookieValues(in: target, becoming: ["session": "regular"])
        precondition(values == ["session": "regular"], "regular: \(values)")
        mirror.follow(privateStore, isPrivate: true)
        values = siteCookieValues(in: target, becoming: [:])
        precondition(values.isEmpty, "private: \(values)")
        setSiteCookie(siteCookie("later", "private"), in: privateStore)
        spin(1) { false }
        precondition(siteCookies(in: target).isEmpty && passes >= 2, "a private store was followed")
    }

    /// siteCookiesHeldWhileAPanelIsOpen: held, as while a panel of the extension is open, the mirror keeps the source the
    /// first hold gave it, whatever profile comes in front and whatever a second hold names; released, it follows again.
    @MainActor
    static func siteCookiesHeldWhileAPanelIsOpen() {
        let first = WKWebsiteDataStore.nonPersistent(), second = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "first"), in: first)
        setSiteCookie(siteCookie("session", "second"), in: second)
        let mirror = siteMirror(into: target, defaults: UserDefaults(suiteName: "nook-site-cookies-held-\(UUID().uuidString)")!)
        mirror.follow(second, isPrivate: false)
        var values = siteCookieValues(in: target, becoming: ["session": "second"])
        precondition(values == ["session": "second"], "front: \(values)")
        // A panel opens in a window of the first profile, then the second comes in front and a panel opens there too.
        mirror.hold(first, isPrivate: false)
        values = siteCookieValues(in: target, becoming: ["session": "first"])
        precondition(values == ["session": "first"], "held: \(values)")
        mirror.follow(second, isPrivate: false)
        mirror.hold(second, isPrivate: false)
        spin(1) { false }
        values = siteCookieValues(in: target, becoming: ["session": "first"])
        precondition(values == ["session": "first"], "moved while held: \(values)")
        // No panel left: the front profile's session again.
        mirror.release()
        mirror.follow(second, isPrivate: false)
        values = siteCookieValues(in: target, becoming: ["session": "second"])
        precondition(values == ["session": "second"], "released: \(values)")
        mirror.follow(nil, isPrivate: false)
        values = siteCookieValues(in: target, becoming: [:])
        precondition(values.isEmpty, "stopped: \(values)")
    }

    /// siteCookiesFollowedOnlyWhileHeld: with no panel open the source is read when the mirror moves to it, and its later
    /// changes are not; a hold, as a panel opens, reads it at once and follows it, a busy page making at most about one
    /// pass a second; released, the mirror stops following.
    @MainActor
    static func siteCookiesFollowedOnlyWhileHeld() {
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "s1"), in: source)
        let mirror = siteMirror(into: target, defaults: UserDefaults(suiteName: "nook-site-cookies-once-\(UUID().uuidString)")!)
        var passes = 0
        mirror.passed = { passes += 1 }
        mirror.follow(source, isPrivate: false)
        var values = siteCookieValues(in: target, becoming: ["session": "s1"])
        precondition(values == ["session": "s1"], "read: \(values)")
        // No panel: a change in the source is not read.
        spin(1.5) { false }
        let quiet = passes
        setSiteCookie(siteCookie("session", "s2"), in: source)
        spin(2) { false }
        precondition(passes == quiet && siteCookies(in: target)["session"]?.value == "s1", "followed with no panel: \(passes - quiet) passes")
        // A panel opens: read at once, then followed.
        let opened = Date()
        mirror.hold(source, isPrivate: false)
        values = siteCookieValues(in: target, becoming: ["session": "s2"])
        let took = Date().timeIntervalSince(opened)
        precondition(values == ["session": "s2"] && took < 0.9, "held: \(values) after \(took) s")
        // A busy page: a change every 100 ms for 3 s.
        let busy = passes
        for i in 0..<30 {
            setSiteCookie(siteCookie("session", "b\(i)"), in: source)
            spin(0.1) { false }
        }
        values = siteCookieValues(in: target, becoming: ["session": "b29"])
        precondition(values == ["session": "b29"], "followed while held: \(values)")
        precondition(passes - busy <= 5, "\(passes - busy) passes for 30 changes in 3 s")
        // The panel closes: the front profile is the same one, read no more.
        mirror.release()
        mirror.follow(source, isPrivate: false)
        spin(1.5) { false }
        let closed = passes
        setSiteCookie(siteCookie("session", "s3"), in: source)
        spin(2) { false }
        precondition(passes == closed && siteCookies(in: target)["session"]?.value == "b29", "followed after the panel closed")
    }

    /// siteCookiesCurrentBeforeAPanelLoads: a panel's page loads once `whenCurrent` answers, and by then the copy is what
    /// the hold asked for: empty for a private window, though it held a profile's session just before; that profile's
    /// session for a window of it. With nothing waiting it answers at once; a pass that does not end in time answers
    /// false, and only once.
    @MainActor
    static func siteCookiesCurrentBeforeAPanelLoads() {
        let regular = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "regular"), in: regular)
        let mirror = siteMirror(into: target, defaults: UserDefaults(suiteName: "nook-site-cookies-ready-\(UUID().uuidString)")!)
        mirror.follow(regular, isPrivate: false)
        let values = siteCookieValues(in: target, becoming: ["session": "regular"])
        precondition(values == ["session": "regular"], "front: \(values)")
        var answers: [Bool] = []
        mirror.whenCurrent(within: .seconds(5)) { answers.append($0) }
        precondition(answers == [true], "nothing waiting: \(answers)")
        // What a page that loads when `whenCurrent` answers reads first.
        func atAnswer() -> [String]? {
            var seen: [String]?
            mirror.whenCurrent(within: .seconds(5)) { current in
                answers.append(current)
                target.httpCookieStore.getAllCookies { seen = $0.map(\.value) }
            }
            spin(10) { seen != nil }
            return seen
        }
        mirror.hold(nil, isPrivate: true)
        var seen = atAnswer()
        precondition(answers == [true, true] && seen == [], "a private window's page would load with \(seen?.count ?? -1) cookies")
        mirror.release()
        mirror.hold(regular, isPrivate: false)
        seen = atAnswer()
        precondition(answers == [true, true, true] && seen == ["regular"], "a profile's page would load with \(seen ?? [])")
        // A pass that waits its second: not current within 100 ms, and the pass that ends later answers nothing more.
        mirror.sync()
        mirror.whenCurrent(within: .milliseconds(100)) { answers.append($0) }
        spin(2) { false }
        precondition(answers == [true, true, true, false], "late: \(answers)")
        mirror.release()
        mirror.follow(nil, isPrivate: false)
    }

    /// siteCookiesTellWhetherHeldOnAStore: `isHeldOnStore`, which refuses a private window's panel, is true only while a
    /// hold keeps the copy on a store: not while the mirror merely follows one, not while a private window's hold keeps
    /// it on nothing, and not once released. A second hold changes nothing.
    @MainActor
    static func siteCookiesTellWhetherHeldOnAStore() {
        let store = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        let mirror = siteMirror(into: target, defaults: UserDefaults(suiteName: "nook-site-cookies-holds-\(UUID().uuidString)")!)
        mirror.follow(store, isPrivate: false)
        precondition(!mirror.isHeldOnStore, "following, before a hold")
        mirror.hold(store, isPrivate: false)
        mirror.hold(nil, isPrivate: true)
        precondition(mirror.isHeldOnStore, "held on a store, then a private window's hold")
        mirror.release()
        precondition(!mirror.isHeldOnStore, "released")
        mirror.hold(store, isPrivate: true)
        precondition(!mirror.isHeldOnStore, "held for a private window")
        mirror.release()
        mirror.follow(nil, isPrivate: false)
        spin(1) { false }
    }

    /// siteCookiesHoldCutsAWaitingPass: a hold reads its store at once even while a pass already waits its second: the
    /// hold's pass is asked for now, and the waiting one stops waiting.
    @MainActor
    static func siteCookiesHoldCutsAWaitingPass() {
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "s1"), in: source)
        let mirror = siteMirror(into: target, defaults: UserDefaults(suiteName: "nook-site-cookies-cut-\(UUID().uuidString)")!)
        mirror.sync()
        let opened = Date()
        mirror.hold(source, isPrivate: false)
        let values = siteCookieValues(in: target, becoming: ["session": "s1"])
        let took = Date().timeIntervalSince(opened)
        precondition(values == ["session": "s1"] && took < 0.9, "held while a pass waited: \(values) after \(took) s")
        mirror.release()
        mirror.follow(nil, isPrivate: false)
        spin(1) { false }
    }

    /// siteCookiesStartCleanOnAMove: when the source changes, nothing of the sites stays in the copy but the new source's
    /// cookies: not one the site re-set here with another value, not one the mirror never wrote. Another site's cookie in
    /// the copy stays. A pass that was waiting its second when the move came is the one that cleans; two moves in a row
    /// clean for the last; a move away and back before any pass ran is no change, and the value the site set stays. Within
    /// one source the rule is as before: a cookie gone from the source stays when it was changed here.
    @MainActor
    static func siteCookiesStartCleanOnAMove() {
        let a = WKWebsiteDataStore.nonPersistent(), b = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "a"), in: a)
        setSiteCookie(siteCookie("keep", "a"), in: a)
        setSiteCookie(siteCookie("token", "b"), in: b)
        setSiteCookie(siteCookie("elsewhere", "x", domain: ".example.com"), in: target)
        let mirror = siteMirror(into: target, defaults: UserDefaults(suiteName: "nook-site-cookies-clean-\(UUID().uuidString)")!)
        // The copy once every pass asked for so far has ended.
        func settled() -> [String: String] {
            var done = false
            mirror.whenCurrent(within: .seconds(10)) { _ in done = true }
            spin(10) { done }
            return siteCookies(in: target).mapValues(\.value)
        }
        // A's session copied, then the site re-sets one of its cookies here with another value and sets one of its own.
        func dirtyA() {
            mirror.follow(a, isPrivate: false)
            let values = settled()
            precondition(values == ["elsewhere": "x", "session": "a", "keep": "a"], "A: \(values)")
            setSiteCookie(siteCookie("session", "mine", expires: Date() + 7200), in: target)
            setSiteCookie(siteCookie("framed", "f"), in: target)
        }
        dirtyA()
        mirror.hold(nil, isPrivate: true)
        var values = settled()
        precondition(values == ["elsewhere": "x"], "a private window's hold left \(values.count - 1) cookies of the sites")
        mirror.release()
        dirtyA()
        mirror.sync()
        mirror.follow(b, isPrivate: false)
        values = settled()
        precondition(values == ["elsewhere": "x", "token": "b"], "A to B left \(values.keys.sorted())")
        // Away and back before any pass: the copy never left A, so what the site set here stays.
        dirtyA()
        mirror.follow(b, isPrivate: false)
        mirror.follow(a, isPrivate: false)
        values = settled()
        precondition(values == ["elsewhere": "x", "session": "mine", "keep": "a", "framed": "f"], "away and back: \(values)")
        // Two moves in a row: clean for the last.
        mirror.follow(b, isPrivate: false)
        mirror.follow(nil, isPrivate: false)
        values = settled()
        precondition(values == ["elsewhere": "x"], "two moves: \(values.keys.sorted())")
        // Within B: a cookie gone from B stays when it was changed here, one the mirror wrote and nobody changed goes.
        setSiteCookie(siteCookie("extra", "b"), in: b)
        mirror.follow(b, isPrivate: false)
        values = settled()
        precondition(values == ["elsewhere": "x", "token": "b", "extra": "b"], "B: \(values.keys.sorted())")
        setSiteCookie(siteCookie("token", "mine", expires: Date() + 7200), in: target)
        deleteSiteCookie("token", in: b)
        deleteSiteCookie("extra", in: b)
        mirror.sync()
        values = settled()
        precondition(values == ["elsewhere": "x", "token": "mine"], "within B: \(values.keys.sorted())")
        mirror.follow(nil, isPrivate: false)
        spin(1) { false }
    }

    /// siteCookiesHoldDuringARunningPass: a hold that comes while a pass of the old source runs (here from inside that
    /// pass, as it asks `hasAccess`) is answered by `whenCurrent` only once the pass that reads the new source has ended:
    /// a private window's page then finds none of the old source's cookies, though the running pass still wrote them.
    @MainActor
    static func siteCookiesHoldDuringARunningPass() {
        let regular = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "regular"), in: regular)
        let mirror = siteMirror(into: target, defaults: UserDefaults(suiteName: "nook-site-cookies-running-\(UUID().uuidString)")!)
        var held = false, seen: [String]?
        mirror.hasAccess = { [weak mirror] _ in
            guard let mirror, !held else { return true }
            held = true
            mirror.hold(nil, isPrivate: true)
            mirror.whenCurrent(within: .seconds(5)) { _ in target.httpCookieStore.getAllCookies { seen = $0.map(\.name) } }
            return true
        }
        mirror.follow(regular, isPrivate: false)
        spin(10) { seen != nil }
        precondition(held && seen == [], "a private window's page would load with \(seen?.count ?? -1) cookies")
        mirror.release()
        mirror.follow(nil, isPrivate: false)
        spin(1) { false }
    }

    /// siteCookiesPrivateHoldStartsEmpty: a hold for a window that reads nothing starts from an empty copy even when the
    /// mirror did not move: in a fresh mirror whose copy still holds a cookie a site set there, and when a private panel
    /// closes and another opens in one turn after the first one's site set a cookie. Only the hold's pass cleans: a later
    /// pass with no source leaves what the private panel's site set since.
    @MainActor
    static func siteCookiesPrivateHoldStartsEmpty() {
        let a = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "a"), in: a)
        setSiteCookie(siteCookie("elsewhere", "x", domain: ".example.com"), in: target)
        setSiteCookie(siteCookie("framed", "earlier"), in: target)
        let mirror = siteMirror(into: target, defaults: UserDefaults(suiteName: "nook-site-cookies-empty-\(UUID().uuidString)")!)
        func settled() -> [String: String] {
            var current: Bool?
            mirror.whenCurrent(within: .seconds(10)) { current = $0 }
            spin(10) { current != nil }
            precondition(current == true, "the copy was not current within 10 s")
            return siteCookies(in: target).mapValues(\.value)
        }
        // A fresh mirror: nothing moves, the copy still holds what a site set before.
        mirror.hold(nil, isPrivate: true)
        var values = settled()
        precondition(values == ["elsewhere": "x"], "a fresh private hold left \(values.keys.sorted())")
        // The private panel's site sets a cookie; a pass with no source that is no hold's leaves it.
        setSiteCookie(siteCookie("framed", "private"), in: target)
        mirror.sync()
        values = settled()
        precondition(values == ["elsewhere": "x", "framed": "private"], "a pass while privately held left \(values.keys.sorted())")
        // That panel closes and another private one opens in the same turn: the close's move to A is undone before a pass.
        mirror.release()
        mirror.follow(a, isPrivate: false)
        mirror.hold(nil, isPrivate: true)
        values = settled()
        precondition(values == ["elsewhere": "x"], "a private panel reopened in one turn found \(values.keys.sorted())")
        mirror.release()
        mirror.follow(nil, isPrivate: false)
        spin(1) { false }
    }

    /// siteCookiesHoldReleasedBeforeItsPass: a private window's hold released before its pass ran asks for no clean start:
    /// back on the store the copy last read, what the site changed or added in the copy stays.
    @MainActor
    static func siteCookiesHoldReleasedBeforeItsPass() {
        let a = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "a"), in: a)
        setSiteCookie(siteCookie("elsewhere", "x", domain: ".example.com"), in: target)
        let mirror = siteMirror(into: target, defaults: UserDefaults(suiteName: "nook-site-cookies-released-\(UUID().uuidString)")!)
        func settled() -> [String: String] {
            var current: Bool?
            mirror.whenCurrent(within: .seconds(10)) { current = $0 }
            spin(10) { current != nil }
            precondition(current == true, "the copy was not current within 10 s")
            return siteCookies(in: target).mapValues(\.value)
        }
        mirror.follow(a, isPrivate: false)
        var values = settled()
        precondition(values == ["elsewhere": "x", "session": "a"], "A: \(values)")
        setSiteCookie(siteCookie("session", "mine"), in: target)
        setSiteCookie(siteCookie("framed", "f"), in: target)
        // A private window's panel opens and closes, and A is in front again, all before the hold's pass starts.
        mirror.hold(nil, isPrivate: true)
        mirror.release()
        mirror.follow(a, isPrivate: false)
        values = settled()
        precondition(values == ["elsewhere": "x", "session": "mine", "framed": "f"], "a released hold cleaned: \(values)")
        mirror.follow(nil, isPrivate: false)
        spin(1) { false }
    }

    /// siteCookiesPrivateHoldDuringARunningPass: a private window's hold that comes while a pass runs, with no move (the
    /// mirror read no store before either), still empties the copy: the running pass decided before the hold, so the next
    /// one cleans, and `whenCurrent` answers after it. Here the hold comes as the running pass logs what it took out.
    @MainActor
    static func siteCookiesPrivateHoldDuringARunningPass() {
        let target = WKWebsiteDataStore.nonPersistent()
        let defaults = UserDefaults(suiteName: "nook-site-cookies-running-private-\(UUID().uuidString)")!
        // What a last launch wrote and is still in the copy: the first pass, with no source, takes it out and logs that.
        setSiteCookie(siteCookie("old", "o"), in: target)
        defaults.set(["old\t.claude.ai\t/"], forKey: "mirror")
        setSiteCookie(siteCookie("framed", "f"), in: target)
        setSiteCookie(siteCookie("elsewhere", "x", domain: ".example.com"), in: target)
        var hook: (() -> Void)?
        let mirror = ExtensionCompatSiteCookies.Mirror(into: target.httpCookieStore, defaults: defaults, key: "mirror", log: { _ in hook?() })
        mirror.hosts = [("claude.ai", true)]
        mirror.hasAccess = { _ in true }
        var seen: [String]?
        hook = { [weak mirror] in
            hook = nil
            mirror?.hold(nil, isPrivate: true)
            mirror?.whenCurrent(within: .seconds(5)) { _ in target.httpCookieStore.getAllCookies { seen = $0.map(\.name) } }
        }
        mirror.sync(after: .zero)
        spin(10) { seen != nil }
        precondition(hook == nil && seen == ["elsewhere"], "a private window's page would load with \(seen ?? [])")
        mirror.release()
        spin(1) { false }
    }

    /// siteCookiesForgottenWithoutAMirror: an extension with no mirror this launch, whose mirror of the last launch left
    /// copies: exactly those leave the store before a panel loads, another site's cookie and one the extension's pages
    /// set stay, and nothing is remembered after. With nothing remembered there is no deletion to wait for.
    @MainActor
    static func siteCookiesForgottenWithoutAMirror() {
        typealias M = ExtensionCompatSiteCookies.Mirror
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        let defaults = UserDefaults(suiteName: "nook-site-cookies-forgotten-\(UUID().uuidString)")!
        precondition(M.forgetCopies(in: target.httpCookieStore, defaults: defaults, key: "mirror", others: { [] }) == nil, "nothing remembered")
        setSiteCookie(siteCookie("session", "s1", httpOnly: true), in: source)
        setSiteCookie(siteCookie("active", "a1", domain: "claude.ai"), in: source)
        do {
            // The last launch: its mirror copied the two and remembers them.
            let earlier = siteMirror(into: target, defaults: defaults)
            earlier.follow(source, isPrivate: false)
            let values = siteCookieValues(in: target, becoming: ["session": "s1", "active": "a1"])
            precondition(values == ["session": "s1", "active": "a1"], "the earlier copy: \(values)")
            spin(2) { defaults.stringArray(forKey: "mirror")?.count == 2 }
        }
        setSiteCookie(siteCookie("own", "o1"), in: target)
        setSiteCookie(siteCookie("elsewhere", "x", domain: ".example.com"), in: target)
        guard let forgetting = M.forgetCopies(in: target.httpCookieStore, defaults: defaults, key: "mirror", others: { [] }) else {
            preconditionFailure("the copies of the last launch are remembered")
        }
        var done = false
        Task { await forgetting.value; done = true }
        spin(10) { done }
        let values = siteCookies(in: target).mapValues(\.value)
        precondition(done && values == ["own": "o1", "elsewhere": "x"], "a panel would load with \(values)")
        precondition(defaults.stringArray(forKey: "mirror") == nil, "still remembered")
    }

    /// siteCookiesForgettingLeavesAnotherExtensionsCopy: two extensions of one set copy into its one store; the first has no
    /// mirror this launch and its last launch's copies go. The second's copy under the same key is back after its next
    /// pass, also when its mirror became one of the set's only after the forget began, and a cookie its site changed in
    /// the copy under another key stays as changed.
    @MainActor
    static func siteCookiesForgettingLeavesAnotherExtensionsCopy() {
        typealias M = ExtensionCompatSiteCookies.Mirror
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        let defaults = UserDefaults(suiteName: "nook-site-cookies-shared-\(UUID().uuidString)")!
        setSiteCookie(siteCookie("session", "s1"), in: source)
        setSiteCookie(siteCookie("prefs", "p1", domain: ".example.com"), in: source)
        do {
            // The first extension's mirror of the last launch; its site is claude.ai only.
            let earlier = M(into: target.httpCookieStore, defaults: defaults, key: "first", log: { _ in })
            earlier.hosts = [("claude.ai", true)]
            earlier.hasAccess = { _ in true }
            earlier.follow(source, isPrivate: false)
            spin(5) { defaults.stringArray(forKey: "first")?.count == 1 }
        }
        let second = M(into: target.httpCookieStore, defaults: defaults, key: "second", log: { _ in })
        second.hosts = [("claude.ai", true), ("example.com", true)]
        second.hasAccess = { _ in true }
        second.follow(source, isPrivate: false)
        var values = siteCookieValues(in: target, becoming: ["session": "s1", "prefs": "p1"])
        precondition(values == ["session": "s1", "prefs": "p1"], "the second's copy: \(values)")
        setSiteCookie(siteCookie("prefs", "changed", domain: ".example.com"), in: target)
        // The second joins the set's mirrors only after the forget began, as one made while it runs does.
        var mirrors: [M] = []
        guard let forgetting = M.forgetCopies(in: target.httpCookieStore, defaults: defaults, key: "first", others: { mirrors }) else {
            preconditionFailure("the first's copies of the last launch are remembered")
        }
        mirrors.append(second)
        var done = false
        Task { await forgetting.value; done = true }
        spin(10) { done }
        precondition(siteCookies(in: target)["session"] == nil, "the first's copy was not deleted")
        values = siteCookieValues(in: target, becoming: ["session": "s1", "prefs": "changed"])
        precondition(values == ["session": "s1", "prefs": "changed"], "after the first's copies went: \(values)")
    }

    /// siteCookiesRecopyDuringARunningPass: another extension's forget took a copy out of the shared store, and has it
    /// recopied while a pass runs that a panel waits for. The panel is answered only after a pass that started after the
    /// recopy, asked for at once: at its answer the copy is back.
    @MainActor
    static func siteCookiesRecopyDuringARunningPass() {
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "s1"), in: source)
        setSiteCookie(siteCookie("other", "o1"), in: source)
        var hook: (() -> Void)?
        let mirror = ExtensionCompatSiteCookies.Mirror(
            into: target.httpCookieStore, defaults: UserDefaults(suiteName: "nook-site-cookies-recopy-\(UUID().uuidString)")!,
            key: "mirror", log: { _ in hook?() })
        mirror.hosts = [("claude.ai", true)]
        mirror.hasAccess = { _ in true }
        mirror.follow(source, isPrivate: false)
        let values = siteCookieValues(in: target, becoming: ["session": "s1", "other": "o1"])
        precondition(values == ["session": "s1", "other": "o1"], "the copy: \(values)")
        guard let copied = siteCookies(in: target)["session"] else { preconditionFailure("no copy of session") }
        // Another extension's forget took `session` out of the store; the mirror still has it as seen. The next pass copies
        // a change of `other`, and as it ends a panel waits and the forget has `session` recopied.
        deleteSiteCookie("session", in: target)
        precondition(siteCookies(in: target)["session"] == nil, "the copy was not taken out")
        setSiteCookie(siteCookie("other", "o2"), in: source)
        var seen: [String: String]?
        var recopied = Date()
        var answeredAfter: TimeInterval = -1
        hook = { [weak mirror] in
            hook = nil
            mirror?.whenCurrent(within: .seconds(5)) { _ in
                answeredAfter = Date().timeIntervalSince(recopied)
                target.httpCookieStore.getAllCookies { seen = Dictionary($0.map { ($0.name, $0.value) }, uniquingKeysWith: { a, _ in a }) }
            }
            recopied = Date()
            mirror?.recopy([copied])
        }
        mirror.sync(after: .zero)
        spin(10) { seen != nil }
        precondition(hook == nil && seen == ["session": "s1", "other": "o2"], "a panel would load with \(seen ?? [:])")
        precondition(answeredAfter >= 0 && answeredAfter < 0.8, "the pass after the recopy waited \(answeredAfter) s")
    }

    /// A mirror of the sites of claude.ai that counts the passes that wrote, and waits for the copy to be current.
    @MainActor
    static func countingSiteMirror(into target: WKWebsiteDataStore, _ wrote: @escaping () -> Void)
        -> (mirror: ExtensionCompatSiteCookies.Mirror, settled: () -> Void) {
        let mirror = ExtensionCompatSiteCookies.Mirror(
            into: target.httpCookieStore, defaults: UserDefaults(suiteName: "nook-site-cookies-samesite-\(UUID().uuidString)")!,
            key: "mirror", log: { _ in wrote() })
        mirror.hosts = [("claude.ai", true)]
        mirror.hasAccess = { _ in true }
        return (mirror, { [weak mirror] in
            var current: Bool?
            mirror?.whenCurrent(within: .seconds(10)) { current = $0 }
            spin(10) { current != nil }
            precondition(current == true, "the copy was not current within 10 s")
        })
    }

    /// siteCookiesCopiesCarryNoSameSite: the site is framed in an extension page, which WebKit takes for another site, so a
    /// copy carries no SameSite attribute, and in every other one it is the source's cookie: HttpOnly, Secure, the expiry,
    /// a host-only domain and a session cookie's lack of an expiry stay. The source keeps its attribute; a pass with
    /// nothing changed writes nothing; a copy nobody changed goes when its cookie leaves the source.
    @MainActor
    static func siteCookiesCopiesCarryNoSameSite() {
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("lax", "l1", httpOnly: true, expires: Date() + 3600, sameSite: .sameSiteLax), in: source)
        setSiteCookie(siteCookie("strict", "s1", domain: "claude.ai", httpOnly: true, sameSite: .sameSiteStrict), in: source)
        var wrote = 0
        let (mirror, settled) = countingSiteMirror(into: target) { wrote += 1 }
        mirror.hold(source, isPrivate: false)
        settled()
        let original = siteCookies(in: source), copied = siteCookieList(in: target)
        precondition(copied.map(\.name).sorted() == ["lax", "strict"], "copy: \(copied.map(\.name).sorted())")
        for copy in copied {
            precondition(hasSameSite(original[copy.name]), "\(copy.name): the source lost its attribute")
            precondition(!hasSameSite(copy), "\(copy.name): the copy carries SameSite \(copy.sameSitePolicy?.rawValue ?? "")")
            let differing = attributesDiffering(copy, original[copy.name])
            precondition(differing.isEmpty, "\(copy.name): the copy differs in \(differing)")
        }
        precondition(copied.first { $0.name == "strict" }?.isSessionOnly == true, "a session cookie stays one")
        // Nothing changed: once every pass due has run, another one writes nothing.
        spin(0.3) { false }
        settled()
        let quiet = wrote
        mirror.sync(after: .zero)
        settled()
        precondition(wrote == quiet, "\(wrote - quiet) passes wrote with nothing changed")
        // Their cookies leave the source: the copies, which nobody changed, go too.
        deleteSiteCookie("lax", in: source)
        deleteSiteCookie("strict", in: source)
        spin(0.3) { false }
        settled()
        let left = siteCookies(in: target).keys.sorted()
        precondition(left.isEmpty, "copies nobody changed stayed: \(left)")
        mirror.release()
        mirror.follow(nil, isPrivate: false)
        spin(0.5) { false }
    }

    /// siteCookiesSetInTheCopyLoseSameSite: while a panel holds a profile's session, a cookie of the sites that the site
    /// sets in the copy with a SameSite attribute, a new one or one over a copy, is rewritten without it after the wait,
    /// everything else as the site set it, and a panel waiting by then is answered after that. Another site's cookie is
    /// left as it is. Nothing is adopted: the site's cookie over a copy stays the extension's own when its cookie leaves the
    /// source. The rewrite leads to no other one. Held on nothing, or not held, a cookie set in the copy keeps its attribute.
    @MainActor
    static func siteCookiesSetInTheCopyLoseSameSite() {
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "s1", httpOnly: true, expires: Date() + 3600, sameSite: .sameSiteLax), in: source)
        setSiteCookie(siteCookie("elsewhere", "x", domain: ".example.com", sameSite: .sameSiteLax), in: target)
        var wrote = 0
        let (mirror, settled) = countingSiteMirror(into: target) { wrote += 1 }
        mirror.hold(source, isPrivate: false)
        settled()
        let copied = siteCookies(in: target).mapValues(\.value)
        precondition(copied == ["session": "s1", "elsewhere": "x"], "copy: \(copied)")
        // The framed site sets a cookie of its own and refreshes the session, both SameSite=Lax, straight into the copy.
        setSiteCookie(siteCookie("framed", "f1", sameSite: .sameSiteLax), in: target)
        setSiteCookie(siteCookie("session", "mine", httpOnly: true, expires: Date() + 7200, sameSite: .sameSiteLax), in: target)
        let asSet = siteCookies(in: target)
        precondition(hasSameSite(asSet["framed"]) && hasSameSite(asSet["session"]), "set without the attribute")
        // A panel that waits once the store has told of the change is answered after the rewrite.
        spin(0.3) { false }
        var atAnswer: [HTTPCookie]?
        mirror.whenCurrent(within: .seconds(5)) { _ in target.httpCookieStore.getAllCookies { atAnswer = $0 } }
        spin(10) { atAnswer != nil }
        let names = (atAnswer ?? []).map(\.name).sorted()
        precondition(names == ["elsewhere", "framed", "session"], "at the answer: \(names)")
        for cookie in atAnswer ?? [] where cookie.name != "elsewhere" {
            precondition(!hasSameSite(cookie), "\(cookie.name) kept its SameSite")
            let differing = attributesDiffering(cookie, asSet[cookie.name])
            precondition(differing.isEmpty, "\(cookie.name) differs from what the site set in \(differing)")
        }
        precondition(hasSameSite(atAnswer?.first { $0.name == "elsewhere" }), "another site's cookie was rewritten")
        // The rewrite's own writes lead to no other one.
        let rewrote = wrote
        spin(0.3) { false }
        settled()
        precondition(wrote == rewrote, "the rewrite led to \(wrote - rewrote) more")
        // The session leaves the source: the site's session in the copy is the extension's own and stays, so does its cookie.
        deleteSiteCookie("session", in: source)
        spin(0.3) { false }
        settled()
        let values = siteCookies(in: target).mapValues(\.value)
        precondition(values == ["elsewhere": "x", "framed": "f1", "session": "mine"], "the site's cookies were taken for copies: \(values)")
        // Held on nothing, then not held: a cookie set in the copy keeps its attribute, a pass asked for included.
        mirror.release()
        mirror.hold(nil, isPrivate: true)
        settled()
        func keepsItsAttribute(_ name: String) -> Bool {
            setSiteCookie(siteCookie(name, "v", sameSite: .sameSiteLax), in: target)
            spin(0.3) { false }
            mirror.sync(after: .zero)
            settled()
            return hasSameSite(siteCookies(in: target)[name])
        }
        precondition(keepsItsAttribute("private"), "rewritten while held on nothing")
        mirror.release()
        mirror.follow(source, isPrivate: false)
        settled()
        precondition(keepsItsAttribute("unheld"), "rewritten with no panel open")
        mirror.follow(nil, isPrivate: false)
        spin(0.5) { false }
    }

    /// siteCookiesCopySentAgainWithSameSiteIsStillACopy: the site sends a copy again as it is but for SameSite=Lax, and the
    /// source loses that cookie before the next pass: it is still the mirror's copy, and goes.
    @MainActor
    static func siteCookiesCopySentAgainWithSameSiteIsStillACopy() {
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        let expires = Date() + 3600
        setSiteCookie(siteCookie("session", "s1", httpOnly: true, expires: expires, sameSite: .sameSiteLax), in: source)
        let (mirror, settled) = countingSiteMirror(into: target) {}
        mirror.hold(source, isPrivate: false)
        settled()
        precondition(siteCookies(in: target)["session"]?.value == "s1", "no copy")
        setSiteCookie(siteCookie("session", "s1", httpOnly: true, expires: expires, sameSite: .sameSiteLax), in: target)
        deleteSiteCookie("session", in: source)
        spin(0.3) { false }
        settled()
        precondition(siteCookies(in: target)["session"] == nil, "a copy sent again with SameSite was taken for the site's own")
        mirror.release()
        mirror.follow(nil, isPrivate: false)
        spin(0.5) { false }
    }

    /// siteCookiesCopyNotWatchedOnceReleased: released, the mirror no longer watches the copy: a cookie the site sets
    /// there with SameSite asks for no pass and keeps the attribute.
    @MainActor
    static func siteCookiesCopyNotWatchedOnceReleased() {
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "s1", sameSite: .sameSiteLax), in: source)
        var passes = 0
        let (mirror, settled) = countingSiteMirror(into: target) {}
        mirror.passed = { passes += 1 }
        mirror.hold(source, isPrivate: false)
        settled()
        mirror.release()
        spin(0.3) { false }
        settled()
        let before = passes
        setSiteCookie(siteCookie("framed", "f1", sameSite: .sameSiteLax), in: target)
        spin(1.3) { false }
        precondition(passes == before, "released, a change in the copy asked for \(passes - before) passes")
        precondition(hasSameSite(siteCookies(in: target)["framed"]), "rewritten once released")
        mirror.follow(nil, isPrivate: false)
        spin(0.5) { false }
    }

    /// siteCookiesStoppedWatchesNothing: a mirror stopped, as when its extension unloads or before it is dropped, while a
    /// panel held it, watches neither store any more: once the pass the stop asks for has run, changes in the source and
    /// in the copy ask for nothing.
    @MainActor
    static func siteCookiesStoppedWatchesNothing() {
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "s1", sameSite: .sameSiteLax), in: source)
        var passes = 0
        let (mirror, settled) = countingSiteMirror(into: target) {}
        mirror.passed = { passes += 1 }
        mirror.hold(source, isPrivate: false)
        settled()
        mirror.stop()
        spin(0.3) { false }
        settled()
        precondition(siteCookies(in: target).isEmpty, "the copy stayed: \(siteCookies(in: target).keys.sorted())")
        let before = passes
        setSiteCookie(siteCookie("session", "s2", sameSite: .sameSiteLax), in: source)
        setSiteCookie(siteCookie("framed", "f1", sameSite: .sameSiteLax), in: target)
        spin(1.3) { false }
        precondition(passes == before, "stopped, changes asked for \(passes - before) passes")
    }

    /// siteCookiesTwoMirrorsShareTheCopy: two extensions whose sites overlap, both held on one profile's store, copy into
    /// one store. A cookie the site sets there with SameSite on a host only one of them has is rewritten by that one, one
    /// on the host they share by either, and then nothing more runs. A change in the source reaches the copy, and the
    /// site's own cookie over the copies then stays as the site set it: neither mirror writes over it, nor runs on.
    @MainActor
    static func siteCookiesTwoMirrorsShareTheCopy() {
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "s1", httpOnly: true, sameSite: .sameSiteLax), in: source)
        var passes = 0
        let (first, firstSettled) = countingSiteMirror(into: target) {}
        let (second, secondSettled) = countingSiteMirror(into: target) {}
        first.hosts = [("claude.ai", true), ("first.example", true)]
        second.hosts = [("claude.ai", true), ("second.example", true)]
        first.passed = { passes += 1 }
        second.passed = { passes += 1 }
        func settled() {
            spin(0.3) { false }
            firstSettled()
            secondSettled()
        }
        first.hold(source, isPrivate: false)
        second.hold(source, isPrivate: false)
        settled()
        precondition(siteCookies(in: target).mapValues(\.value) == ["session": "s1"], "copy: \(siteCookies(in: target).keys.sorted())")
        setSiteCookie(siteCookie("framedFirst", "f1", domain: ".first.example", sameSite: .sameSiteLax), in: target)
        setSiteCookie(siteCookie("framedSecond", "f2", domain: ".second.example", sameSite: .sameSiteLax), in: target)
        setSiteCookie(siteCookie("framed", "f", sameSite: .sameSiteLax), in: target)
        settled()
        var values = siteCookies(in: target)
        for name in ["framedFirst", "framedSecond", "framed"] {
            precondition(values[name] != nil && !hasSameSite(values[name]), "\(name) kept its SameSite or went")
        }
        var quiet = passes
        spin(1.3) { false }
        precondition(passes == quiet, "the rewrites led to \(passes - quiet) more passes")
        setSiteCookie(siteCookie("session", "s2", httpOnly: true, sameSite: .sameSiteLax), in: source)
        settled()
        precondition(siteCookies(in: target)["session"]?.value == "s2", "the source's change did not arrive")
        setSiteCookie(siteCookie("session", "mine", httpOnly: true, sameSite: .sameSiteLax), in: target)
        settled()
        quiet = passes
        spin(1.3) { false }
        values = siteCookies(in: target)
        precondition(values["session"]?.value == "mine" && !hasSameSite(values["session"]), "the site's session: \(values["session"]?.value ?? "gone")")
        precondition(passes == quiet, "\(passes - quiet) more passes")
        first.release()
        second.release()
        first.follow(nil, isPrivate: false)
        second.follow(nil, isPrivate: false)
        spin(0.5) { false }
    }

    /// siteCookiesWithoutSameSiteCopiedAsTheyAre: a source cookie with neither Lax nor Strict, as one set without the
    /// attribute or with SameSite=None, is copied equal to the source's in every property the store gives, its SameSite
    /// as read back included, and is not written again by a later pass.
    @MainActor
    static func siteCookiesWithoutSameSiteCopiedAsTheyAre() {
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("plain", "p1", httpOnly: true, expires: Date() + 3600), in: source)
        setSiteCookie(siteCookie("none", "n1", sameSite: HTTPCookieStringPolicy(rawValue: "none")), in: source)
        let (mirror, settled) = countingSiteMirror(into: target) {}
        mirror.hold(source, isPrivate: false)
        settled()
        let original = siteCookies(in: source), copied = siteCookies(in: target)
        precondition(copied.keys.sorted() == ["none", "plain"], "copy: \(copied.keys.sorted())")
        for name in ["plain", "none"] {
            let differing = attributesDiffering(copied[name], original[name])
            precondition(differing.isEmpty && copied[name]?.sameSitePolicy == original[name]?.sameSitePolicy,
                         "\(name): the copy differs in \(differing), SameSite \(copied[name]?.sameSitePolicy?.rawValue ?? "nil")")
        }
        let changes = CookieChanges()
        target.httpCookieStore.add(changes)
        spin(0.3) { false }
        settled()
        changes.count = 0
        mirror.sync(after: .zero)
        settled()
        spin(0.3) { false }
        precondition(changes.count == 0, "a later pass wrote in the copy \(changes.count) times")
        target.httpCookieStore.remove(changes)
        mirror.release()
        mirror.follow(nil, isPrivate: false)
        spin(0.5) { false }
    }

    /// siteCookiesSetInTheCopyRewrittenAtOnce: while held, a cookie the site sets in the copy with SameSite is without it
    /// well inside half a second, which leads to no other write; a change in the source still waits its second.
    @MainActor
    static func siteCookiesSetInTheCopyRewrittenAtOnce() {
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "s1", sameSite: .sameSiteLax), in: source)
        var wrote = 0
        let (mirror, settled) = countingSiteMirror(into: target) { wrote += 1 }
        mirror.hold(source, isPrivate: false)
        settled()
        spin(0.3) { false }
        settled()
        // How long until the copy reads as `done` says, polled.
        func secondsUntil(_ done: ([String: HTTPCookie]) -> Bool) -> TimeInterval? {
            let start = Date()
            while Date().timeIntervalSince(start) < 3 {
                if done(siteCookies(in: target)) { return Date().timeIntervalSince(start) }
                spin(0.02) { false }
            }
            return nil
        }
        setSiteCookie(siteCookie("framed", "f1", sameSite: .sameSiteLax), in: target)
        let rewritten = secondsUntil { $0["framed"] != nil && !hasSameSite($0["framed"]) }
        precondition((rewritten ?? 9) < 0.5, "rewritten after \(rewritten ?? -1) s")
        let rewrote = wrote
        spin(0.3) { false }
        settled()
        precondition(wrote == rewrote, "the rewrite led to \(wrote - rewrote) more")
        setSiteCookie(siteCookie("session", "s2", sameSite: .sameSiteLax), in: source)
        let copied = secondsUntil { $0["session"]?.value == "s2" }
        precondition((copied ?? 0) >= 0.8, "the source's change arrived after \(copied ?? -1) s")
        // The site's cookie does not wait with a change in the source that waits its second.
        spin(0.3) { false }
        settled()
        setSiteCookie(siteCookie("session", "s3", sameSite: .sameSiteLax), in: source)
        setSiteCookie(siteCookie("framed", "f2", sameSite: .sameSiteLax), in: target)
        let along = secondsUntil { $0["framed"]?.value == "f2" && !hasSameSite($0["framed"]) }
        precondition((along ?? 9) < 0.5, "rewritten after \(along ?? -1) s with a change in the source waiting")
        mirror.release()
        mirror.follow(nil, isPrivate: false)
        spin(0.5) { false }
    }

    /// siteCookiesWaitIsBounded: what a panel waits for answers once: true when it ends in time, false at the limit when it
    /// does not, and nothing more when it ends after that.
    @MainActor
    static func siteCookiesWaitIsBounded() {
        var answers: [Bool] = []
        ExtensionCompatSiteCookies.whenDone(Task {}, within: .seconds(5)) { answers.append($0) }
        spin(2) { !answers.isEmpty }
        precondition(answers == [true], "ended in time: \(answers)")
        answers = []
        ExtensionCompatSiteCookies.whenDone(Task { try? await Task.sleep(for: .seconds(1.5)) }, within: .seconds(0.3)) { answers.append($0) }
        spin(3) { false }
        precondition(answers == [false], "past the limit: \(answers)")
    }
}

/// Counts the changes a cookie store tells of.
@MainActor
private final class CookieChanges: NSObject, WKHTTPCookieStoreObserver {
    var count = 0
    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        MainActor.assumeIsolated { count += 1 }
    }
}
