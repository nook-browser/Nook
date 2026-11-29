// Licensed under GPL-3.0. See LICENSE.
//
//  DevCaptureCheck.swift
//  Nook
//
//  Ring buffers, cursors, batch parsing and the per-frame rate cap behind the DevPanel and DevMCP,
//  what `onEntry` hears for chrome.debugger, and the capture a debugger client forces on one view.
//
//    swiftc -parse-as-library Packages/NookWeb/Sources/NookWeb/DevTools/DevLog.swift \
//           Packages/NookWeb/Sources/NookWeb/DevTools/DevEntries.swift \
//           Packages/NookWeb/Sources/NookWeb/DevTools/DevCapture.swift \
//           Packages/NookWeb/Sources/NookWeb/DevTools/DevPick.swift \
//           Packages/NookWeb/Sources/NookWeb/DevTools/DevPerf.swift \
//           Packages/NookWeb/Sources/NookWeb/DevTools/DevCaptureScript.swift \
//           Packages/NookWeb/Sources/NookWeb/DevTools/DevPickerScript.swift \
//           Packages/NookBlocker/Sources/NookBlocker/WKUserScript+NookOwned.swift \
//           Packages/NookWeb/Checks/DevCaptureCheck.swift -o /tmp/devcapture && /tmp/devcapture
//

import AppKit
import WebKit

@main
struct DevCaptureCheck {
    @MainActor static func main() async {
        buffersAndParsing()
        onEntryFires()
        noBodiesWithoutDeveloperMode()
        await forcedCaptureWithoutDeveloperMode()
        await forcedCaptureReadsNoBodies()
        await captureSurvivesHandlerReAdded()
        await firstEventIsPrompt()
        await nextLineWaitsOnlyTheRest()
        await burstIsStillBatched()
        print("DevCaptureCheck passed")
        exit(0)
    }

    /// `onEntry` hears each console line as logged, repeats included, and each request when it starts and when it
    /// ends or fails; a Resource Timing row is started and done at once. A body, or a message past the rate cap, is
    /// not heard.
    @MainActor static func onEntryFires() {
        let capture = DevCapture(now: { 0 })
        var heard: [String] = []
        capture.onEntry = { entry in
            switch entry {
            case .console(let line):
                heard.append("console \(line.level) \(line.message) \(line.location ?? "-")")
            case .network(let request, let started):
                heard.append("\(started ? "start" : "change") \(request.key ?? "-") \(request.state.rawValue) \(request.status ?? 0)")
            }
        }
        capture.ingest([
            ["k": "c", "level": "log", "msg": "hi"],
            ["k": "c", "level": "log", "msg": "hi"],
            ["k": "c", "level": "uncaught", "msg": "boom", "at": "https://a.test/app.js:3"],
            ["k": "n", "id": "f1", "phase": "start", "kind": "fetch", "method": "POST", "url": "https://a.test/api"],
            ["k": "n", "id": "f1", "phase": "end", "status": 201],
            ["k": "n", "id": "f1", "phase": "body", "resB": "{}"],
            ["k": "n", "id": "x1", "phase": "start", "kind": "xhr", "method": "GET", "url": "https://a.test/b"],
            ["k": "n", "id": "x1", "phase": "fail", "err": "Network error"],
            ["k": "n", "id": "r1", "phase": "res", "kind": "script", "url": "https://cdn.test/a.js", "status": 200],
            ["k": "p", "t": "fcp", "time": 300],
        ], frameURL: nil)
        precondition(heard == [
            "console log hi -", "console log hi -", "console uncaught boom https://a.test/app.js:3",
            "start f1 pending 0", "change f1 done 201",
            "start x1 pending 0", "change x1 failed 0",
            "start r1 done 200",
        ], "\(heard)")
        precondition(capture.console.items.first?.repeatCount == 2, "the panel still folds repeats")

        heard = []
        capture.ingest((0..<250).map { ["k": "c", "level": "log", "msg": "x\($0)"] as [String: Any] }, frameURL: nil)
        precondition(heard.count == DevCapture.perFrameLimit - 10, "only admitted messages are heard: \(heard.count)")
    }

