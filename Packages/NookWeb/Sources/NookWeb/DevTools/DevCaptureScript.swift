// Licensed under GPL-3.0. See LICENSE.
//
//  DevCaptureScript.swift
//  Nook
//
//  The page-world script behind the Console and Network tabs. It has to share the page's world
//  to wrap its console and fetch, so its handler only ever appends log lines.
//

import WebKit

enum DevCaptureScript {
    static let handlerName = "nookDevCapture"
    static let marker = "// Nook Dev Capture"

    static var userScript: WKUserScript { userScript(bodies: true) }

    /// Developer Mode's capture reads request and response bodies for its Network tab. A debugger client's reads none:
    /// nobody reads them there, each costs the page a clone of the response read whole, and each is a message the rate
    /// cap counts against the page's own events (measured: of 200 fetches of 60 KB answers in a burst, a third of the
    /// starts reached the client).
    static func userScript(bodies: Bool) -> WKUserScript {
        WKUserScript(source: bodies ? source : sourceWithoutBodies, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
    }

    /// Adds or removes the capture and picker scripts, the capture with or without bodies. Reads the bridged array fully
    /// before clearing it (Release-only trap).
    static func setInstalled(_ on: Bool, bodies: Bool = true, in controller: WKUserContentController) {
        let scripts = [(marker, userScript(bodies: bodies)), (DevPickerScript.marker, DevPickerScript.userScript)]
        var all = Array(controller.userScripts)
        let isDev = { (s: WKUserScript) in scripts.contains { s.source.hasPrefix($0.0) } }
        if on {
            // The capture of the other kind makes way: each starts with its own first line.
            let other = marker + (bodies ? withoutBodies : "") + "\n"
            if all.contains(where: { $0.source.hasPrefix(other) }) {
                controller.resetUserScripts(to: all.nookOwned.filter { !$0.source.hasPrefix(other) })
                all = Array(controller.userScripts)
            }
            for (mark, script) in scripts where !all.contains(where: { $0.source.hasPrefix(mark) }) {
                controller.addUserScript(script)
            }
        } else if all.contains(where: isDev) {
            let keep = all.nookOwned.filter { !isDev($0) }
            controller.resetUserScripts(to: keep)
        }
    }

    /// Capture on one view whatever Developer Mode says, for a debugger client: the scripts for its next documents
    /// and, on, the capture for the document it shows now, without bodies unless `bodies`. Its handler is the caller's
    /// to add first.
    static func setForced(_ on: Bool, bodies: Bool = false, in view: WKWebView) {
        setInstalled(on, bodies: bodies, in: view.configuration.userContentController)
        if on { view.evaluateJavaScript(bodies ? source : sourceWithoutBodies, completionHandler: nil) }
    }

    /// The end of the first line of the capture that reads no bodies.
    private static let withoutBodies = ", without bodies"
    static let source = capture(bodies: true)
    static let sourceWithoutBodies = capture(bodies: false)

    private static func capture(bodies: Bool) -> String { """
    \(marker)\(bodies ? "" : withoutBodies)
    (function () {
      if (window.__nookDevCaptureLoaded) return;
      window.__nookDevCaptureLoaded = true;
      const handler = () => window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(handlerName);
      if (!handler()) return;
      // Looked up at each post: a handler registered anew (a debugger attaching) leaves the old one dead.
      const post = (batch) => handler().postMessage(batch);
      const now = performance.now.bind(performance);
      const LIMIT = 65536, QUEUE_MAX = 1000, BATCH = 200, BODIES = \(bodies);
      let queue = [], timer = null, seq = 0, lost = 0, posted = -Infinity;

      function flush() {
        timer = null;
        posted = now();
        const batch = queue.splice(0, BATCH);
        if (lost) { batch.unshift({ k: 'd', n: lost }); lost = 0; }
        if (batch.length) { try { post(batch); } catch (_) {} }
        if (queue.length) timer = setTimeout(flush, 250);
      }
      function push(e) {
        if (queue.length >= QUEUE_MAX) { lost++; return; }
        queue.push(e);
        // The first event after a quiet spell goes on the next task, so a debugger client hears it at once (measured: 250
        // to 400 ms late before); one within 250 ms of a post waits until 250 ms after it, so posts stay that far apart
        // (measured: a fetch every 350 ms reached the client 254 ms late when each waited a whole 250 ms).
        if (timer === null) timer = setTimeout(flush, Math.max(0, 250 - (now() - posted)));
      }

      function fmt(v) {
        try {
          if (typeof v === 'string') return v;
          if (v === undefined) return 'undefined';
          if (typeof v === 'function') return 'ƒ ' + (v.name || 'anonymous') + '()';
          if (typeof v === 'symbol' || typeof v === 'bigint') return String(v);
          // WebKit's stack omits the message, unlike V8's.
          if (v instanceof Error) return String(v) + (v.stack ? '\\n' + v.stack : '');
          if (typeof Node !== 'undefined' && v instanceof Node) {
            if (v.nodeType !== 1) return v.nodeName;
            return '<' + v.tagName.toLowerCase() + (v.id ? '#' + v.id : '') +
              (typeof v.className === 'string' && v.className ? '.' + v.className.trim().split(/\\s+/).join('.') : '') + '>';
          }
          const seen = new WeakSet();
          const s = JSON.stringify(v, (k, x) => {
            if (typeof x === 'object' && x !== null) { if (seen.has(x)) return '[Circular]'; seen.add(x); }
            if (typeof x === 'bigint') return String(x);
            if (typeof x === 'function') return 'ƒ';
            return x;
          }, 2);
          return s === undefined ? String(v) : s;
        } catch (_) {
          try { return String(v); } catch (_) { return '[unprintable]'; }
        }
      }

      for (const level of ['log', 'info', 'warn', 'error', 'debug']) {
        const orig = console[level];
        console[level] = function (...args) {
          try { push({ k: 'c', level, msg: args.map(fmt).join(' ').slice(0, 4000) }); } catch (_) {}
          return orig.apply(this, args);
        };
      }

      addEventListener('error', (ev) => {
        try {
          const el = ev.target;
          if (el && el !== window && el.tagName) {
            push({ k: 'c', level: 'loadError', msg: el.tagName.toLowerCase() + ' ' + (el.currentSrc || el.src || el.href || '') });
          } else {
            push({ k: 'c', level: 'uncaught', msg: String(ev.message), at: ev.filename ? ev.filename + ':' + ev.lineno : undefined });
          }
        } catch (_) {}
      }, true);
      addEventListener('unhandledrejection', (ev) => {
        try { push({ k: 'c', level: 'unhandledRejection', msg: fmt(ev.reason).slice(0, 4000) }); } catch (_) {}
      });

      function absolute(u) { try { return new URL(String(u), location.href).href; } catch (_) { return String(u); } }
      function textual(ct) {
        ct = (ct || '').toLowerCase();
        if (ct.includes('event-stream') || ct.includes('ndjson')) return false;
        return ct.startsWith('text/') || ct.includes('json') || ct.includes('xml') ||
          ct.includes('javascript') || ct.includes('x-www-form-urlencoded');
      }
      function headersOf(h) { const o = {}; try { h.forEach((v, k) => { o[k] = v; }); } catch (_) {} return o; }
      function disguise(wrapper, orig) {
        try { Object.defineProperty(wrapper, 'toString', { value: orig.toString.bind(orig) }); } catch (_) {}
        return wrapper;
      }

      const origFetch = window.fetch;
      if (origFetch) {
        window.fetch = disguise(function (input, init) {
          const id = 'f' + (++seq);
          const t0 = now();
          try {
            const req = (typeof Request !== 'undefined' && input instanceof Request) ? input : null;
            const method = String((init && init.method) || (req && req.method) || 'GET').toUpperCase();
            const reqH = headersOf(new Headers((init && init.headers) || (req && req.headers) || undefined));
            const body = init && init.body;
            push({ k: 'n', id, phase: 'start', kind: 'fetch', method, url: absolute(req ? req.url : input), reqH,
                   reqB: BODIES && typeof body === 'string' ? body.slice(0, LIMIT) : undefined });
          } catch (_) {}
          const p = origFetch.apply(this, arguments);
          p.then((res) => {
            try {
              const ct = res.headers.get('content-type');
              const len = Number(res.headers.get('content-length') || 0);
              push({ k: 'n', id, phase: 'end', status: res.status, dur: now() - t0, resH: headersOf(res.headers), size: len || undefined });
              if (BODIES && textual(ct) && len <= LIMIT) {
                res.clone().text().then((t) => push({ k: 'n', id, phase: 'body', resB: t.slice(0, LIMIT) }), () => {});
              }
            } catch (_) {}
          }, (err) => {
            try { push({ k: 'n', id, phase: 'fail', dur: now() - t0, err: String(err) }); } catch (_) {}
          });
          return p;
        }, origFetch);
      }

      const XHR = window.XMLHttpRequest && XMLHttpRequest.prototype;
      if (XHR) {
        const info = new WeakMap();
        const open = XHR.open, send = XHR.send, setHeader = XHR.setRequestHeader;
        XHR.open = disguise(function (method, url) {
          try { info.set(this, { id: 'x' + (++seq), method: String(method).toUpperCase(), url: absolute(url), reqH: {} }); } catch (_) {}
          return open.apply(this, arguments);
        }, open);
        XHR.setRequestHeader = disguise(function (name, value) {
          try { const d = info.get(this); if (d) d.reqH[String(name).toLowerCase()] = String(value); } catch (_) {}
          return setHeader.apply(this, arguments);
        }, setHeader);
        XHR.send = disguise(function (body) {
          const d = info.get(this);
          if (d) {
            try {
              const t0 = now();
              push({ k: 'n', id: d.id, phase: 'start', kind: 'xhr', method: d.method, url: d.url, reqH: d.reqH,
                     reqB: BODIES && typeof body === 'string' ? body.slice(0, LIMIT) : undefined });
              this.addEventListener('loadend', () => {
                try {
                  if (this.status === 0) { push({ k: 'n', id: d.id, phase: 'fail', dur: now() - t0, err: 'Network error' }); return; }
                  const resH = {};
                  for (const line of this.getAllResponseHeaders().trim().split(/[\\r\\n]+/)) {
                    const i = line.indexOf(':');
                    if (i > 0) resH[line.slice(0, i).trim().toLowerCase()] = line.slice(i + 1).trim();
                  }
                  const text = BODIES && (this.responseType === '' || this.responseType === 'text') && textual(resH['content-type'])
                    ? this.responseText.slice(0, LIMIT) : undefined;
                  push({ k: 'n', id: d.id, phase: 'end', status: this.status, dur: now() - t0, resH });
                  if (text !== undefined) push({ k: 'n', id: d.id, phase: 'body', resB: text });
                } catch (_) {}
              });
            } catch (_) {}
          }
          return send.apply(this, arguments);
        }, send);
      }

      try {
        new PerformanceObserver((list) => {
          for (const e of list.getEntries()) {
            if (e.initiatorType === 'fetch' || e.initiatorType === 'xmlhttprequest') continue;
            push({ k: 'n', id: 'r' + (++seq), phase: 'res', kind: e.initiatorType || 'other', url: e.name,
                   dur: e.duration, size: e.transferSize || e.decodedBodySize || undefined,
                   status: e.responseStatus || undefined });
          }
        }).observe({ type: 'resource', buffered: true });
      } catch (_) {}

      if (window !== window.top) return;
      function label(el) {
        if (!el || el.nodeType !== 1) return '';
        let s = el.tagName.toLowerCase();
        if (el.id) return s + '#' + el.id;
        if (typeof el.className === 'string' && el.className.trim()) s += '.' + el.className.trim().split(/\\s+/).slice(0, 2).join('.');
        return s;
      }
      function path(el) {
        const parts = [];
        for (let n = el; n && n.nodeType === 1 && n !== document.documentElement; n = n.parentElement) {
          if (n.id) { parts.unshift('#' + CSS.escape(n.id)); break; }
          const same = n.parentElement ? Array.from(n.parentElement.children).filter(c => c.tagName === n.tagName) : [];
          parts.unshift(n.tagName.toLowerCase() + (same.length > 1 ? ':nth-of-type(' + (same.indexOf(n) + 1) + ')' : ''));
        }
        return parts.join(' > ');
      }
      function observe(type, opts, fn) {
        try { new PerformanceObserver((l) => { for (const e of l.getEntries()) { try { fn(e); } catch (_) {} } }).observe(Object.assign({ type, buffered: true }, opts)); } catch (_) {}
      }
      observe('event', { durationThreshold: 16 }, (e) => {
        if (!e.interactionId) return;
        push({ k: 'p', t: 'event', id: e.interactionId, name: e.name, start: e.startTime, dur: e.duration,
               ps: e.processingStart, pe: e.processingEnd, target: label(e.target), path: e.target ? path(e.target) : '' });
      });
      observe('largest-contentful-paint', {}, (e) => {
        push({ k: 'p', t: 'lcp', time: e.renderTime || e.loadTime || e.startTime, size: e.size,
               target: label(e.element), path: e.element ? path(e.element) : '', url: e.url || '' });
      });
      observe('paint', {}, (e) => { if (e.name === 'first-contentful-paint') push({ k: 'p', t: 'fcp', time: e.startTime }); });
      function nav() {
        const n = performance.getEntriesByType('navigation')[0];
        if (n) push({ k: 'p', t: 'nav', ttfb: n.responseStart, dcl: n.domContentLoadedEventEnd, load: n.loadEventEnd });
      }
      if (document.readyState === 'complete') setTimeout(nav, 0);
      else addEventListener('load', () => setTimeout(nav, 0), { once: true });
    })();
    """ }
}
