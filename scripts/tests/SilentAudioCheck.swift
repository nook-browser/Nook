// Licensed under GPL-3.0. See LICENSE.
//
//  swiftc Packages/NookWeb/Sources/NookWeb/SilentAudioScript.swift scripts/tests/SilentAudioCheck.swift -o /tmp/x && /tmp/x
//
//  In a hidden page an AudioContext with nothing to play is suspended; it wakes for a sound and
//  when the page shows; one holding a source the script cannot watch is left running. Runs the
//  shipped script in a real web view off screen, where the page fakes document.hidden. Every
//  sound is silent. On a machine with no audio output nothing can run and the check says so.

import AppKit
import WebKit

@main
struct SilentAudioCheck {
    @MainActor static func main() async {
        _ = NSApplication.shared
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.addUserScript(WKUserScript(
            source: SilentAudioScript.source(grace: 300), injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: config)
        // WebKit starts no audio for a view that is in no window.
        let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        window.orderBack(nil)

        let loaded = Loaded()
        web.navigationDelegate = loaded
        await loaded.load("""
            <script>
            window.fakeHidden = false;
            Object.defineProperty(document, 'hidden', { get: () => window.fakeHidden, configurable: true });
            window.setHidden = hidden => { window.fakeHidden = hidden; document.dispatchEvent(new Event('visibilitychange')); };
            // A context that renders, with a silent path to the speakers for sources to join.
            window.make = () => {
                const ctx = new AudioContext();
                ctx.quiet = new GainNode(ctx, { gain: 0 });
                ctx.quiet.connect(ctx.destination);
                ctx.resume();
                return ctx;
            };
            window.tone = ctx => { const o = new OscillatorNode(ctx); o.connect(ctx.quiet); o.start(); return o; };
            </script>
            """, in: web)

        @discardableResult func js(_ source: String) async -> Any? {
            do { return try await web.evaluateJavaScript("(() => { \(source) })()") } catch { preconditionFailure("\(source): \(error)") }
        }
        /// Waits for a JavaScript condition; false when it does not hold within `seconds`.
        func holds(_ condition: String, within seconds: Double = 8) async -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                if await js("return !!(\(condition))") as? Bool == true { return true }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            return false
        }
        func expect(_ condition: String, _ what: String) async {
            if await holds(condition) { return }
            let states = await js("return [window.a, window.b, window.c].map(x => x && x.state).join()") ?? ""
            preconditionFailure("\(what): \(states)")
        }
        /// True when `condition` is still true after four grace periods (timers run at 1 Hz off screen).
        func stays(_ condition: String, _ what: String) async {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            let still = await js("return !!(\(condition))") as? Bool
            precondition(still == true, what)
        }

        let made = await js("try { window.a = make(); return true } catch (e) { return false }") as? Bool
        guard made == true, await holds("a.state === 'running'", within: 5) else {
            print("SilentAudioCheck skipped: no AudioContext runs here (no audio output?)")
            exit(0)
        }
        let wrapped = await js("return a instanceof AudioContext && a.constructor === AudioContext && AudioContext.name === 'AudioContext'") as? Bool
        precondition(wrapped == true, "wrapped constructors")

        // Shown: a context with nothing to play keeps running.
        await stays("a.state === 'running'", "a shown page is left alone")

        // Hidden: it is suspended, a sound wakes it, and it runs for as long as the sound does.
        await js("setHidden(true)")
        await expect("a.state === 'suspended'", "hidden and idle is suspended")
        await js("window.osc = tone(a)")
        await expect("a.state === 'running'", "a starting sound wakes it")
        await stays("a.state === 'running'", "runs while a source plays")
        await js("osc.stop()")
        await expect("a.state === 'suspended'", "suspended again after the sound ends")
        await js("const s = new AudioBufferSourceNode(a, { buffer: new AudioBuffer({ length: 24000, sampleRate: a.sampleRate }) }); s.connect(a.quiet); s.start()")
        await expect("a.state === 'running'", "a buffer source wakes it")
        await expect("a.state === 'suspended'", "suspended again after the buffer ends")

        // The page's own resume is honored. One that plays nothing is not undone twice.
        await js("a.resume()")
        await expect("a.state === 'running'", "the page can resume it")
        await stays("a.state === 'running'", "a page that insists is left alone while hidden")

        // Shown again, then hidden again: back to the rule.
        await js("setHidden(false); setHidden(true)")
        await expect("a.state === 'suspended'", "the rule returns after the page was shown")
        await js("setHidden(false)")
        await expect("a.state === 'running'", "showing the page wakes it")

        // A context the page suspends itself, even one already suspended here, is the page's to resume.
        await js("setHidden(true)")
        await expect("a.state === 'suspended'", "suspended once more")
        await js("a.suspend(); setHidden(false)")
        await stays("a.state === 'suspended'", "the page's own suspend is not undone")
        await js("a.close()")

        // A source the script cannot watch keeps its context running.
        await js("setHidden(true); window.b = make(); b.createScriptProcessor(256, 1, 1); window.c = make(); c.createMediaStreamDestination()")
        await expect("b.state === 'running' && c.state === 'running'", "contexts start")
        await stays("b.state === 'running' && c.state === 'running'", "script processor and stream contexts are kept")
        await js("b.close(); c.close()")

        // A media element source: suspended while the element is paused, awake while it plays.
        await js("""
            const bytes = new Uint8Array(44 + 4000).fill(128);
            const view = new DataView(bytes.buffer);
            [[0, 0x52494646], [8, 0x57415645], [12, 0x666d7420], [36, 0x64617461]].forEach(([at, tag]) => view.setUint32(at, tag));
            view.setUint32(4, 36 + 4000, true); view.setUint32(16, 16, true); view.setUint16(20, 1, true); view.setUint16(22, 1, true);
            view.setUint32(24, 8000, true); view.setUint32(28, 8000, true); view.setUint16(32, 1, true); view.setUint16(34, 8, true);
            view.setUint32(40, 4000, true);
            window.el = new Audio(URL.createObjectURL(new Blob([bytes], { type: 'audio/wav' })));
            el.loop = true;
            window.c = make();
            c.createMediaElementSource(el).connect(c.quiet);
            """)
        await expect("c.state === 'suspended'", "paused media element: suspended")
        await js("el.play()")
        await expect("c.state === 'running' && !el.paused", "a playing element wakes it")
        await stays("c.state === 'running'", "runs while the element plays")
        await js("el.pause()")
        await expect("c.state === 'suspended'", "suspended once the element pauses")

        print("SilentAudioCheck passed")
        exit(0)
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