    /// Bodies are kept only while Developer Mode is on: once it is off, the bodies a page's script still posts (a document
    /// loaded with them while a debugger client keeps the capture) are dropped, and the rest of each request is kept.
    @MainActor static func noBodiesWithoutDeveloperMode() {
        let capture = DevCapture(now: { 0 })
        func post(_ id: String) {
            capture.ingest([
                ["k": "n", "id": id, "phase": "start", "kind": "fetch", "method": "POST", "url": "https://a.test/\(id)", "reqB": "sent"],
                ["k": "n", "id": id, "phase": "end", "status": 200, "resB": "answer"],
                ["k": "n", "id": id, "phase": "body", "resB": "streamed"],
            ], frameURL: nil)
        }
        post("on")
        capture.keepsBodies = false
        post("off")
        let on = capture.network.items.first { $0.key == "on" }, off = capture.network.items.first { $0.key == "off" }
        precondition(on?.requestBody == "sent" && on?.responseBody == "streamed", "with Developer Mode on: \(String(describing: on))")
        precondition(off?.state == .done && off?.status == 200 && off?.method == "POST", "the request itself: \(String(describing: off))")
        precondition(off?.requestBody == nil && off?.responseBody == nil,
                     "kept with Developer Mode off: \(String(describing: off?.requestBody)) \(String(describing: off?.responseBody))")
    }

    /// Developer Mode puts the capture script in the shared configuration. A debugger client forces it on one view
    /// instead, and on the document that view already shows; forced off, no capture script is left for the next one.
    @MainActor static func forcedCaptureWithoutDeveloperMode() async {
        _ = NSApplication.shared
        let capture = DevCapture()
        var lines: [String] = []
        capture.onEntry = { if case .console(let line) = $0 { lines.append(line.message) } }
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let feed = Feed(capture)
        view.configuration.userContentController.add(feed, name: DevCaptureScript.handlerName)
        let loaded = Loaded()
        view.navigationDelegate = loaded
        func hasScript() -> Bool {
            view.configuration.userContentController.userScripts.contains { $0.source.hasPrefix(DevCaptureScript.marker) }
        }
        func wait(for line: String, seconds: TimeInterval = 3) async -> Bool {
            let deadline = Date() + seconds
            while !lines.contains(line), Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
            return lines.contains(line)
        }

        await loaded.load("<p>loaded before the client came</p>", in: view)
        _ = try? await view.evaluateJavaScript("console.log('unforced'); 1")
        let unforced = await wait(for: "unforced", seconds: 1)
        precondition(!hasScript() && !unforced, "nothing captures before it is forced")

        DevCaptureScript.setForced(true, in: view)
        precondition(hasScript())
        _ = try? await view.evaluateJavaScript("console.log('current'); 1")
        let current = await wait(for: "current")
        precondition(current, "the document shown already is captured")
        await loaded.load("<script>console.log('next')</script>", in: view)
        let next = await wait(for: "next")
        precondition(next, "the next document is captured")
        // Forcing twice installs once.
        DevCaptureScript.setForced(true, in: view)
        precondition(view.configuration.userContentController.userScripts.filter { $0.source.hasPrefix(DevCaptureScript.marker) }.count == 1)

        DevCaptureScript.setForced(false, in: view)
        precondition(!hasScript(), "no capture script stays once the client is gone")
        await loaded.load("<script>console.log('after')</script>", in: view)
        let after = await wait(for: "after", seconds: 1)
        precondition(!after, "the next document is not captured")
    }

    /// A debugger client's capture reads no bodies, Developer Mode's does: the same fetch has none in the one and its body
    /// in the other, and Developer Mode turned on while a client is attached brings bodies to the next document.
    @MainActor static func forcedCaptureReadsNoBodies() async {
        _ = NSApplication.shared
        let capture = DevCapture()
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let controller = view.configuration.userContentController
        let feed = Feed(capture)
        controller.add(feed, name: DevCaptureScript.handlerName)
        let loaded = Loaded()
        view.navigationDelegate = loaded
        // The row once the fetch has ended, and a body had time to follow in a later batch.
        func fetched(_ text: String) async -> DevNetworkEntry? {
            await loaded.load("<script>fetch('data:text/plain,\(text)').then(r => r.text())</script>", in: view)
            let deadline = Date() + 3
            while Date() < deadline, capture.network.items.last(where: { $0.url.hasSuffix(text) })?.state != .done {
                try? await Task.sleep(for: .milliseconds(50))
            }
            try? await Task.sleep(for: .milliseconds(600))
            return capture.network.items.last { $0.url.hasSuffix(text) && $0.state == .done }
        }
        DevCaptureScript.setForced(true, in: view)
        let quiet = await fetched("quiet")
        precondition(quiet != nil && quiet?.responseBody == nil, "a client's capture: \(String(describing: quiet?.responseBody))")
        // What Developer Mode turned on does.
        DevCaptureScript.setInstalled(true, in: controller)
        precondition(controller.userScripts.filter { $0.source.hasPrefix(DevCaptureScript.marker) }.count == 1, "one capture script")
        let shown = await fetched("shown")
        precondition(shown?.responseBody == "shown", "Developer Mode's capture: \(String(describing: shown?.responseBody))")
    }

