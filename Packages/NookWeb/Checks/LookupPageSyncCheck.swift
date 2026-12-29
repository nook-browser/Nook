// Licensed under GPL-3.0. See LICENSE.
//
//  LookupPageSyncCheck.swift
//  Nook
//
//  A lookup page filling in, in a real web view under the page's own content policy: parts join
//  in order, the empty shapes go, and the scroll place and an opened quote stay.
//
//    L=Packages/NookWeb/Sources/NookWeb/Lookup
//    swiftc $L/LookupModels.swift $L/LookupTimes.swift $L/LookupPageRenderer.swift $L/LookupPageSync.swift \
//           Packages/NookWeb/Checks/LookupPageSyncCheck.swift -o /tmp/lookup-sync && /tmp/lookup-sync
//

import AppKit
import WebKit

@main
@MainActor
struct LookupPageSyncCheck {
    static func main() async throws {
        _ = NSApplication.shared
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        var record = LookupRecord(request: "best things")
        record.sources = (1...3).map { number in
            LookupSource(hit: LookupHit(url: URL(string: "https://example.com/\(number)")!, title: "Page \(number)", snippet: ""), search: 0, title: "Page \(number)", wasRead: true)
        }
        func option(_ name: String, tops: [Int] = []) -> LookupOption { LookupOption(name: name, detail: "About \(name).", source: 1, tops: tops, quote: "The page on \(name).") }
        func run(_ script: String) async throws -> String { String(describing: try await view.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .defaultClient) ?? "") }
        func expect(_ script: String, _ wanted: String, line: UInt = #line) async throws {
            let got = try await run(script)
            precondition(got == wanted, got, line: line)
        }
        func show() async throws {
            let shown = try await view.callAsyncJavaScript(
                LookupPageSync.script, arguments: ["id": record.id.uuidString, "html": LookupPageRenderer.body(record, live: true), "title": LookupPageRenderer.title(record)], in: nil, contentWorld: .defaultClient)
            precondition(shown as? Bool == true)
        }
        // no page yet: nothing to bring up to date
        let early = try await view.callAsyncJavaScript(LookupPageSync.script, arguments: ["id": record.id.uuidString, "html": "", "title": ""], in: nil, contentWorld: .defaultClient)
        precondition(early as? Bool == false)
        let page = LookupPageRenderer.html(record)
        // a website the tab has moved on to is left alone
        view.loadHTMLString("<title>Site</title><main id=site>Hello</main>", baseURL: URL(string: "https://example.com/\(record.id.uuidString)/page.html"))
        while (try? await run("return document.title")) != "Site" { try await Task.sleep(for: .milliseconds(20)) }
        let elsewhere = try await view.callAsyncJavaScript(LookupPageSync.script, arguments: ["id": record.id.uuidString, "html": "<p>x</p>", "title": "x"], in: nil, contentWorld: .defaultClient)
        precondition(elsewhere as? Bool == false)
        try await expect("return document.querySelector('main').textContent", "Hello")
        view.loadHTMLString(page, baseURL: URL(fileURLWithPath: "/tmp/Lookups/\(record.id.uuidString)/page.html"))
        while (try? await run("return document.querySelector('#title')?.textContent ?? ''")) != "best things" { try await Task.sleep(for: .milliseconds(20)) }

        record.answer = LookupAnswer(title: "Best Things", options: [option("Alpha")], layout: .picks)
        try await show()
        let names = "return [...document.querySelectorAll('#items > *')].map(e => e.id).join(' ')"
        try await expect(names, "pick-alpha wait-1 wait-2 wait-3")
        try await expect("return document.title", "Best Things")

        // opened, scrolled and marked by the person's side of things; then two more parts
        _ = try await run("document.querySelector('#pick-alpha details').open = true; document.querySelector('#pick-alpha').mark = 1; scrollTo(0, 120)")
        let place = try await run("return scrollY")
        record.answer!.options.append(option("Beta"))
        try await show()
        // the unchanged part is the very same one
        try await expect("const a = document.querySelector('#pick-alpha'); return `${a.mark} ${a.querySelector('details').open} ${scrollY}`", "1 true \(place)")
        try await expect(names, "pick-alpha pick-beta wait-1 wait-2 wait-3")

        // a changed part is swapped with its quote still open, and one that comes to lead moves up
        record.answer!.options[0].imageFile = "item1.jpg"
        record.answer!.options.insert(option("Gamma", tops: [1, 2]), at: 0)
        try await show()
        try await expect(names, "pick-gamma pick-alpha pick-beta wait-1 wait-2 wait-3")
        try await expect("const a = document.querySelector('#pick-alpha'); return `${!!a.querySelector('img')} ${a.querySelector('details').open} ${a.hasAttribute('data-reveal')}`", "true true false")
        try await expect("return document.querySelector('#lede').textContent", "Two of the three pages name the Gamma the best overall.")

        // the end: the shapes go, and the page is the one on disk
        record.outcome = .done
        try await show()
        try await expect(names, "pick-gamma pick-alpha pick-beta")
        try await expect("return document.querySelectorAll('[aria-busy]').length", "0")
        try await expect("return document.querySelectorAll('script').length", "0")
        print("LookupPageSyncCheck passed")
        exit(0)
    }
}