    /// A page Developer Mode captures already, or one a client detached from, still has the script when a client
    /// attaches: PageSession then registers its handler anew, and the page's lines must reach that one.
    @MainActor static func captureSurvivesHandlerReAdded() async {
        let capture = DevCapture()
        var lines: [String] = []
        capture.onEntry = { if case .console(let line) = $0 { lines.append(line.message) } }
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let controller = view.configuration.userContentController
        let feed = Feed(capture)
        controller.add(feed, name: DevCaptureScript.handlerName)
        DevCaptureScript.setInstalled(true, in: controller)
        let loaded = Loaded()
        view.navigationDelegate = loaded
        await loaded.load("<p>captured from the start</p>", in: view)
        func logged(_ line: String, seconds: TimeInterval = 3) async -> Bool {
            _ = try? await view.evaluateJavaScript("console.log('\(line)'); 1")
            let deadline = Date() + seconds
            while !lines.contains(line), Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
            return lines.contains(line)
        }
        let before = await logged("before")
        precondition(before, "Developer Mode's capture works")

        // What attachDevCaptureHandler does, then the forced capture.
        controller.removeScriptMessageHandler(forName: DevCaptureScript.handlerName)
        controller.add(feed, name: DevCaptureScript.handlerName)
        DevCaptureScript.setForced(true, in: view)
        let after = await logged("after")
        precondition(after, "the page's lines reach the handler registered anew")

        // Detached (handler gone), then attached again in the same document.
        controller.removeScriptMessageHandler(forName: DevCaptureScript.handlerName)
        let gone = await logged("gone", seconds: 1)
        precondition(!gone)
        controller.add(feed, name: DevCaptureScript.handlerName)
        DevCaptureScript.setForced(true, in: view)
        let again = await logged("again")
        precondition(again, "a client attaching again hears the same document")
    }

    /// A page capturing into `capture` through `feed`, as PageSession hosts it.
    @MainActor static func capturing() async -> (WKWebView, DevCapture, Feed) {
        let capture = DevCapture()
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let feed = Feed(capture)
        view.configuration.userContentController.add(feed, name: DevCaptureScript.handlerName)
        DevCaptureScript.setInstalled(true, in: view.configuration.userContentController)
        let loaded = Loaded()
        view.navigationDelegate = loaded
        await loaded.load("<p>captured</p>", in: view)
        return (view, capture, feed)
    }

    /// The first line after a quiet spell is posted at once, not on the batch timer: measured, a debugger client's
    /// `read_console_messages` right after a `console.log` found nothing. From the log to `onEntry`, median of 20.
    @MainActor static func firstEventIsPrompt() async {
        let (view, capture, _) = await capturing()
        var heard: [String: Date] = [:]
        capture.onEntry = { if case .console(let line) = $0, heard[line.message] == nil { heard[line.message] = Date() } }
        var took: [Double] = []
        for i in 0..<20 {
            try? await Task.sleep(for: .seconds(1))
            let line = "prompt \(i)", sent = Date()
            _ = try? await view.evaluateJavaScript("console.log('\(line)'); 1")
            while heard[line] == nil, Date() < sent + 2 { try? await Task.sleep(for: .milliseconds(1)) }
            took.append((heard[line] ?? sent + 2).timeIntervalSince(sent) * 1000)
        }
        let sorted = took.sorted(), median = (sorted[9] + sorted[10]) / 2
        print("console.log after a quiet second to onEntry, ms: \(took.map { Int($0.rounded()) }), median \(Int(median.rounded()))")
        precondition(median <= 50, "the first line after a quiet second took \(median) ms (median of 20)")
    }

    /// A line logged 150 ms after one that was posted at once waits only for the rest of those 250 ms: it arrives about
    /// 100 ms after it was logged, where waiting a whole 250 ms made it about 250 ms. Median of 5, from the gap between
    /// the two arrivals.
    @MainActor static func nextLineWaitsOnlyTheRest() async {
        let (view, capture, _) = await capturing()
        var heard: [String: Date] = [:]
        capture.onEntry = { if case .console(let line) = $0, heard[line.message] == nil { heard[line.message] = Date() } }
        var late: [Double] = []
        for i in 0..<5 {
            try? await Task.sleep(for: .seconds(1))
            let first = "posted \(i)", next = "next \(i)", sent = Date()
            _ = try? await view.evaluateJavaScript("console.log('\(first)'); setTimeout(() => console.log('\(next)'), 150); 1")
            while heard[next] == nil, Date() < sent + 2 { try? await Task.sleep(for: .milliseconds(1)) }
            late.append(((heard[next] ?? sent + 2).timeIntervalSince(heard[first] ?? sent)) * 1000 - 150)
        }
        let median = late.sorted()[2]
        print("a line 150 ms after a post, from its log to onEntry, ms: \(late.map { Int($0.rounded()) }), median \(Int(median.rounded()))")
        precondition(median < 200, "a line 150 ms after a post arrived \(median) ms after it was logged (median of 5)")
    }

    /// Lines that follow within the batch window still go together: a loop of 200 in one or two posts, a line every 5 ms
    /// in a handful, and none lost.
    @MainActor static func burstIsStillBatched() async {
        let (view, _, feed) = await capturing()
        func arrived(_ count: Int) async -> Bool {
            let deadline = Date() + 3
            while feed.lines < count, Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
            try? await Task.sleep(for: .milliseconds(300))
            return feed.lines == count
        }
        try? await Task.sleep(for: .seconds(1))
        feed.posts = 0
        _ = try? await view.evaluateJavaScript("for (let i = 0; i < 200; i++) console.log('burst ' + i); 1")
        let burst = await arrived(200)
        precondition(burst && feed.lost == 0 && feed.posts <= 2, "200 lines: \(feed.lines) in \(feed.posts) posts, \(feed.lost) lost")
        try? await Task.sleep(for: .seconds(1))
        feed.posts = 0
        feed.lines = 0
        // From here: a hidden page's own interval timers are throttled to a few a second (measured).
        let streamed = Date()
        for i in 0..<120 {
            _ = try? await view.evaluateJavaScript("console.log('tick \(i)'); 1")
            try? await Task.sleep(for: .milliseconds(5))
        }
        // One post at once, then one per 250 ms while the lines keep coming: a loaded machine streams them more slowly.
        let batches = Int(Date().timeIntervalSince(streamed) / 0.25) + 2
        let ticks = await arrived(120)
        precondition(ticks && feed.lost == 0 && feed.posts <= batches,
                     "a line every 5 ms: \(feed.lines) lines in \(feed.posts) posts, \(batches) at most")
    }

    @MainActor static func buffersAndParsing() {
        // Ring buffer: oldest go first, the drop is counted, ids stay stable.
        var log = DevLog<DevConsoleEntry>(capacity: 3)
        for i in 0..<5 { log.append(DevConsoleEntry(level: "log", message: "m\(i)")) }
        precondition(log.items.map(\.message) == ["m2", "m3", "m4"])
        precondition(log.dropped == 2)
        precondition(log.lastSeq == 5)
        precondition(log.since(3).map(\.message) == ["m3", "m4"])
        precondition(log.since(5).isEmpty)

        // An update moves the entry past the cursor so a poller sees it again.
        var net = DevLog<DevNetworkEntry>(capacity: 10)
        net.append(DevNetworkEntry(key: "r1", kind: "fetch", method: "GET", url: "https://a.test/x"))
        let firstID = net.items[0].id
        let cursor = net.lastSeq
        net.update(key: "r1") { $0.status = 200 }
        precondition(net.since(cursor).first?.status == 200)
        precondition(net.items[0].id == firstID, "id survives an update")
        net.update(key: "missing") { $0.status = 500 }
        precondition(net.items.count == 1)

        var clock = 100.0
        let capture = DevCapture(now: { clock })

        // Malformed bodies change nothing.
        capture.ingest("nope", frameURL: nil)
        capture.ingest([["k": 3]], frameURL: nil)
        capture.ingest([["k": "c"]], frameURL: nil)
        precondition(capture.console.items.isEmpty && capture.network.items.isEmpty)

        // Console entries, repeats collapse, errors counted.
        capture.ingest([
            ["k": "c", "level": "log", "msg": "hello"],
            ["k": "c", "level": "log", "msg": "hello"],
            ["k": "c", "level": "error", "msg": "boom", "at": "app.js:4"],
        ], frameURL: "https://a.test/")
        precondition(capture.console.items.count == 2)
        precondition(capture.console.items[0].repeatCount == 2)
        precondition(capture.errorCount == 1)
        precondition(capture.console.items[1].location == "app.js:4")

        // A fetch start and end merge into one row.
        capture.ingest([
            ["k": "n", "id": "f1", "phase": "start", "kind": "fetch", "method": "POST", "url": "https://a.test/api",
             "reqH": ["content-type": "application/json"], "reqB": "{}"],
            ["k": "n", "id": "f1", "phase": "end", "status": 201, "dur": 12.5],
            ["k": "n", "id": "f1", "phase": "body", "resB": "{\"ok\":true}"],
            ["k": "n", "id": "r9", "phase": "res", "kind": "script", "url": "https://cdn.test/a.js", "dur": 3, "size": 900],
            ["k": "n", "id": "f2", "phase": "start", "kind": "xhr", "method": "GET", "url": "https://a.test/b"],
            ["k": "n", "id": "f2", "phase": "fail", "err": "TypeError: Load failed"],
        ], frameURL: nil)
        precondition(capture.network.items.count == 3)
        let post = capture.network.items[0]
        precondition(post.status == 201 && post.method == "POST" && post.responseBody == "{\"ok\":true}")
        precondition(post.requestHeaders["content-type"] == "application/json")
        precondition(capture.network.items[2].error == "TypeError: Load failed")
        precondition(capture.errorCount == 2, "a failed request counts as an error")

        // Per-frame rate cap: 200 a second, the rest counted, a new second resets it.
        let flood = (0..<250).map { ["k": "c", "level": "log", "msg": "x\($0)"] as [String: Any] }
        capture.ingest(flood, frameURL: "https://spam.test/")
        precondition(capture.droppedMessages == 50)
        clock += 1.5
        capture.ingest([["k": "c", "level": "log", "msg": "after"]], frameURL: "https://spam.test/")
        precondition(capture.console.items.last?.message == "after")

        // The script reports what its own queue refused.
        capture.ingest([["k": "d", "n": 99_000]], frameURL: "https://other.test/")
        precondition(capture.droppedMessages == 99_050)

        // Blocker log and per-host counts.
        capture.recordBlock(DevBlockEntry(action: .blocked, url: "https://ads.test/a.js"))
        capture.recordBlock(DevBlockEntry(action: .blocked, url: "https://ads.test/b.js"))
        capture.recordBlock(DevBlockEntry(action: .blocked, url: "https://ads.test/b.js"))
        precondition(capture.blocked.items.count == 2 && capture.blocked.items[1].count == 2, "a repeat raises the count")
        precondition(capture.network.items.filter { $0.kind == "blocked" }.count == 2, "each blocked URL once in Network")
        capture.recordBlock(DevBlockEntry(action: .blocked, url: "https://px.test/p.gif"))
        capture.recordBlock(DevBlockEntry(action: .madeHTTPS, url: "http://px.test/x"))
        precondition(capture.blockedHosts.map(\.host) == ["ads.test", "px.test"])
        precondition(capture.blockedHosts.first?.count == 2)

        let rules = DevPageRules(procedural: ["{}"], scriptletCode: """
        function setConstant(a, b) { if (x) { safe.uboLog(a); } }
        out.push(1)
        try {
        setConstant("ytInitialPlayerResponse.adPlacements", "undefined")
        } catch ( e ) { }
        try {
        jsonPrune("a", "b")
        } catch ( e ) { }
        try {
        setConstant("other", "1")
        } catch ( e ) { }
        """)
        precondition(rules.scriptlets == ["setConstant", "jsonPrune"], "\(rules.scriptlets)")
        capture.pageRules = rules

        // Perf: interactions keep their longest entry; INP is the worst under 50 interactions.
        capture.ingest([
            ["k": "p", "t": "event", "id": 7, "name": "click", "start": 100, "dur": 120, "ps": 130, "pe": 190, "target": "button.save"],
            ["k": "p", "t": "event", "id": 7, "name": "pointerup", "start": 100, "dur": 80, "ps": 101, "pe": 150],
            ["k": "p", "t": "event", "id": 8, "name": "keydown", "start": 400, "dur": 40, "ps": 405, "pe": 420],
            ["k": "p", "t": "event", "id": 0, "name": "mousemove", "start": 1, "dur": 300, "ps": 1, "pe": 2],
            ["k": "p", "t": "event", "id": 9, "name": "broken"],
            ["k": "p", "t": "lcp", "time": 812.4, "size": 50_000, "target": "img.hero", "url": ""],
            ["k": "p", "t": "fcp", "time": 300],
            ["k": "p", "t": "nav", "ttfb": 90, "dcl": 500, "load": 900],
        ], frameURL: nil)
        let worst = capture.perf.inp!
        precondition(capture.perf.interactionCount == 2, "id 0 and malformed entries ignored")
        precondition(worst.id == 7 && worst.duration == 120 && worst.name == "click")
        precondition(worst.inputDelay == 30 && worst.processing == 60 && worst.presentationDelay == 30)
        precondition(capture.perf.lcp == 812.4 && capture.perf.lcpURL == nil)
        precondition(capture.perf.summary.contains("Largest contentful paint: 812 ms (good) on img.hero"))
        precondition(capture.perf.inpRating == .good)
        precondition(DevPerf.rating(201, good: 200, poor: 500) == .needsImprovement)
        precondition(DevPerf.rating(500, good: 200, poor: 500) == .needsImprovement)
        precondition(DevPerf.rating(501, good: 200, poor: 500) == .poor)
        precondition(capture.perf.summary.contains("input delay 30 ms, processing 60 ms, presentation delay 30 ms"))
        precondition(capture.perf.advice == ["Every measured number is good."])
        var slow = DevPerf()
        slow.ingest(["t": "nav", "ttfb": 2100, "dcl": 0, "load": 0])
        slow.ingest(["t": "fcp", "time": 3300])
        slow.ingest(["t": "lcp", "time": 5200, "target": "img.hero", "url": "https://cdn.test/h.jpg"])
        slow.ingest(["t": "event", "id": 1, "name": "keydown", "start": 0, "dur": 264, "ps": 88, "pe": 268, "target": "input#q"])
        let advice = slow.advice
        precondition(advice.count == 4, "\(advice)")
        precondition(advice[0].hasPrefix("The server took 2100 ms"))
        precondition(advice[1].contains("waiting on the first byte"), "slow FCP after slow TTFB blames the first byte")
        precondition(advice[2].contains("https://cdn.test/h.jpg"))
        precondition(advice[3].hasPrefix("The keydown handlers on input#q ran for 180 ms"), "processing dominates")
        var empty = DevPerf()
        precondition(empty.advice.isEmpty, "nothing measured, nothing said")
        empty.ingest(["t": "fcp", "time": 100])
        precondition(empty.advice.isEmpty)
        var many = DevPerf()
        for i in 1...100 { many.ingest(["t": "event", "id": i, "name": "click", "start": 0, "dur": Double(i), "ps": 0, "pe": 0]) }
        precondition(many.inp?.duration == 98, "98th percentile past 50 interactions")

        // A rewrite logged after the navigation began survives that navigation's commit.
        capture.markNavigationStart()
        capture.recordBlock(DevBlockEntry(action: .strippedParams, url: "https://a.test/?utm_source=x", target: "https://a.test/"))
        capture.markNavigationStart()
        capture.reset()
        precondition(capture.blocked.items.map(\.action) == [.strippedParams], "\(capture.blocked.items.map(\.action))")

        capture.reset()
        precondition(capture.blocked.items.isEmpty && capture.pageRules == nil && capture.perf.isEmpty)
        precondition(capture.console.items.isEmpty && capture.network.items.isEmpty)
        precondition(capture.errorCount == 0 && capture.droppedMessages == 0)
    }
}

/// The page's capture handler, as PageSession registers it: batches go to the capture.
@MainActor
final class Feed: NSObject, WKScriptMessageHandler {
    let capture: DevCapture
    /// Batches posted, the console lines in them, and the count of lines the script's queue refused.
    var posts = 0, lines = 0, lost = 0
    init(_ capture: DevCapture) { self.capture = capture }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        let batch = message.body as? [[String: Any]] ?? []
        posts += 1
        lines += batch.filter { $0["k"] as? String == "c" }.count
        lost += batch.compactMap { $0["k"] as? String == "d" ? $0["n"] as? Int : nil }.reduce(0, +)
        capture.ingest(message.body, frameURL: nil)
    }
}

@MainActor
final class Loaded: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Never>?

    func load(_ html: String, in web: WKWebView) async {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            web.loadHTMLString(html, baseURL: URL(string: "https://example.test/"))
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        continuation?.resume()
        continuation = nil
    }
}
