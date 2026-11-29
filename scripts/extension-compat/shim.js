// Nook extension compatibility shim: runs first in every context of a store-built extension.
// Edit scripts/extension-compat/shim.js and run scripts/build-extension-compat.mjs; the copy under Nook/ is generated.
(function () {
  'use strict';
  var g = globalThis;
  // Only where the extension's own code runs: its pages, its worker, its isolated content scripts.
  if (g.__nookCompat || !(g.chrome && g.chrome.runtime && g.chrome.runtime.id)) return;
  // WebKit rebuilds a namespace object nothing refers to, without what was added to it. Each patched one is kept here.
  var keep = g.__nookCompat = [];
  var IDENTITY = '__NOOK_IDENTITY__';
  var inExtensionOrigin = !!g.location && /-extension:$/.test(g.location.protocol);
  // Nook's own native messaging application: the delegate answers it, and no host process carries the name.
  var BRIDGE = 'com.gstudios.nook.compat';
  // True when nativeMessaging is in the manifest only because Nook put it there for this channel.
  var OWNS_CHANNEL = '__NOOK_OWNS_CHANNEL__' === 'true';
  // True when Nook put this shim in the extension's background too.
  var BACKGROUND_SHIM = '__NOOK_BACKGROUND_SHIM__' === 'true';
  // Package paths of the scripts that hold nothing, which Nook lists when it patches the package.
  var EMPTY_SCRIPTS = (function (list) { try { return JSON.parse(list); } catch (e) { return []; } })('__NOOK_EMPTY_SCRIPTS__');

  function message(e) { return String((e && e.message) || e); }
  // A worker, or an MV2 background page.
  function inBackground(root) {
    if (g.clients && g.registration) return true;
    try { return root.extension.getBackgroundPage() === g.window; } catch (e) { return false; }
  }

  // Replaces event.addListener so each listener runs through `through(listener, arguments, live)`, where live() is
  // false once the listener was removed. Answers a function that calls the listeners with an event the shim reports
  // itself, as given to this layer, past `through`, and answers what each returned.
  function rewire(event, through) {
    if (!event || typeof event.addListener !== 'function') return;
    keep.push(event);
    var add = event.addListener, remove = event.removeListener, pairs = [];
    function index(f) { for (var i = 0; i < pairs.length; i++) if (pairs[i][0] === f) return i; return -1; }
    event.addListener = function (f) {
      if (typeof f !== 'function' || index(f) >= 0) return undefined;
      var live = function () { return index(f) >= 0; };
      var wrapped = function () { return through.call(this, f, Array.prototype.slice.call(arguments), live); };
      pairs.push([f, wrapped]);
      return add.apply(event, [wrapped].concat(Array.prototype.slice.call(arguments, 1)));
    };
    event.removeListener = function (f) { var i = index(f); return i < 0 ? undefined : remove.call(event, pairs.splice(i, 1)[0][1]); };
    event.hasListener = function (f) { return index(f) >= 0; };
    // The shim's own listeners are not the extension's.
    event.hasListeners = function () { return pairs.some(function (p) { return !p[0].nookLink; }); };
    return function (args) { return pairs.slice().map(function (p) { try { return p[0].apply(null, args); } catch (e) { console.error(e); } }); };
  }

  // An event nothing in WebKit ever fires. Listeners register and stay silent.
  function inertEvent() {
    var listeners = [];
    return {
      addListener: function (f) { if (listeners.indexOf(f) < 0) listeners.push(f); },
      removeListener: function (f) { listeners = listeners.filter(function (x) { return x !== f; }); },
      hasListener: function (f) { return listeners.indexOf(f) >= 0; },
      hasListeners: function () { return listeners.length > 0; }
    };
  }

  // Answers in the form the caller asked for: its trailing callback, or a promise.
  function answer(args, value) {
    var cb = args.length && typeof args[args.length - 1] === 'function' ? args[args.length - 1] : null;
    if (cb) { cb(value); return undefined; }
    return Promise.resolve(value);
  }

  // The same for a promise that settles later. A failure reaches a callback with runtime.lastError set, as in Chrome.
  // Only WebKit can set that, so the callback rides on a native message Nook answers with the failure.
  function settle(root, args, promise) {
    var cb = args.length && typeof args[args.length - 1] === 'function' ? args[args.length - 1] : null;
    if (!cb) return promise;
    promise.then(function (value) { cb(value); }, function (e) {
      if (!fail) return cb();
      try { fail(message(e), function () { cb(); }); } catch (x) { cb(); }
    });
    return undefined;
  }

  // ponytail: a stub's reply is guessed from its name (lists for getAll and query, false for has and is). Phase 2 replaces stubs with real APIs.
  function emptyReply(name) {
    if (/^(getAll|query|search|getRecent|getContexts)/.test(name)) return [];
    if (/^(has|is|contains)[A-Z]/.test(name)) return false;
    return undefined;
  }
  function stubFunction(name, reply) {
    return function () {
      return answer(arguments, typeof reply === 'function' ? reply.apply(null, arguments) : reply === undefined ? emptyReply(name) : reply);
    };
  }

  // Sets root.a.b when it is missing and the namespace above it exists.
  function add(root, path, make) {
    var parts = path.split('.'), o = root;
    for (var i = 0; i < parts.length - 1; i++) {
      o = o[parts[i]];
      if (!o) return;
      keep.push(o);
    }
    var leaf = parts[parts.length - 1];
    if (o[leaf] === undefined) o[leaf] = make();
  }

  // Replaces obj[name] so that a call WebKit rejects goes to `recover(args, error, original)`.
  function recoverable(obj, name, recover) {
    var original = obj && obj[name];
    if (typeof original !== 'function') return;
    keep.push(obj);
    var call = function (args) { return original.apply(obj, args); };
    obj[name] = function () {
      var args = Array.prototype.slice.call(arguments), out;
      try { out = call(args); } catch (e) { return recover(args, e, call); }
      return out && typeof out.then === 'function' ? out.then(null, function (e) { return recover(args, e, call); }) : out;
    };
  }

  // The channel to Nook. Requests are single native messages; events arrive on one port per context.
  var send = null, fail = null, connect = null, port = null, events = {}, announcing = false, background = false;
  function channel(root) {
    var runtime = root.runtime;
    if (!inExtensionOrigin || typeof runtime.sendNativeMessage !== 'function') return;
    keep.push(runtime);
    // WebKit may stop a background, and Nook then remembers what it listened for.
    background = inBackground(root);
    var sendNative = runtime.sendNativeMessage, connectNative = runtime.connectNative;
    send = function (request) { return sendNative.call(runtime, BRIDGE, request); };
    fail = function (text, callback) { sendNative.call(runtime, BRIDGE, { api: 'nook', method: 'fail', args: [text] }, callback); };
    connect = function () { return connectNative.call(runtime, BRIDGE); };
  }
  function native(api, method, args) {
    if (!send) return Promise.reject(new Error(api + '.' + method + ' is not available'));
    return Promise.resolve().then(function () { return send({ api: api, method: method, args: args || [] }); }).then(function (reply) {
      if (reply && reply.error !== undefined) throw new Error(reply.error);
      // "No value" crosses the channel as null; Chrome's functions resolve with undefined.
      return reply && reply.result !== null ? reply.result : undefined;
    });
  }
  // A function Nook implements. A trailing callback stays here; the other arguments go over the channel.
  function nativeFunction(root, api, method) {
    return function () {
      var args = Array.prototype.slice.call(arguments);
      if (args.length && typeof args[args.length - 1] === 'function') args.pop();
      return settle(root, arguments, native(api, method, args));
    };
  }
  // An event Nook fires. The port opens with the first listener and tells Nook what this context listens for.
  function nativeEvent(name) {
    if (events[name]) return events[name].event;
    var listeners = [];
    events[name] = {
      listening: function () { return listeners.length > 0; },
      fire: function (args) { listeners.slice().forEach(function (f) { try { f.apply(null, args); } catch (e) { console.error(e); } }); },
      event: {
        addListener: function (f) { if (listeners.indexOf(f) < 0) listeners.push(f); announce(); },
        removeListener: function (f) { listeners = listeners.filter(function (x) { return x !== f; }); announce(); },
        hasListener: function (f) { return listeners.indexOf(f) >= 0; },
        hasListeners: function () { return listeners.length > 0; }
      }
    };
    return events[name].event;
  }
  function announce() {
    if (announcing || !connect) return;
    announcing = true;
    // One message for every listener added in this turn: a background script registers them all at once.
    Promise.resolve().then(function () {
      announcing = false;
      try {
        if (!port) {
          port = connect();
          port.onMessage.addListener(function (m) { var e = m && events[m.event]; if (e) e.fire(m.args || []); });
          port.onDisconnect.addListener(function () { port = null; });
        }
        port.postMessage({ subscribe: Object.keys(events).filter(function (n) { return events[n].listening(); }), lazy: background });
      } catch (e) {}
    });
  }

  // Nook put nativeMessaging in the manifest for the channel. The extension is answered as its own manifest reads.
  function ownChannel(root) {
    var permissions = root.permissions, NAME = 'nativeMessaging';
    if (!OWNS_CHANNEL || !send || !permissions) return;
    // runtime.sendNativeMessage and connectNative stay visible: WebKit lets nothing replace a member of `runtime`
    // (measured). Nook refuses every host but its own for such an extension.
    keep.push(permissions);
    var original = { getAll: permissions.getAll, contains: permissions.contains, request: permissions.request, remove: permissions.remove };
    function asks(query) { return !!query && Array.isArray(query.permissions) && query.permissions.indexOf(NAME) >= 0; }
    // The query without the name, or null when nothing else is in it.
    function rest(query) {
      var others = query.permissions.filter(function (p) { return p !== NAME; });
      return others.length || (query.origins && query.origins.length) ? Object.assign({}, query, { permissions: others }) : null;
    }
    permissions.getAll = function () {
      return settle(root, arguments, Promise.all([original.getAll.call(permissions), native('nook', 'nativeMessagingGranted')]).then(function (found) {
        var all = Object.assign({}, found[0]);
        all.permissions = (all.permissions || []).filter(function (p) { return p !== NAME || found[1]; });
        return all;
      }));
    };
    // Each of the three asks Nook about nativeMessaging and WebKit about whatever else the query holds.
    [['contains', 'nativeMessagingGranted'], ['request', 'requestNativeMessaging'], ['remove', 'removeNativeMessaging']].forEach(function (pair) {
      permissions[pair[0]] = function (query) {
        if (!asks(query)) return original[pair[0]].apply(permissions, arguments);
        return settle(root, arguments, native('nook', pair[1]).then(function (yes) {
          var others = rest(query);
          return yes && others ? original[pair[0]].call(permissions, others) : !!yes;
        }));
      };
    });
  }

  // A store build asks which browser it is in. Under Nook's Safari user agent it takes paths its package was never tested on.
  function identity() {
    var chrome = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/__CHROME_MAJOR__.0.0.0 Safari/537.36';
    var ua = {
      chrome: chrome,
      edge: chrome + ' Edg/__CHROME_MAJOR__.0.0.0',
      firefox: 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:__FIREFOX_MAJOR__.0) Gecko/20100101 Firefox/__FIREFOX_MAJOR__.0'
    }[IDENTITY];
    if (!ua) return;
    var proto = Object.getPrototypeOf(g.navigator);
    function define(name, value) { Object.defineProperty(proto, name, { get: function () { return value; }, configurable: true, enumerable: true }); }
    define('userAgent', ua);
    define('appVersion', ua.slice(8));
    define('vendor', IDENTITY === 'firefox' ? '' : 'Google Inc.');
    if (IDENTITY !== 'firefox' && !('userAgentData' in g.navigator)) {
      var brands = [{ brand: 'Chromium', version: '__CHROME_MAJOR__' }, { brand: IDENTITY === 'edge' ? 'Microsoft Edge' : 'Google Chrome', version: '__CHROME_MAJOR__' }];
      var data = { brands: brands, mobile: false, platform: 'macOS' };
      define('userAgentData', Object.assign({
        getHighEntropyValues: function () { return Promise.resolve(Object.assign({ architecture: 'arm', bitness: '64', platformVersion: '15.0.0', uaFullVersion: '__CHROME_MAJOR__.0.0.0', fullVersionList: brands }, data)); },
        toJSON: function () { return data; }
      }, data));
    }
  }

  function globals() {
    if (typeof g.requestIdleCallback === 'function') return;
    g.requestIdleCallback = function (callback) {
      return setTimeout(function () { callback({ didTimeout: false, timeRemaining: function () { return 10; } }); }, 1);
    };
    g.cancelIdleCallback = function (id) { clearTimeout(id); };
  }

  // WebKit runs the waiting microtasks when an imported script returns, and Chrome does not. A worker that counts on
  // Chrome's order around the import of an empty file (Tampermonkey's startup test) keeps it: nothing is imported.
  function imports() {
    var original = g.importScripts;
    if (!inExtensionOrigin || typeof original !== 'function' || !Array.isArray(EMPTY_SCRIPTS) || !EMPTY_SCRIPTS.length) return;
    g.importScripts = function () {
      var rest = Array.prototype.filter.call(arguments, function (url) {
        try {
          // `origin` is of no use here: a URL of a scheme the parser does not know has none.
          var u = new URL(url, g.location.href), own = u.protocol === g.location.protocol && u.host === g.location.host;
          return !own || EMPTY_SCRIPTS.indexOf(decodeURIComponent(u.pathname).slice(1)) < 0;
        } catch (e) { return true; }
      });
      return rest.length ? original.apply(g, rest) : undefined;
    };
  }

  // Chrome holds a content script's message until the worker has started. WebKit answers it at once with nothing while
  // the worker has no listener yet, as on its first run after an install or an update. So a content script's first
  // message waits until the worker's shim answers a question no listener of the extension's ever sees.
  var PING = '__nookCompatPing', gated = false;
  function startup(root) {
    var runtime = root.runtime;
    if (gated || !runtime.onMessage || typeof runtime.onMessage.addListener !== 'function') return;
    gated = true;
    keep.push(runtime);
    function asks(m) { return !!m && typeof m === 'object' && m[PING] === 1; }
    if (inExtensionOrigin) {
      if (inBackground(root)) runtime.onMessage.addListener(function (m, sender, reply) { if (asks(m)) reply(true); });
      rewire(runtime.onMessage, function (f, args) { return asks(args[0]) ? undefined : f.apply(this, args); });
      return;
    }
    // Without the shim in the background nobody would answer, and the extension's own listeners would be asked.
    var sendMessage = runtime.sendMessage, up = false, waiting = null;
    if (!BACKGROUND_SHIM || typeof sendMessage !== 'function') return;
    function started() {
      if (waiting) return waiting;
      // By the clock: a hidden page's timers run late.
      var question = {}, pause = 25, began = Date.now();
      question[PING] = 1;
      return waiting = new Promise(function (done) {
        function go() { up = true; done(); }
        (function ask() {
          var asked;
          try { asked = sendMessage.call(runtime, question); } catch (e) { return go(); }
          Promise.resolve(asked).then(function (yes) {
            // ponytail: gives up after about 4 s, and a worker slower than that is messaged as it was before.
            if (yes === true || Date.now() - began >= 4000) return go();
            setTimeout(ask, pause);
            pause = Math.min(pause * 2, 400);
          }, go);
        })();
      });
    }
    runtime.sendMessage = function () {
      if (up) return sendMessage.apply(runtime, arguments);
      var args = arguments, sent = started().then(function () { return sendMessage.apply(runtime, args); });
      return typeof args[args.length - 1] === 'function' ? undefined : sent;
    };
  }

  // WebKit fires runtime.onInstalled with reason "install" for every load after its controller's first five seconds: an
  // extension enabled again, or the extensions of a set that wakes when a window of its profile opens (measured).
  // Such an event waits until Nook says what the load was. For an install it reaches the extension's listeners; for an
  // update to the same version it is the update Chrome reports, from the version that ran before; for a set that started
  // it is onStartup, which WebKit then never fires; for an enable it is nothing, as in Chrome. Without an answer it goes as
  // WebKit gave it. Any other reason is a version change WebKit saw, and goes at once. Remove when WebKit tells an enable
  // and a start from an install.
  var LOAD_WAIT = 10000, loadKind = null, installEvents = [];
  function askLoad() {
    if (!loadKind) loadKind = new Promise(function (done) {
      native('nook', 'load').then(done, function () { done(null); });
      setTimeout(function () { done(null); }, LOAD_WAIT);
    });
    return loadKind;
  }
  function installed(root) {
    var runtime = root.runtime, event = runtime.onInstalled;
    if (!send || !event || typeof event.addListener !== 'function' || installEvents.indexOf(event) >= 0) return;
    installEvents.push(event);
    // 'deliver', 'start', 'drop', or the details of the update to deliver instead.
    function verdict(details) {
      if (!details || details.reason !== 'install') return Promise.resolve('deliver');
      return askLoad().then(function (load) {
        var kind = load && load.kind;
        if (kind === 'launch') return 'start';
        if (kind === 'enable') return 'drop';
        if (kind !== 'update') return 'deliver';
        var from = load.previousVersion;
        if (typeof from !== 'string') try { from = runtime.getManifest().version; } catch (e) { from = undefined; }
        return Object.assign({}, details, { reason: 'update', previousVersion: from });
      });
    }
    var started = rewire(runtime.onStartup, function (f, args) { return f.apply(this, args); });
    // The shim's own listener, so that the event reaches this realm when the extension listens for onStartup alone.
    event.addListener(function (details) { verdict(details).then(function (v) { if (v === 'start' && started) started([]); }); });
    rewire(event, function (f, args, live) {
      var self = this;
      if (!args[0] || args[0].reason !== 'install') return f.apply(self, args);
      verdict(args[0]).then(function (v) {
        if (!live() || v === 'start' || v === 'drop') return;
        f.apply(self, v === 'deliver' ? args : [v].concat(args.slice(1)));
      });
    });
  }

  // A page listed in externally_connectable messages the extension through Nook's bridge content script, so WebKit
  // delivers it on runtime.onMessage. Chrome delivers it on onMessageExternal, where Claude 1.0.109 listens (measured:
  // claude.ai's ping reached runtime.onMessage, nothing answered it, and the page got undefined). The bridge wraps what
  // the page sent. Any content script of the extension can send that shape, and many forward what a page posts, so it
  // is a page's message only from an address the bridge runs on: a context hands it to its own onMessageExternal
  // listeners, with a web page's sender, and a context with none gives its onMessage listeners the message as the bridge
  // stamped it before. From any other address it is the content script's own message, delivered as sent.
  var EXTERNAL = '__nookExternalMessage', BRIDGE_SCRIPT = 'nook_bridge.js', outside = [], inside = [], routed = null, listedAt = [];
  // The sender's own address, not its tab's: the bridge runs in every frame of a listed page.
  function wrapped(m, sender) {
    var url = sender && sender.url;
    return !!m && typeof m === 'object' && m[EXTERNAL] === 1 && typeof url === 'string' &&
      listedAt.some(function (pattern) { return matchesPattern(pattern, url); });
  }
  // Chrome's match pattern: scheme, host with an optional leading `*.`, an optional port, then path and query as a glob.
  // A pattern it cannot read matches nothing.
  var MATCH = /^(\*|https?|wss?|ftp|file):\/\/(\*|(?:\*\.)?[a-z0-9-]+(?:\.[a-z0-9-]+)*|\[[0-9a-f:.]+\])?(?::(\*|\d+))?(\/.*)$/i;
  var DEFAULT_PORT = { 'http:': '80', 'https:': '443', 'ws:': '80', 'wss:': '443', 'ftp:': '21' };
  function matchesPattern(pattern, href) {
    var u, p = MATCH.exec(String(pattern));
    try { u = new URL(href); } catch (e) { return false; }
    if (pattern === '<all_urls>') return /^(https?|wss?|ftp|file):$/.test(u.protocol);
    if (!p) return false;
    var scheme = p[1].toLowerCase(), host = (p[2] || '').toLowerCase(), wild = host.indexOf('*.') === 0;
    if (scheme === '*' ? !/^https?:$/.test(u.protocol) : u.protocol !== scheme + ':') return false;
    // Only a file address has no host.
    if (!host !== (scheme === 'file')) return false;
    var base = wild ? host.slice(2) : host;
    if (host && host !== '*' && u.hostname !== base && !(wild && u.hostname.slice(-base.length - 1) === '.' + base)) return false;
    if (p[3] !== undefined && p[3] !== '*' && p[3] !== (u.port || DEFAULT_PORT[u.protocol])) return false;
    var glob = p[4].split('*').map(function (part) { return part.replace(/[\\^$.+?()[\]{}|]/g, '\\$&'); }).join('.*');
    return new RegExp('^' + glob + '$').test(u.pathname + u.search);
  }
  function heard() { return outside.some(function (o) { return o.event.hasListeners(); }); }
  // Chrome's sender for a web page: no extension id, and the page's origin.
  function pageSender(s) {
    var out = {};
    ['tab', 'frameId', 'documentId', 'url', 'origin'].forEach(function (k) { if (s && s[k] !== undefined) out[k] = s[k]; });
    if (out.origin === undefined && typeof out.url === 'string') { try { out.origin = new URL(out.url).origin; } catch (e) {} }
    return out;
  }
  // The shim's onMessage listener for the page's message. It is there only while the context has an onMessageExternal
  // listener: a page of the extension that listens for nothing keeps WebKit's refusal of a message nobody hears.
  function route(m, sender, reply) {
    if (!wrapped(m, sender) || !heard()) return undefined;
    var answered = false, open = false, from = pageSender(sender);
    function respond(value) { if (answered) return; answered = true; try { reply(value); } catch (e) {} }
    outside.forEach(function (o) {
      o.fire([m.message, from, respond]).forEach(function (kept) {
        if (kept === true) open = true;
        else if (kept && typeof kept.then === 'function') {
          open = true;
          Promise.resolve(kept).then(respond, function (e) { console.error(e); respond(); });
        }
      });
    });
    // With no answer kept open WebKit answers undefined, once every context of the extension has had the message.
    return open || undefined;
  }
  route.nookLink = true;
  function follow() {
    var wants = heard();
    if (!routed || routed.on === wants) return;
    routed.on = wants;
    (wants ? routed.add : routed.remove).call(routed.event, route);
  }
  function external(root) {
    var runtime = root.runtime, onMessage = runtime.onMessage, onExternal = runtime.onMessageExternal;
    if (!inExtensionOrigin || !onMessage || typeof onMessage.addListener !== 'function') return;
    // Read before anything changes: a part that stops halfway would leave the wrapper to the extension's listeners.
    var manifest = runtime.getManifest(), version = manifest.version || null;
    var bridges = (manifest.content_scripts || []).filter(function (c) { return !!c && Array.isArray(c.js) && c.js.indexOf(BRIDGE_SCRIPT) >= 0; });
    // Without the bridge no page messages the extension this way.
    if (!bridges.length) return;
    // The addresses Nook put the bridge on, which it chose from externally_connectable.
    listedAt = bridges.reduce(function (all, c) { return all.concat(Array.isArray(c.matches) ? c.matches : []); }, []);
    keep.push(runtime);
    // Both names of the namespace may share an event: each event is rewired once.
    if (onExternal && outside.every(function (o) { return o.event !== onExternal; })) {
      var fire = rewire(onExternal, function (f, args) { return f.apply(this, args); });
      if (fire) {
        outside.push({ event: onExternal, fire: fire });
        ['addListener', 'removeListener'].forEach(function (name) {
          var change = onExternal[name];
          onExternal[name] = function () { var out = change.apply(onExternal, arguments); follow(); return out; };
        });
      }
    }
    if (inside.indexOf(onMessage) >= 0) return;
    inside.push(onMessage);
    // One route per context, added below the layer the extension's listeners get next: WebKit calls a listener under
    // either name of the namespace for each message.
    if (!routed) routed = { event: onMessage, add: onMessage.addListener, remove: onMessage.removeListener, on: false };
    rewire(onMessage, function (f, args) {
      var m = args[0];
      if (!wrapped(m, args[1])) return f.apply(this, args);
      if (heard()) return undefined;
      m = m.message;
      // A sender the page supplied must not win: it could pose as one of the extension's own contexts.
      if (m && typeof m === 'object') {
        m = Object.assign({}, m, { sender: 'page' });
        if (version && typeof m.version === 'undefined') m.version = version;
      }
      return f.apply(this, [m].concat(args.slice(1)));
    });
    follow();
  }

  // A content script for extension pages, under either scheme WebKit's patterns take for them: Chrome refuses both, and
  // in Nook such a script runs in another extension's page with that extension's API, a frame host's page included.
  // Refused here in Chrome's words (read from Chrome for Testing 157, which names
  // excludeMatches exclude_matches), before WebKit sees it.
  var EXTENSION_PAGES = /^(chrome|webkit)-extension:/i;
  function refusedScheme(scripts) {
    if (!Array.isArray(scripts)) return null;
    for (var i = 0; i < scripts.length; i++) {
      var script = scripts[i] || {};
      var lists = [['matches', script.matches], ['exclude_matches', script.excludeMatches]];
      for (var j = 0; j < lists.length; j++) {
        var list = Array.isArray(lists[j][1]) ? lists[j][1] : [];
        for (var k = 0; k < list.length; k++) {
          if (EXTENSION_PAGES.test(String(list[k]))) {
            return "Script with ID '" + script.id + "' has invalid value for " + lists[j][0] + '[' + k + ']: Invalid scheme.';
          }
        }
      }
    }
    return null;
  }
  function extensionPages(root) {
    [[root.scripting, ['registerContentScripts', 'updateContentScripts']], [root.userScripts, ['register', 'update']]].forEach(function (pair) {
      var api = pair[0];
      if (!api) return;
      pair[1].forEach(function (name) {
        var call = api[name];
        if (typeof call !== 'function' || call.nookExtensionPages) return;
        var guarded = function (scripts) {
          var refused = refusedScheme(scripts);
          return refused ? settle(root, arguments, Promise.reject(new Error(refused))) : call.apply(this, arguments);
        };
        guarded.nookExtensionPages = true;
        keep.push(api);
        api[name] = guarded;
      });
    });
    // Nook never grants such a pattern: it is refused as Chrome refuses it (read in Chrome for Testing 157).
    var permissions = root.permissions;
    ['contains', 'request', 'remove'].forEach(function (name) {
      var call = permissions && permissions[name];
      if (typeof call !== 'function' || call.nookExtensionPages) return;
      var guarded = function (query) {
        var origins = query && Array.isArray(query.origins) ? query.origins : [];
        for (var i = 0; i < origins.length; i++) {
          if (EXTENSION_PAGES.test(String(origins[i]))) {
            return settle(root, arguments, Promise.reject(new Error('Invalid value for origin pattern ' + origins[i] + ': Invalid scheme.')));
          }
        }
        return call.apply(this, arguments);
      };
      guarded.nookExtensionPages = true;
      keep.push(permissions);
      permissions[name] = guarded;
    });
  }

  // WebKit's address patterns have no port and match every port of a host. Chrome's may name one.
  var PORT = /^([a-z*][a-z0-9+.*-]*:\/\/[^\/:\[]+):(\d+|\*)(?=\/|$)/i;
  function portless(value) {
    if (Array.isArray(value)) return value.map(portless);
    return typeof value === 'string' ? value.replace(PORT, '$1') : value;
  }
  function badPattern(e) { return /not a valid pattern|invalid match pattern/.test(message(e)); }

  // Calls WebKit throws on and Chrome and Firefox answer.
  function answers(root) {
    // A permission name WebKit does not know is a permission the extension does not have.
    ['contains', 'request', 'remove'].forEach(function (name) {
      recoverable(root.permissions, name, function (args, e) {
        var origins = args[0] && args[0].origins;
        if (badPattern(e) && String(portless(origins)) !== String(origins)) {
          return root.permissions[name].apply(root.permissions, [Object.assign({}, args[0], { origins: portless(origins) })].concat(args.slice(1)));
        }
        if (!/is not a valid permission/.test(message(e))) throw e;
        return answer(args, false);
      });
    });
    // A tab search by address keeps to the port that was asked for.
    recoverable(root.tabs, 'query', function (args, e, call) {
      var query = args[0], url = query && query.url, bare = portless(url);
      if (!badPattern(e) || String(bare) === String(url)) throw e;
      var asked = [].concat(url).map(function (p) { return (PORT.exec(p) || [])[2] || '*'; });
      function kept(tabs) {
        if (!Array.isArray(tabs) || asked.indexOf('*') >= 0) return tabs;
        return tabs.filter(function (t) {
          try { var u = new URL(t.url); return asked.indexOf(u.port || (u.protocol === 'https:' ? '443' : '80')) >= 0; } catch (x) { return true; }
        });
      }
      var rest = args.slice(1), cb = typeof rest[rest.length - 1] === 'function' ? rest.pop() : null;
      var next = [Object.assign({}, query, { url: bare })];
      return cb ? call(next.concat([function (tabs) { cb(kept(tabs)); }])) : call(next).then(kept);
    });
    // ponytail: a content script registered for one port runs on the host's other ports too. WebKit has no narrower pattern.
    ['registerContentScripts', 'updateContentScripts'].forEach(function (name) {
      recoverable(root.scripting, name, function (args, e, call) {
        if (!badPattern(e) || !Array.isArray(args[0])) throw e;
        var scripts = args[0].map(function (s) {
          if (!s || typeof s !== 'object') return s;
          var out = Object.assign({}, s);
          if (s.matches) out.matches = portless(s.matches);
          if (s.excludeMatches) out.excludeMatches = portless(s.excludeMatches);
          return out;
        });
        if (JSON.stringify(scripts) === JSON.stringify(args[0])) throw e;
        return call([scripts].concat(args.slice(1)));
      });
    });
    // An unknown or empty message name gives the empty string.
    recoverable(root.i18n, 'getMessage', function () { return ''; });
    // WebKit wants a plain object here; a class instance or an object from another realm is refused.
    ['local', 'sync', 'session'].forEach(function (area) {
      var storage = root.storage && root.storage[area];
      if (storage) keep.push(root.storage);
      recoverable(storage, 'set', function (args, e, call) {
        if (!/object is expected/.test(message(e)) || !args[0] || typeof args[0] !== 'object') throw e;
        return call([JSON.parse(JSON.stringify(args[0]))].concat(args.slice(1)));
      });
    });
    // A filter with a pattern WebKit cannot parse (ws://) keeps its other patterns.
    ['onBeforeRequest', 'onBeforeSendHeaders', 'onSendHeaders', 'onHeadersReceived', 'onAuthRequired', 'onResponseStarted',
     'onBeforeRedirect', 'onCompleted', 'onErrorOccurred'].forEach(function (name) {
      var event = root.webRequest && root.webRequest[name];
      if (event) keep.push(root.webRequest);
      recoverable(event, 'addListener', function (args, e, call) {
        for (var tries = 0; tries < 20; tries++) {
          var bad = /'([^']+)' is an invalid match pattern/.exec(message(e)), filter = args[1];
          if (!bad || !filter || !Array.isArray(filter.urls)) throw e;
          var urls = filter.urls.filter(function (u) { return u !== bad[1]; });
          if (urls.length === filter.urls.length) throw e;
          // Nothing left this listener could match.
          if (!urls.length) return undefined;
          args = args.slice();
          args[1] = Object.assign({}, filter, { urls: urls });
          try { return call(args); } catch (next) { e = next; }
        }
        return undefined;
      });
    });
    ruleBatches(root.declarativeNetRequest);
    // Chrome still takes the MV2 names for the toolbar button's menu. WebKit knows one name per manifest version.
    [root.contextMenus, root.menus !== root.contextMenus ? root.menus : null].forEach(function (menus) {
      ['create', 'update'].forEach(function (name, at) {
        recoverable(menus, name, function (args, e, call) {
          for (var tries = 0; tries < 8; tries++) {
            var bad = /'([^']+)' is not a valid context/.exec(message(e)), props = args[at];
            if (!bad || !props || !Array.isArray(props.contexts)) throw e;
            var contexts = props.contexts.filter(function (c) { return c !== bad[1]; });
            if (/^(browser|page)_action$/.test(bad[1]) && contexts.indexOf('action') < 0) contexts.push('action');
            // No context left that WebKit can show the item in.
            if (!contexts.length) return props.id;
            args = args.slice();
            args[at] = Object.assign({}, props, { contexts: contexts });
            try { return call(args); } catch (next) { e = next; }
          }
          throw e;
        });
      });
    });
  }

  // WebKit rejects a whole batch when one rule uses something it lacks. The rest of the batch still goes in.
  function ruleBatches(dnr) {
    if (!dnr) return;
    keep.push(dnr);
    var SINGLE_DROPS = 40;
    ['updateSessionRules', 'updateDynamicRules'].forEach(function (name) {
      var original = dnr[name];
      if (typeof original !== 'function') return;
      dnr[name] = function (options, callback) {
        if (!options || !Array.isArray(options.addRules) || !options.addRules.length) return original.apply(dnr, arguments);
        var rules = options.addRules.slice(), dropped = 0, trimmed = [];
        function attempt(n) {
          var out;
          try { out = Promise.resolve(original.call(dnr, Object.assign({}, options, { addRules: rules }))); } catch (e) { out = Promise.reject(e); }
          return out.catch(function (e) {
            var at = /rule at index (\d+)/.exec(message(e));
            if (!at || !rules.length) throw e;
            var before = rules.length, header = /The header `([^`]+)` is not recognized/.exec(message(e));
            var kept = header && n < SINGLE_DROPS ? withoutHeader(rules[+at[1]], header[1]) : null;
            // ponytail: one call per bad rule, capped. Past the cap the two kinds WebKit rejects most go at once, then the batch. Checking rules before the call would be exact.
            if (kept) { rules[+at[1]] = kept; trimmed.push({ id: kept.id, header: header[1] }); }
            else if (n < SINGLE_DROPS) rules.splice(+at[1], 1);
            else if (n === SINGLE_DROPS) rules = rules.filter(function (r) { return !(r.condition && r.condition.regexFilter) && !(r.action && r.action.type === 'modifyHeaders'); });
            else rules = [];
            dropped += before - rules.length;
            return attempt(n + 1);
          });
        }
        var done = attempt(0).then(function (value) {
          // A header taken out of a rule that was dropped later is told as the rule.
          var named = trimmed.filter(function (t) { return rules.some(function (r) { return r && r.id === t.id; }); })
            .map(function (t) { return t.header; }).filter(function (h, i, all) { return all.indexOf(h) === i; });
          var told = [];
          if (dropped) told.push(dropped + ' rules left out, WebKit does not support them');
          if (named.length) told.push('headers left out of the rules kept, WebKit does not know them: ' + named.join(', '));
          if (told.length) console.warn('[Nook] declarativeNetRequest.' + name + ': ' + told.join('; '));
          return value;
        });
        if (typeof callback !== 'function') return done;
        done.then(function () { callback(); }, function () { callback(); });
        return undefined;
      };
    });
  }
  // WebKit knows few header names and refuses a rule that names another (measured: Claude 1.0.109's
  // anthropic-client-platform, beside a User-Agent WebKit takes). The rule without that header, or null when no header
  // would be left, or when the rule never named it.
  function withoutHeader(rule, name) {
    var action = rule && rule.action, out = Object.assign({}, action), removed = false;
    ['requestHeaders', 'responseHeaders'].forEach(function (key) {
      if (!action || !Array.isArray(action[key])) return;
      var left = action[key].filter(function (h) { return !(h && String(h.header).toLowerCase() === name.toLowerCase()); });
      removed = removed || left.length < action[key].length;
      if (left.length) out[key] = left; else delete out[key];
    });
    return removed && (out.requestHeaders || out.responseHeaders) ? Object.assign({}, rule, { action: out }) : null;
  }

  // WebKit's alarms.create answers nothing. Chrome's answers a promise, which Claude 1.0.109's worker calls .catch on
  // while it starts: it died there. A callback is called here, once WebKit has made the alarm. WebKit's refusal of a bad
  // alarm is thrown: it becomes the promise's rejection, or runtime.lastError for the callback.
  function alarms(root) {
    var a = root.alarms, create = a && a.create;
    if (typeof create !== 'function') return;
    keep.push(a);
    a.create = function () {
      var args = Array.prototype.slice.call(arguments), cb = typeof args[args.length - 1] === 'function' ? args.pop() : null;
      return settle(root, cb ? [cb] : [], new Promise(function (done) { done(create.apply(a, args)); }));
    };
  }

  // Namespaces Nook implements natively, each for an extension whose manifest asks for it. Nook checks the same thing.
  function bridged(root, T) {
    if (!send) return;
    var declared = root.runtime.getManifest().permissions || [];
    Object.keys(T.bridged).forEach(function (name) {
      var def = T.bridged[name];
      if (declared.indexOf(def.permission) < 0) return;
      add(root, name, function () {
        var o = {};
        def.functions.forEach(function (f) { o[f] = nativeFunction(root, name, f); });
        def.events.forEach(function (e) { o[e] = nativeEvent(name + '.' + e); });
        Object.keys(def.enums).forEach(function (e) { o[e] = def.enums[e]; });
        return o;
      });
    });
    // Nook hosts the offscreen document and each side panel as a tab in no window.
    var offscreen = !!(root.offscreen && T.bridged.offscreen);
    var panels = !!(root.sidePanel && T.bridged.sidePanel && declared.indexOf('sidePanel') >= 0);
    // Before the per-tab pass of tabGroups below, which would read that tab.
    if (offscreen || panels) noCurrentTab(root);
    // Chrome answers this one at once, with the address a provider sends the person back to.
    if (root.identity && T.bridged.identity && declared.indexOf('identity') >= 0) {
      root.identity.getRedirectURL = function (path) {
        return 'https://' + root.runtime.id + '.chromiumapp.org/' + String(path === undefined ? '' : path).replace(/^\//, '');
      };
    }
    // The extension names a tab by WebKit's id, Nook by its own handle: the shim maps one to the other.
    if (root.debugger && root.tabs && T.bridged.debugger && declared.indexOf('debugger') >= 0) Object.assign(root.debugger, debuggerAPI(root));
    // Nook keeps the extension's tab groups, and the shim shows them where Chrome does.
    if (root.tabGroups && root.tabs && T.bridged.tabGroups && declared.indexOf('tabGroups') >= 0) tabGroupsAPI(root);
    // Nook saves the file; the shim reads a blob the calling page made.
    if (root.downloads && T.bridged.downloads && declared.indexOf('downloads') >= 0) downloadsAPI(root, T.bridged.downloads);
    Object.keys(T.bridgedEvents).forEach(function (path) {
      if (declared.indexOf(T.bridgedEvents[path]) >= 0) add(root, path, function () { return tabEvent(root, path); });
    });
    if (offscreen || panels) {
      windowlessTabs(root);
      if (offscreen) { workerClients(root); workerLink(root); }
      add(root, 'runtime.getContexts', function () { return getContexts(root, offscreen, panels); });
    }
  }

  // runtime.getContexts answers for the contexts only Nook knows of: the offscreen document, and each open side panel,
  // which the Claude worker finds by its type and the Claude panel by its own address (measured).
  function getContexts(root, offscreen, panels) {
    var keys = { contextTypes: 'contextType', contextIds: 'contextId', documentIds: 'documentId', documentUrls: 'documentUrl',
                 documentOrigins: 'documentOrigin', frameIds: 'frameId', tabIds: 'tabId', windowIds: 'windowId' };
    function context(type, doc) {
      return { contextType: type, contextId: doc.documentId, documentId: doc.documentId, documentUrl: doc.url,
               documentOrigin: doc.url.split('/').slice(0, 3).join('/'), frameId: 0, tabId: -1, windowId: -1, incognito: false };
    }
    return function (filter) {
      var wanted = filter && typeof filter === 'object' ? filter : {};
      function allows(key, value) { return !Array.isArray(wanted[key]) || wanted[key].indexOf(value) >= 0; }
      // Nook is asked only for the kinds the filter can keep: the Claude worker asks for its panels on every toolbar click.
      function asks(declared, type) { return declared && allows('contextTypes', type); }
      var found = Promise.all([asks(offscreen, 'OFFSCREEN_DOCUMENT') ? native('offscreen', 'document') : null,
                               asks(panels, 'SIDE_PANEL') ? native('sidePanel', 'contexts') : null]);
      return settle(root, arguments, found.then(function (docs) {
        if (wanted.incognito === true) return [];
        var all = (docs[0] ? [context('OFFSCREEN_DOCUMENT', docs[0])] : [])
          .concat((docs[1] || []).map(function (doc) { return context('SIDE_PANEL', doc); }));
        return all.filter(function (c) { return Object.keys(keys).every(function (k) { return allows(k, c[keys[k]]); }); });
      }));
    };
  }

  // Which of Nook's tabs a tab id names, asked of Nook's `api`: between its beginProbe and its endProbe the shim asks
  // WebKit the tab's zoom, and Nook notes which tab WebKit asked it about. Another realm of the extension probing at the
  // same moment makes Nook answer none, so a tab that exists is asked again after a short random pause, five times at
  // most. One probe at a time in this realm, the debugger's and the tab groups' alike: two open at once would each see
  // both tabs, and answer neither. known() answers what was learnt already, or undefined; end(token, exists) ends the
  // probe and answers what it learnt, or nothing. Past `patience` ms, when given, an unsettled question counts as one
  // WebKit could not answer, so that it cannot hold the realm's probes for good.
  var probing = Promise.resolve();
  // Nook's probe lifetime: a token older than this answers nothing anyway.
  var PROBE_LIFETIME = 2000;
  function probeTab(tabs, tabId, api, known, end, patience) {
    if (known() !== undefined) return Promise.resolve(known());
    function once(retries) {
      if (known() !== undefined) return known();
      return native(api, 'beginProbe').then(function (token) {
        var question = Promise.resolve().then(function () { return tabs.getZoom(tabId); }), asked = question;
        // The timer goes as soon as the question settles: no worker is left with one after every probe.
        if (patience) asked = new Promise(function (done, fail) {
          var timer = setTimeout(fail, patience);
          question.then(function (zoom) { clearTimeout(timer); done(zoom); }, function (e) { clearTimeout(timer); fail(e); });
        });
        return asked.then(function () { return true; }, function () { return false; }).then(function (exists) {
          return end(token, exists).then(function (found) {
            if (found || !exists || !retries) return found;
            return new Promise(function (done) { setTimeout(done, 10 + Math.random() * 40); }).then(function () { return once(retries - 1); });
          });
        });
      });
    }
    var answer = probing.then(function () { return once(5); });
    probing = answer.then(null, function () {});
    return answer;
  }

  // chrome.debugger. Nook knows a tab by its handle, which a probe learns. The map stays in this realm's memory and
  // nowhere else: a wrong one would drive the wrong tab.
  var debugging = null;
  function debuggerAPI(root) {
    if (debugging) return debugging;
    var tabs = root.tabs, own = g.location.protocol + '//' + g.location.host + '/';
    var handleOf = {}, tabOf = {}, byTarget = {}, waiting = {};

    // Answers the handle, or null when there is no such tab.
    function probe(tabId) {
      return probeTab(tabs, tabId, 'debugger', function () { return handleOf[tabId]; }, function (token, exists) {
        return native('debugger', 'endProbe', [token]).then(function (handle) {
          // A tab WebKit could not find was never reported: a handle seen meanwhile is another tab's.
          if (!handle || !exists) return null;
          handleOf[tabId] = handle;
          tabOf[handle] = tabId;
          return handle;
        });
      });
    }
    // The tabs a client may name: not the extension's own pages, nor the offscreen document, which sits in no window.
    function listed(tab) { return !!tab && tab.windowId !== -1 && String(tab.url || '').indexOf(own) !== 0; }
    // Probes the tabs of `list` it has no handle for, one by one, until each handle of `wanted` has its tab.
    function locate(wanted, list) {
      var i = 0;
      function next() {
        if (wanted.every(function (h) { return tabOf[h] !== undefined; })) return undefined;
        while (i < list.length && handleOf[list[i].id] !== undefined) i++;
        return i < list.length ? probe(list[i++].id).then(next, next) : undefined;
      }
      return Promise.resolve(next());
    }
    function allTabs() { return Promise.resolve().then(function () { return tabs.query({}); }).then(function (all) { return all.filter(listed); }); }

    // The tab a debuggee names, and the word Chrome's messages use for it.
    function debuggee(d) {
      d = d || {};
      if (d.tabId !== undefined) return { tabId: d.tabId, kind: 'tab', id: d.tabId };
      if (typeof d.targetId !== 'string') return null;
      var m = /^nook-tab-(\d+)$/.exec(d.targetId);
      return { tabId: m ? +m[1] : undefined, kind: 'target', id: d.targetId };
    }
    function noTarget(t) { return 'No ' + t.kind + ' with given id ' + t.id + '.'; }
    // Nook answers with a token where Chrome's message names the tab. Its other refusals are Chrome's text already.
    function worded(t, text) {
      if (text === 'alreadyAttached') return 'Another debugger is already attached to the ' + t.kind + ' with id: ' + t.id + '.';
      if (text === 'notAttached') return 'Debugger is not attached to the ' + t.kind + ' with id: ' + t.id + '.';
      if (text !== 'noTab') return text;
      if (t.kind === 'target') return noTarget(t);
      // Nook refuses a page the extension may not drive. Chrome words that by what the tab shows.
      return Promise.resolve().then(function () { return tabs.get(t.tabId); }).then(function (tab) {
        if (!tab) return noTarget(t);
        var url = tab.url || '';
        return !url || /^https?:/i.test(url) || url === 'about:blank'
          ? 'Cannot access contents of the page. Extension manifest must request permission to access the respective host.'
          : 'Cannot access a chrome:// URL';
      }, function () { return noTarget(t); });
    }
    // Asks Nook `method` about the tab the debuggee names. Resolves with the handle and Nook's answer.
    function call(d, method, args) {
      var t = debuggee(d);
      if (!t) return Promise.reject(new Error('Either tab id or extension id must be specified.'));
      return (t.tabId === undefined ? Promise.resolve(null) : probe(t.tabId)).then(function (handle) {
        if (!handle) throw new Error(noTarget(t));
        return native('debugger', method, [handle].concat(args)).then(function (value) {
          return { handle: handle, value: value, byTarget: t.kind === 'target' };
        }, function (e) {
          return Promise.resolve(worded(t, message(e))).then(function (text) { throw new Error(text); });
        });
      });
    }

    // The debuggee as the client attached with it: Chrome reports a target to a client that named one.
    function source(handle) {
      var tabId = tabOf[handle];
      if (tabId === undefined) return null;
      return byTarget[handle] ? { targetId: 'nook-tab-' + tabId } : { tabId: tabId };
    }
    // Events of one handle reach the listeners in the order Nook sent them, also while the shim looks for the handle's
    // tab, as after a worker restart: later ones wait behind. A handle no tab answers to is dropped.
    function deliver(handle, fire) {
      if (waiting[handle]) return void waiting[handle].push(fire);
      if (source(handle)) return void fire(source(handle));
      waiting[handle] = [fire];
      allTabs().then(function (list) { return locate([handle], list); }).then(null, function () {}).then(function () {
        var fires = waiting[handle];
        delete waiting[handle];
        fires.forEach(function (f) { if (source(handle)) f(source(handle)); });
      });
    }
    // The native event is listened to only while the extension listens, so Nook wakes no worker for nothing.
    function event(name) {
      var from = nativeEvent(name), listeners = [];
      function through(handle) {
        var rest = Array.prototype.slice.call(arguments, 1);
        deliver(handle, function (src) {
          if (name === 'debugger.onDetach') delete byTarget[handle];
          listeners.slice().forEach(function (f) { try { f.apply(null, [src].concat(rest)); } catch (e) { console.error(e); } });
        });
      }
      return {
        addListener: function (f) { if (typeof f === 'function' && listeners.indexOf(f) < 0) { listeners.push(f); from.addListener(through); } },
        removeListener: function (f) { listeners = listeners.filter(function (x) { return x !== f; }); if (!listeners.length) from.removeListener(through); },
        hasListener: function (f) { return listeners.indexOf(f) >= 0; },
        hasListeners: function () { return listeners.length > 0; }
      };
    }

    return debugging = {
      attach: function (d, version) {
        return settle(root, arguments, call(d, 'attach', [version]).then(function (r) {
          if (r.byTarget) byTarget[r.handle] = true; else delete byTarget[r.handle];
        }));
      },
      detach: function (d) {
        return settle(root, arguments, call(d, 'detach', []).then(function (r) { delete byTarget[r.handle]; }));
      },
      // The params may be left out before a callback.
      sendCommand: function (d, method, params) {
        var sent = call(d, 'sendCommand', [method, params && typeof params === 'object' ? params : {}]);
        return settle(root, arguments, sent.then(function (r) { return r.value; }));
      },
      // Nook says which sessions are the extension's own; the shim finds their tabs, from what it knows first.
      getTargets: function () {
        return settle(root, arguments, Promise.all([allTabs(), native('debugger', 'attached')]).then(function (found) {
          var list = found[0], attached = found[1] || [];
          return locate(attached, list).then(function () {
            return list.map(function (tab) {
              var info = { type: 'page', id: 'nook-tab-' + tab.id, tabId: tab.id, url: tab.url || '', title: tab.title || '',
                           attached: attached.indexOf(handleOf[tab.id]) >= 0 };
              if (tab.favIconUrl) info.faviconUrl = tab.favIconUrl;
              return info;
            });
          });
        }));
      },
      onEvent: event('debugger.onEvent'),
      onDetach: event('debugger.onDetach')
    };
  }

  // Every tab the extension reads passes here. A call's answer must be exact: each rewrite's `result` changes the tabs
  // of one answer in place, asking Nook at most once, and a failure fails the call. An event's tab is a snapshot: each
  // rewrite's `event` changes it from what the context holds already, in the turn WebKit delivers it.
  var tabRewrites = {}, tabPasses = [];
  var TAB_EVENTS = ['onCreated', 'onUpdated', 'onActivated', 'onRemoved', 'onReplaced', 'onMoved', 'onAttached', 'onDetached', 'onHighlighted'];
  function readTabs(list) {
    var tabs = list.filter(function (t) { return !!t && typeof t === 'object'; });
    // All at once: one rewrite's wait adds nothing to another's.
    return Promise.all(Object.keys(tabRewrites).map(function (name) {
      var rewrite = tabRewrites[name].result;
      return Promise.resolve().then(function () { return tabs.length && rewrite ? rewrite(tabs) : undefined; });
    }));
  }
  function snapshot(tab) {
    if (!tab || typeof tab !== 'object') return;
    Object.keys(tabRewrites).forEach(function (name) { if (tabRewrites[name].event) tabRewrites[name].event(tab); });
  }
  // Adds a rewrite, {result, event}, to the pass of root.tabs, and answers that pass: update(args) tells the extension's
  // tabs.onUpdated listeners of a change the shim learnt itself, and hold() keeps every tab event waiting, in the order
  // it came, until the function it answers is called. A listener removed meanwhile is not called.
  function tabPass(root, name, rewrite) {
    tabRewrites[name] = rewrite;
    var tabs = root.tabs, windows = root.windows;
    for (var i = 0; i < tabPasses.length; i++) if (tabPasses[i].tabs === tabs) return tabPasses[i];
    function asList(value) { return [].concat(value); }
    function windowTabs(value) { return [].concat(value).reduce(function (all, w) { return all.concat((w && w.tabs) || []); }, []); }
    keep.push(tabs);
    ['get', 'getCurrent', 'query', 'create', 'update', 'duplicate'].forEach(function (f) { passing(root, tabs, f, asList); });
    if (windows) {
      keep.push(windows);
      ['get', 'getAll', 'getCurrent', 'getLastFocused', 'create'].forEach(function (f) { passing(root, windows, f, windowTabs); });
    }
    var waiting = null, fire = {};
    function send(job) { if (waiting) waiting.push(job); else job(); }
    TAB_EVENTS.forEach(function (event) {
      var at = { onCreated: 0, onUpdated: 2 }[event];
      fire[event] = rewire(tabs[event], function (f, args, live) {
        var self = this;
        if (!waiting) { snapshot(args[at]); return f.apply(self, args); }
        waiting.push(function () { if (live()) { snapshot(args[at]); f.apply(self, args); } });
        return undefined;
      });
    });
    var pass = {
      tabs: tabs,
      update: function (args) { send(function () { snapshot(args[2]); if (fire.onUpdated) fire.onUpdated(args); }); },
      hold: function () {
        waiting = waiting || [];
        return function () {
          var jobs = waiting || [];
          waiting = null;
          jobs.forEach(function (job) { try { job(); } catch (e) { console.error(e); } });
        };
      }
    };
    tabPasses.push(pass);
    return pass;
  }
  // Replaces obj[name] so that the tabs of its answer pass first, in the form the caller asked for.
  function passing(root, obj, name, tabsOf) {
    var original = obj[name];
    if (typeof original !== 'function') return;
    obj[name] = function () {
      var args = Array.prototype.slice.call(arguments), cb = typeof args[args.length - 1] === 'function' ? args.pop() : null;
      if (!cb) return Promise.resolve(original.apply(obj, args)).then(function (value) { return readTabs(tabsOf(value)).then(function () { return value; }); });
      return original.apply(obj, args.concat(function (value) {
        // runtime.lastError lasts as long as WebKit's callback: a failure goes on at once.
        if (root.runtime.lastError) return cb.apply(this, arguments);
        settle(root, [cb], readTabs(tabsOf(value)).then(function () { return value; }));
      }));
    };
  }

  // chrome.tabGroups. Nook draws no groups: it keeps them for the extension, which names tabs and windows by its own
  // ids, so every context sees the same groups. The shim adds what only WebKit knows, and each tab's groupId.
  var NO_GROUP = -1, CURRENT_WINDOW = -2, groupedTabs = [];
  // The extension's grouped tabs, tab id to group, as this context knows them: {of, heard}, or null.
  var mirror = null;
  // The tab ids this realm located for Nook, which keeps which of its tabs each one names.
  var located = {};
  function locateTab(tabs, tabId) {
    return probeTab(tabs, tabId, 'tabGroups', function () { return located[tabId]; }, function (token, exists) {
      // A tab WebKit could not find was never reported: its probe ends without the tab id, and ties nothing.
      return native('tabGroups', 'endProbe', exists ? [token, tabId] : [token]).then(function (tied) {
        if (tied) located[tabId] = true;
        return tied;
      });
    }, PROBE_LIFETIME);
  }
  function tabGroupsAPI(root) {
    var tabs = root.tabs, groups = root.tabGroups;
    groups.TAB_GROUP_ID_NONE = NO_GROUP;
    // Only WebKit knows which window is the current one.
    groups.query = function (queryInfo) {
      var asked = Object.assign({}, queryInfo && typeof queryInfo === 'object' ? queryInfo : {});
      var ready = asked.windowId !== CURRENT_WINDOW ? Promise.resolve()
        : Promise.resolve().then(function () { return root.windows.getCurrent(); }).then(function (w) { asked.windowId = w.id; });
      return settle(root, arguments, ready.then(function () { return native('tabGroups', 'query', [asked]); }));
    };
    // The rest belongs to the tabs namespace, which another root may share.
    if (groupedTabs.indexOf(tabs) >= 0) return;
    groupedTabs.push(tabs);
    var get = tabs.get;
    var pass = tabPass(root, 'groupId', {
      result: function (list) {
        return native('tabGroups', 'groupsOf', [list.map(function (t) { return t.id; })]).then(function (ids) {
          list.forEach(function (t, i) { t.groupId = ids[i]; });
        });
      },
      event: function (tab) { var id = mirror ? mirror.of[tab.id] : undefined; tab.groupId = id === undefined ? NO_GROUP : id; }
    });

    // These replace the stubs surface() gives a Chrome build. Each tab must exist, and a new group goes to the window
    // asked for, else to the first tab's.
    tabs.group = function (options) {
      var o = options || {}, ids = o.tabIds === undefined ? [] : [].concat(o.tabIds);
      var made = Promise.all(ids.map(function (id) {
        return Promise.resolve().then(function () { return get.call(tabs, id); }).then(null, function () { throw new Error('No tab with id: ' + id + '.'); });
      })).then(function (found) {
        var props = o.createProperties || {};
        var request = { tabIds: ids, windowId: props.windowId !== undefined ? props.windowId : found.length ? found[0].windowId : undefined };
        if (o.groupId != null) request.groupId = o.groupId;
        return native('tabGroups', 'group', [request]).then(function (groupId) {
          // Nook marks the group's tabs once it knows which of its tabs they are. Nothing of it holds or fails tabs.group,
          // and nothing waits on the promise it returns, so a refusal the extension leaves uncaught is reported as such.
          ids.forEach(function (id) { locateTab(tabs, id).then(null, function () {}); });
          return groupId;
        });
      });
      return settle(root, arguments, made);
    };
    tabs.ungroup = function (tabIds) {
      return settle(root, arguments, native('tabGroups', 'ungroup', [[].concat(tabIds)]));
    };

    // WebKit knows no groupId key: the tabs are asked for without it, and kept by the group the pass gave them.
    var query = tabs.query;
    tabs.query = function (queryInfo) {
      if (!queryInfo || typeof queryInfo !== 'object' || !('groupId' in queryInfo)) return query.apply(tabs, arguments);
      var rest = Object.assign({}, queryInfo), wanted = rest.groupId, args = Array.prototype.slice.call(arguments, 1);
      delete rest.groupId;
      function kept(list) { return wanted == null || !Array.isArray(list) ? list : list.filter(function (t) { return t.groupId === wanted; }); }
      var cb = typeof args[args.length - 1] === 'function' ? args.pop() : null;
      return cb ? query.call(tabs, rest, function (list) { cb(kept(list)); }) : query.call(tabs, rest).then(kept);
    };

    // A tab event tells the tab's group from the memberships this context keeps while the extension listens for an event
    // that carries a tab: loaded once, with the tab events waiting meanwhile, then kept by Nook's changes. A change is
    // also an update of the tab, as in Chrome. With no such listener Nook is not asked, and wakes no worker for nothing.
    var changed = nativeEvent('tabGroups.memberChanged');
    function member(tabId, groupId) {
      if (!mirror) return;
      mirror.heard[tabId] = true;
      if (groupId === NO_GROUP) delete mirror.of[tabId]; else mirror.of[tabId] = groupId;
      Promise.resolve().then(function () { return get.call(tabs, tabId); }).then(function (tab) {
        if (tab) pass.update([tabId, { groupId: groupId }, tab]);
      }).then(null, function () {});
    }
    function load() {
      var m = mirror = { of: {}, heard: {} }, release = pass.hold();
      changed.addListener(member);
      native('tabGroups', 'memberships').then(function (found) {
        // A change heard meanwhile is newer than the answer.
        Object.keys(found || {}).forEach(function (id) { if (!m.heard[id]) m.of[id] = found[id]; });
      }, function () {}).then(function () {
        // A newer load, after the listeners went and came back, releases the events instead.
        if (mirror === m || !mirror) release();
      });
    }
    function follow() {
      var wants = tabs.onCreated.hasListeners() || tabs.onUpdated.hasListeners();
      if (wants && !mirror) load();
      else if (!wants && mirror) { mirror = null; changed.removeListener(member); }
    }
    [tabs.onCreated, tabs.onUpdated].forEach(function (event) {
      var addListener = event.addListener, removeListener = event.removeListener;
      event.addListener = function () { var out = addListener.apply(event, arguments); follow(); return out; };
      event.removeListener = function () { var out = removeListener.apply(event, arguments); follow(); return out; };
    });

    // The background, which runs whenever a tab closes, tells Nook, so that no group keeps a tab that is gone.
    if (inBackground(root)) {
      var closed = function (tabId) { native('tabGroups', 'tabClosed', [tabId]).then(null, function () {}); };
      closed.nookLink = true;
      tabs.onRemoved.addListener(closed);
    }
  }

  // chrome.downloads, the part an export needs: download, search and onChanged reach Nook, every other member is the
  // generic stub. Claude 1.0.109's offscreen document makes its GIF a blob: URL, and its worker downloads it (measured).
  // No context of that extension can fetch a blob: or data: URL: its CSP's connect-src names neither (measured in Nook,
  // the offscreen document's own blob included). So a blob the calling page made is read here, from the Blob itself;
  // any other URL goes as it is, and Nook reads the blob in the page it hosts that made it or decodes a data:
  // URL. Nook refuses http(s).
  function downloadsAPI(root, def) {
    var downloads = root.downloads;
    def.functions.forEach(function (f) { if (f !== 'download' && f !== 'search') downloads[f] = stubFunction(f); });
    def.events.forEach(function (e) { if (e !== 'onChanged') downloads[e] = inertEvent(); });
    downloads.onChanged = downloadChanges().event;
    downloads.download = function (options) {
      var asked = Object.assign({}, options);
      // As the URL standard reads it: white space around the address is no part of it.
      var url = asked.url = String(asked.url === undefined ? '' : asked.url).replace(/^[ \t\n\r\f]+|[ \t\n\r\f]+$/g, ''), blob = blobs[url];
      var read = !blob ? Promise.resolve() : blob.arrayBuffer().then(function (buffer) {
        asked.data = base64(new Uint8Array(buffer));
        asked.mime = blob.type;
      }, function () {});
      // Subscribed before the call goes out, so that the end Nook tells right after its answer reaches this context.
      var changes = downloadChanges();
      changes.started();
      return settle(root, arguments, read.then(function () { return native('downloads', 'download', [asked]); }).then(function (id) {
        changes.answered(id);
        return id;
      }, function (e) {
        changes.answered(null);
        throw e;
      }));
    };
  }

  // downloads.onChanged. Nook writes the file before download() answers and tells its end right after, and that end can
  // come before a listener added in the answer's then exists, as in the common download(o).then(id =>
  // onChanged.addListener(...)) (measured in Nook). So each change is held for 2 s of its own and handed, once, to every
  // listener added meanwhile; a listener there already hears it as it comes. A change heard is held too: of two downloads
  // started together, the first one's listener may hear the second's end before the second's listener is added. One for
  // every root. The shim is subscribed only while a listener of the extension's own, a held change or a download of this
  // context still waiting for its end needs it: Nook wakes a sleeping worker for an event it subscribed to.
  var HOLD_MS = 2000, changes = null;
  function downloadChanges() {
    if (changes) return changes;
    var event = nativeEvent('downloads.onChanged'), listeners = [], held = [], listening = false;
    // Downloads of this context not yet answered or not yet ended, and the ends heard before their answer.
    var waiting = 0, awaited = {}, early = {};
    function call(f, delta) { if (listeners.indexOf(f) >= 0) try { f(delta); } catch (e) { console.error(e); } }
    function follow() {
      var wanted = listeners.length > 0 || held.length > 0 || waiting > 0;
      if (wanted === listening) return;
      listening = wanted;
      if (wanted) event.addListener(hear); else event.removeListener(hear);
    }
    function settled() {
      waiting--;
      if (!waiting) early = {};
    }
    function hear(delta) {
      var entry = { delta: delta, given: listeners.slice() };
      held.push(entry);
      setTimeout(function () { held.splice(held.indexOf(entry), 1); follow(); }, HOLD_MS);
      var id = delta && delta.id, ended = delta && delta.state && delta.state.current !== 'in_progress';
      if (ended && awaited[id]) { delete awaited[id]; settled(); } else if (ended && waiting) early[id] = true;
      entry.given.forEach(function (f) { call(f, delta); });
      follow();
    }
    changes = {
      started: function () { waiting++; follow(); },
      answered: function (id) {
        if (id === null || id === undefined || early[id]) { delete early[id]; settled(); } else awaited[id] = true;
        follow();
      },
      event: {
        addListener: function (f) {
          if (typeof f !== 'function' || listeners.indexOf(f) >= 0) return;
          listeners.push(f);
          follow();
          var owed = held.filter(function (entry) { return entry.given.indexOf(f) < 0; });
          // Marked when handed over: a listener removed before then gets the change if it is added again within the hold.
          if (owed.length) Promise.resolve().then(function () {
            owed.forEach(function (entry) {
              if (listeners.indexOf(f) < 0 || entry.given.indexOf(f) >= 0) return;
              entry.given.push(f);
              call(f, entry.delta);
            });
          });
        },
        removeListener: function (f) {
          listeners = listeners.filter(function (x) { return x !== f; });
          follow();
        },
        hasListener: function (f) { return listeners.indexOf(f) >= 0; },
        hasListeners: function () { return listeners.length > 0; }
      }
    };
    return changes;
  }
  // In slices: fromCharCode takes only so many arguments.
  function base64(bytes) {
    var parts = [];
    for (var i = 0; i < bytes.length; i += 0x8000) parts.push(String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000)));
    return g.btoa(parts.join(''));
  }
  // The Blobs this page made, by URL, until revoked: Nook's reader finds them here, under __nookCompat.blobs.
  var blobs = keep.blobs = Object.create(null);
  function blobURLs() {
    var U = g.URL, create = U && U.createObjectURL, revoke = U && U.revokeObjectURL;
    // A worker has no createObjectURL.
    if (!inExtensionOrigin || typeof create !== 'function' || (g.chrome.runtime.getManifest().permissions || []).indexOf('downloads') < 0) return;
    U.createObjectURL = function (object) {
      var url = create.apply(U, arguments);
      if (typeof g.Blob === 'function' && object instanceof g.Blob) blobs[url] = object;
      return url;
    };
    U.revokeObjectURL = function (url) {
      delete blobs[url];
      return revoke.apply(U, arguments);
    };
  }

  // A build told it runs in Chrome or Edge opens its new tabs at the browser's new-tab address (Claude 1.0.109 opens its
  // placeholder tabs and windows at chrome://newtab), and Nook refuses chrome URLs. The tab opens at about:blank, which
  // Nook lets an extension open, and reads at Chrome's address while it shows about:blank: in memory, per context.
  var NEW_TAB = ['chrome://newtab', 'chrome://newtab/', 'chrome://new-tab-page/', 'edge://newtab/', 'brave://newtab/'];
  var NEW_TAB_READ = 'chrome://newtab/', blankTabs = {}, blankRemoved = null;
  function blankGone(tabId) { forgetBlank(tabId); }
  blankGone.nookLink = true;
  // The shim listens for removed tabs only while it holds one, so WebKit wakes no worker for nothing.
  function rememberBlank(event, id) {
    if (!Object.keys(blankTabs).length) (blankRemoved = event).addListener(blankGone);
    blankTabs[id] = true;
  }
  function forgetBlank(id) {
    if (!blankTabs[id]) return;
    delete blankTabs[id];
    if (!Object.keys(blankTabs).length) blankRemoved.removeListener(blankGone);
  }
  // A tab whose address WebKit hides is left as it is, and judged once its address shows: it may have left about:blank
  // meanwhile. One that reads at Chrome's address already passed here.
  function readBlank(tab) {
    if (!tab || !blankTabs[tab.id]) return;
    var at = tab.pendingUrl || tab.url;
    if (!at) return;
    if (at !== 'about:blank' && at !== NEW_TAB_READ) return forgetBlank(tab.id);
    tab.url = tab.pendingUrl = NEW_TAB_READ;
  }
  function newTabs(root) {
    var tabs = root.tabs;
    if ((IDENTITY !== 'chrome' && IDENTITY !== 'edge') || !tabs || !tabs.onRemoved) return;
    // Chrome shows its new-tab address only to an extension with `tabs`, which an optional one gets later. An extension
    // that declares none opens its new tabs at about:blank all the same, and reads them as WebKit gives them.
    var m = root.runtime.getManifest(), reads = (m.permissions || []).concat(m.optional_permissions || []).indexOf('tabs') >= 0;
    if (reads) tabPass(root, 'newTab', { result: function (list) { list.forEach(readBlank); }, event: readBlank });
    function none() { return []; }
    function one(tab) { return [tab]; }
    opening(root, tabs, 'create', function () { return 0; }, reads ? one : none);
    // The tab id may be left out.
    opening(root, tabs, 'update', function (args) { return args[0] && typeof args[0] === 'object' ? 0 : 1; }, reads ? one : none);
    // A list of addresses opens a tab for each, in order.
    opening(root, root.windows, 'create', function () { return 0; }, reads ? function (w) { return (w && w.tabs) || []; } : none);
  }
  // Replaces obj[name] so that a new-tab address in the properties at propsAt(args) opens about:blank, and each tab of
  // tabsOf(answer) opened so is remembered, in the form the caller asked for.
  function opening(root, obj, name, propsAt, tabsOf) {
    var original = obj && obj[name];
    if (typeof original !== 'function') return;
    obj[name] = function () {
      var args = Array.prototype.slice.call(arguments), at = propsAt(args), props = args[at], url = props && props.url;
      var blank = [].concat(url).map(function (u) { return NEW_TAB.indexOf(u) >= 0; });
      if (blank.indexOf(true) < 0) return original.apply(obj, arguments);
      var urls = [].concat(url).map(function (u, i) { return blank[i] ? 'about:blank' : u; });
      args[at] = Object.assign({}, props, { url: Array.isArray(url) ? urls : urls[0] });
      function opened(value) {
        tabsOf(value).forEach(function (tab, i) {
          if (!tab || !blank[i]) return;
          rememberBlank(root.tabs.onRemoved, tab.id);
          readBlank(tab);
        });
        return value;
      }
      var cb = typeof args[args.length - 1] === 'function' ? args.pop() : null;
      if (!cb) return Promise.resolve(original.apply(obj, args)).then(opened);
      return original.apply(obj, args.concat(function (value) {
        // runtime.lastError lasts as long as WebKit's callback: a failure goes on at once.
        if (!root.runtime.lastError) opened(value);
        return cb.apply(this, arguments);
      }));
    };
  }

  // Chrome's UrlFilter, for a listener added with { url: [...] }: any one filter, every key of it.
  function urlMatches(filters, href) {
    var list = filters && filters.url, u;
    if (!Array.isArray(list) || !list.length) return true;
    try { u = new URL(href); } catch (e) { return false; }
    var tests = {}, bare = u.href.split('#')[0], port = +u.port || { 'http:': 80, 'https:': 443 }[u.protocol] || 0;
    function four(name, text, form) {
      form = form || function (v) { return v; };
      tests[name + 'Contains'] = function (v) { return text.indexOf(v) >= 0; };
      tests[name + 'Equals'] = function (v) { return text === form(v); };
      tests[name + 'Prefix'] = function (v) { return text.startsWith(form(v)); };
      tests[name + 'Suffix'] = function (v) { return text.endsWith(v); };
    }
    // Chrome matches a host with a dot in front, so '.example.com' finds the domain and its subdomains.
    four('host', '.' + u.hostname, function (v) { return v.charAt(0) === '.' ? v : '.' + v; });
    four('path', u.pathname);
    four('query', u.search.slice(1));
    four('url', bare);
    tests.urlMatches = function (v) { return new RegExp(v).test(bare); };
    tests.originAndPathMatches = function (v) { return new RegExp(v).test(u.origin + u.pathname); };
    tests.schemes = function (v) { return v.indexOf(u.protocol.slice(0, -1)) >= 0; };
    tests.ports = function (v) { return v.some(function (p) { return Array.isArray(p) ? port >= p[0] && port <= p[1] : port === p; }); };
    return list.some(function (filter) {
      return Object.keys(filter).every(function (key) { try { return !!tests[key] && !!tests[key](filter[key]); } catch (e) { return false; } });
    });
  }

  // An event Nook fires about a tab names the tab by address and place: WebKit keeps its tab ids to itself.
  // WebKit's own tabs.onUpdated for the same change carries the id, and the two are paired by address.
  var tabWatch = null;
  function tabIds(root) {
    if (tabWatch) return tabWatch;
    var seen = [], waiting = [], resolved = new WeakMap();
    var watch = function (id, change) {
      var url = change && change.url;
      if (!url) return;
      for (var i = 0; i < waiting.length; i++) if (waiting[i].url === url) { waiting.splice(i, 1)[0].done(id); return; }
      seen.push({ id: id, url: url, at: Date.now() });
      if (seen.length > 20) seen.shift();
    };
    // The shim's own: no listener of the extension's.
    watch.nookLink = true;
    root.tabs.onUpdated.addListener(watch);
    function find(details) {
      for (var i = seen.length - 1; i >= 0; i--) {
        if (seen[i].url === details.url && Date.now() - seen[i].at < 2000) return Promise.resolve(seen.splice(i, 1)[0].id);
      }
      return new Promise(function (done) {
        var entry = { url: details.url, done: done };
        waiting.push(entry);
        setTimeout(function () {
          var i = waiting.indexOf(entry);
          if (i < 0) return;
          waiting.splice(i, 1);
          // No update came, as after a worker restart: the one tab at that address, by its place when two share it.
          Promise.resolve().then(function () { return root.tabs.query({}); }).then(function (tabs) {
            var same = tabs.filter(function (t) { return t.url === details.url; });
            var placed = same.filter(function (t) { return t.index === details.tabIndex; });
            done(same.length === 1 ? same[0].id : placed.length === 1 ? placed[0].id : undefined);
          }, function () { done(undefined); });
        }, 400);
      });
    }
    // One answer per event, however many listeners ask.
    return tabWatch = function (details) {
      if (!resolved.has(details)) resolved.set(details, find(details));
      return resolved.get(details);
    };
  }
  function tabEvent(root, name) {
    var source = nativeEvent(name), pairs = [];
    function index(f) { for (var i = 0; i < pairs.length; i++) if (pairs[i][0] === f) return i; return -1; }
    return {
      addListener: function (f, filters) {
        if (typeof f !== 'function' || index(f) >= 0 || !root.tabs) return;
        var tabId = tabIds(root);
        var through = function (details) {
          if (!details || !urlMatches(filters, details.url)) return;
          tabId(details).then(function (id) {
            if (id === undefined) return;
            var out = Object.assign({}, details, { tabId: id });
            delete out.tabIndex;
            try { f(out); } catch (e) { console.error(e); }
          });
        };
        pairs.push([f, through]);
        source.addListener(through);
      },
      removeListener: function (f) { var i = index(f); if (i >= 0) source.removeListener(pairs.splice(i, 1)[0][1]); },
      hasListener: function (f) { return index(f) >= 0; },
      hasListeners: function () { return pairs.length > 0; }
    };
  }

  // webNavigation's details say how a navigation happened, as Chrome's do. WebKit gives neither transitionType nor
  // transitionQualifiers, and Claude 1.0.109's watcher read transitionQualifiers.includes('forward_back') in onCommitted
  // and threw (measured). The shim tells what this context knows: its own goBack, goForward and reload of a tab, and the
  // address the tab set out for. Nothing is asked of Nook, and no event waits.
  var MARK_LIFETIME = 10000, SET_OUT_LIFETIME = 60000, marks = {}, setOut = {}, commits = {}, navigationParts = [];
  function navigations(root) {
    var nav = root.webNavigation, tabs = root.tabs;
    if (!nav || !tabs) return;
    keep.push(nav);
    // Both names of the namespace may share these objects: each is wrapped once.
    if (navigationParts.indexOf(tabs) < 0) {
      navigationParts.push(tabs);
      keep.push(tabs);
      // ponytail: a call that names no tab marks nothing, and one WebKit refuses still marks its tab for 10 s.
      [['goBack', 'forward_back'], ['goForward', 'forward_back'], ['reload', 'reload']].forEach(function (pair) {
        var original = tabs[pair[0]];
        if (typeof original !== 'function') return;
        tabs[pair[0]] = function (tabId) {
          if (typeof tabId === 'number') marks[tabId] = { how: pair[1], at: Date.now() };
          return original.apply(tabs, arguments);
        };
      });
    }
    ['onCommitted', 'onHistoryStateUpdated', 'onReferenceFragmentUpdated'].forEach(function (name) {
      var event = nav[name];
      if (!event || navigationParts.indexOf(event) >= 0) return;
      navigationParts.push(event);
      rewire(event, function (f, args) { args[0] = described(name, args[0]); return f.apply(this, args); });
      if (name === 'onCommitted' && nav.onBeforeNavigate) settingOut(event, nav.onBeforeNavigate);
    });
  }
  // The details as Chrome gives them, keeping what WebKit gave.
  function described(name, details) {
    if (!details || typeof details !== 'object') return details;
    var how = details.frameId === 0 ? commitOf(name, details) : { qualifiers: [] };
    var given = Array.isArray(details.transitionQualifiers) ? details.transitionQualifiers : [];
    return Object.assign({}, details, {
      transitionType: typeof details.transitionType === 'string' ? details.transitionType : how.type || 'link',
      transitionQualifiers: given.concat(how.qualifiers.filter(function (q) { return given.indexOf(q) < 0; }))
    });
  }
  // What a main-frame event says of itself, decided once for every listener of it: each may get its own copy of the
  // details, and a mark serves one event. The decision lasts until the next task, the event's listeners all running in
  // this one. A mark lasts 10 s. A move back or forward may stay inside the document, as an onHistoryStateUpdated or
  // onReferenceFragmentUpdated; a reload commits. An address set out for is compared with one commit, within 60 s: a
  // slow page still commits after a redirect, and a download or a 204 never does.
  function commitOf(name, d) {
    var key = name + ' ' + d.url + ' ' + d.timeStamp, last = commits[d.tabId];
    if (last && last.key === key) return last;
    var commit = name === 'onCommitted', mark = marks[d.tabId], how = { key: key, qualifiers: [] };
    if (mark && (commit || mark.how === 'forward_back')) {
      delete marks[d.tabId];
      if (Date.now() - mark.at < MARK_LIFETIME) { if (mark.how === 'reload') how.type = 'reload'; else how.qualifiers.push(mark.how); }
    }
    if (commit) {
      var asked = setOut[d.tabId];
      delete setOut[d.tabId];
      if (asked && Date.now() - asked.at < SET_OUT_LIFETIME && String(asked.url).split('#')[0] !== String(d.url).split('#')[0]) {
        how.qualifiers.push('server_redirect');
      }
    }
    setTimeout(function () { if (commits[d.tabId] === how) delete commits[d.tabId]; }, 0);
    return commits[d.tabId] = how;
  }
  // Where each tab's main frame set out for, heard only while the extension listens for commits: a listener of the
  // shim's own would wake the worker for nothing.
  function settingOut(committed, before) {
    var watching = false, add = committed.addListener, remove = committed.removeListener;
    var watch = function (d) { if (d && d.frameId === 0) setOut[d.tabId] = { url: d.url, at: Date.now() }; };
    function follow() {
      if (committed.hasListeners() === watching) return;
      watching = !watching;
      (watching ? before.addListener : before.removeListener).call(before, watch);
    }
    committed.addListener = function () { var out = add.apply(committed, arguments); follow(); return out; };
    committed.removeListener = function () { var out = remove.apply(committed, arguments); follow(); return out; };
  }

  // WebKit routes runtime messages to the offscreen document and to a side panel only as a tab, so Nook announces each as
  // one that sits in no window. The extension must not see that tab: its tab events are dropped, and its messages carry
  // no sender.tab.
  function windowless(info) { return !!info && info.windowId === -1; }
  // WebKit's tabs.getCurrent answers that tab, Chrome's undefined: the Claude panel starts only then (measured). Both
  // names of the namespace may share the tabs object: each is wrapped once.
  var currentTabs = [];
  function noCurrentTab(root) {
    var tabs = root.tabs, getCurrent = tabs && tabs.getCurrent;
    if (typeof getCurrent !== 'function' || currentTabs.indexOf(tabs) >= 0) return;
    currentTabs.push(tabs);
    keep.push(tabs);
    function current(tab) { return windowless(tab) ? undefined : tab; }
    tabs.getCurrent = function () {
      var args = Array.prototype.slice.call(arguments), cb = typeof args[args.length - 1] === 'function' ? args.pop() : null;
      if (!cb) return Promise.resolve(getCurrent.apply(tabs, args)).then(current);
      return getCurrent.apply(tabs, args.concat(function (tab) { return cb.call(this, current(tab)); }));
    };
  }
  // One proxy per port object WebKit hands out, which is one per onConnect listener (measured): the same proxy in that
  // port's onMessage and onDisconnect. Its methods run on the port itself, and reflection reads what `get`
  // answers. `ended` says how the port ended: 'self' when the extension disconnected it, which in Chrome fires nothing at
  // that end and in WebKit fires its onDisconnect (measured), so the shim keeps it quiet.
  var proxies = new WeakMap();
  function senderProxy(port, sender) {
    var known = proxies.get(port);
    if (known) return known.proxy;
    var bound = {}, events = {}, state = { ended: null };
    function heard(through) {
      if (state.ended === 'self' || through.heard) return false;
      through.heard = true;
      state.ended = state.ended || 'heard';
      return true;
    }
    function member(target, key) {
      if (key === 'sender') return sender;
      if (key === 'onMessage') return events[key] || (events[key] = portEvent(target[key], 1, function () { return made; }));
      if (key === 'onDisconnect') return events[key] || (events[key] = portEvent(target[key], 0, function () { return made; }, heard));
      if (key === 'disconnect') {
        return bound[key] || (bound[key] = function () { state.ended = state.ended || 'self'; return target.disconnect.apply(target, arguments); });
      }
      var value = target[key];
      if (typeof value !== 'function') return value;
      return bound[key] || (bound[key] = value.bind(target));
    }
    var made = new Proxy(port, {
      get: member,
      // WebKit's are configurable (measured), so another value may be reported.
      getOwnPropertyDescriptor: function (target, key) {
        var d = Reflect.getOwnPropertyDescriptor(target, key);
        if (!d || !d.configurable || ['sender', 'onMessage', 'onDisconnect'].indexOf(key) < 0) return d;
        return { value: member(target, key), writable: false, enumerable: d.enumerable, configurable: true };
      }
    });
    proxies.set(port, { proxy: made, state: state });
    return made;
  }
  // WebKit's port event, whose listeners get `proxy()` at argument `position`, and only when `gate`, if given, lets them.
  // Each function the extension passes keeps one stand-in, so adding it twice reaches WebKit as adding it twice, and
  // removeListener and hasListener find it. Its members are WebKit's: no hasListeners (measured).
  function portEvent(event, position, proxy, gate) {
    var pairs = [];
    function standIn(f) { for (var i = 0; i < pairs.length; i++) if (pairs[i][0] === f) return pairs[i][1]; return null; }
    return {
      addListener: function (f) {
        if (typeof f !== 'function') return event.addListener.apply(event, arguments);
        var through = standIn(f);
        if (!through) {
          through = function () {
            if (gate && !gate(through)) return undefined;
            var args = Array.prototype.slice.call(arguments);
            if (args.length > position) args[position] = proxy();
            return f.apply(this, args);
          };
          pairs.push([f, through]);
        }
        return event.addListener(through);
      },
      removeListener: function (f) {
        var through = standIn(f);
        if (!through) return event.removeListener.apply(event, arguments);
        var out = event.removeListener(through);
        if (!event.hasListener(through)) pairs = pairs.filter(function (p) { return p[1] !== through; });
        return out;
      },
      hasListener: function (f) { var through = standIn(f); return through ? event.hasListener(through) : event.hasListener.apply(event, arguments); }
    };
  }
  // WebKit tells neither end of a port that the other went: not on disconnect(), not when the page that opened it closes,
  // however Nook closes it, nor when it loads another page (measured). When a side panel or the offscreen
  // document goes, Nook ends its tab and WebKit fires tabs.onRemoved in the extension's realms. Each port that came from
  // that tab is then disconnected here, which fires its onDisconnect at this end once, as in Chrome, and leaves its
  // postMessage throwing as a disconnected port's does. Remove when WebKit delivers onDisconnect to the other end.
  var fromTabs = {}, hearsRemoved = [];
  function heldFrom(tabs, tab, port) {
    fromTabs[tab] = (fromTabs[tab] || []).filter(function (p) { return !proxies.get(p).state.ended; }).concat([port]);
    // Added with the first such port, beneath the layer that hides these tabs from the extension: an extension that
    // never has one is not woken for every tab that closes.
    if (hearsRemoved.indexOf(tabs.event) >= 0) return;
    hearsRemoved.push(tabs.event);
    tabs.add.call(tabs.event, function (id) {
      var ports = fromTabs[id] || [];
      delete fromTabs[id];
      ports.forEach(function (p) {
        var state = proxies.get(p).state;
        if (state.ended) return;
        state.ended = 'gone';
        try { p.disconnect(); } catch (e) {}
      });
    });
  }
  function windowlessTabs(root) {
    function dropping(position) {
      return function (f, args) { return windowless(args[position]) ? undefined : f.apply(this, args); };
    }
    var removed = root.tabs && root.tabs.onRemoved && { event: root.tabs.onRemoved, add: root.tabs.onRemoved.addListener };
    if (root.tabs) {
      keep.push(root.tabs);
      rewire(root.tabs.onCreated, dropping(0));
      rewire(root.tabs.onUpdated, dropping(2));
      rewire(root.tabs.onRemoved, dropping(1));
    }
    // Chrome names those pages under its own scheme, and a build for Chrome may check that: Claude's worker takes its side
    // panel's ports and tool relay only from a sender with no tab under `chrome-extension://<id>/` (measured).
    // Only a side panel's sender is renamed: the offscreen document keeps WebKit's address, as the worker's
    // clients list it. Nook marks the offscreen document's tab pinned and no side panel's, so the first event is decided
    // from the tab it comes with.
    var own = g.location.protocol + '//' + g.location.host, chromeOwn = 'chrome-extension://' + root.runtime.id;
    function asChrome(sender, tab) {
      if (IDENTITY === 'firefox' || tab.pinned === true || typeof sender.url !== 'string' || sender.url.indexOf(own + '/') !== 0) return;
      sender.url = chromeOwn + sender.url.slice(own.length);
      if (sender.origin === own) sender.origin = chromeOwn;
    }
    function withoutTab(sender) {
      if (!sender || !windowless(sender.tab)) return sender;
      var plain = Object.assign({}, sender);
      delete plain.tab;
      asChrome(plain, sender.tab);
      return plain;
    }
    rewire(root.runtime.onMessage, function (f, args) { args[1] = withoutTab(args[1]); return f.apply(this, args); });
    rewire(root.runtime.onConnect, function (f, args) {
      var port = args[0];
      // The link to the worker is the shim's own port.
      if (isLink(port)) return f.nookLink ? f.apply(this, args) : undefined;
      if (f.nookLink) return void closeUnheard(port);
      // WebKit's port gives a fresh `sender` on each read and keeps it whatever is assigned, deleted or defined
      // (measured), so the extension's listener gets the port through a proxy whose `sender` has no tab.
      try {
        var sender = port && port.sender;
        if (windowless(sender && sender.tab)) {
          args[0] = senderProxy(port, withoutTab(sender));
          if (removed) heldFrom(removed, sender.tab.id, port);
        }
      } catch (e) {}
      return f.apply(this, args);
    });
  }

  // WebKit connects no extension page to the extension's service worker: clients.matchAll() is empty in the worker and
  // ServiceWorker.postMessage from a page arrives nowhere. Both run over one runtime port: the offscreen document's
  // from its start, as the worker's client, and any other page's from the first message it posts.
  var LINK = 'nook.compat.worker', PAGE_LINK = LINK + '.page', SHOWN_LINK = LINK + '.shown';
  function isLink(port) { return !!port && (port.name === LINK || port.name === PAGE_LINK || port.name === SHOWN_LINK); }
  // ponytail: messages cross as JSON, so an ArrayBuffer or a Blob does not survive, and a port sent through a port is dropped.
  function link(port, side, deliver) {
    var ports = {}, made = 0;
    function relay(local, key) {
      ports[key] = local;
      local.onmessage = function (e) { try { port.postMessage({ to: key, data: e.data }); } catch (x) {} };
    }
    port.onMessage.addListener(function (m) {
      if (!m || m.nook) return;
      if (m.to !== undefined) { if (ports[m.to]) ports[m.to].postMessage(m.data); return; }
      deliver(m.data, (m.ports || []).map(function (key) { var c = new MessageChannel(); relay(c.port2, key); return c.port1; }));
    });
    return function (data, transfer) {
      var list = Array.isArray(transfer) ? transfer : (transfer && transfer.transfer) || [];
      var keys = list.filter(function (p) { return !!p && typeof p.postMessage === 'function'; }).map(function (p) { var key = side + made++; relay(p, key); return key; });
      port.postMessage({ data: data, ports: keys });
    };
  }

  // In the worker: the offscreen document is a client, as in Chrome, where extensions find theirs with clients.matchAll(),
  // and so is each page that shows, which is how a worker learns that its popup is open (1Password).
  function workerClients(root) {
    var clients = g.clients;
    if (!clients || typeof clients.matchAll !== 'function' || keep.indexOf(clients) >= 0) return;
    keep.push(clients);
    var pages = [], shown = [], waiting = [], count = 0;
    var onLink = function (port) {
      var url = (port.sender && port.sender.url) || '', isShown = port.name === SHOWN_LINK;
      // A build made for Chrome looks for its pages under Chrome's scheme. The offscreen document is looked up by getURL.
      if (isShown && IDENTITY !== 'firefox') url = url.replace(/^[a-z-]+:\/\/[^\/]+/, 'chrome-extension://' + root.runtime.id);
      var client = { id: 'nook-' + (isShown ? 'page-' : 'offscreen-') + (++count), url: url, type: 'window', frameType: 'top-level', focused: isShown, visibilityState: isShown ? 'visible' : 'hidden' };
      client.postMessage = link(port, 'w', function (data, ports) {
        var e = new MessageEvent('message', { data: data, ports: ports });
        Object.defineProperty(e, 'source', { value: client });
        e.waitUntil = function () {};
        g.dispatchEvent(e);
      });
      // A page that shows is listed until it says it is gone. WebKit tells a worker nothing when a port from one of
      // its extension's own pages closes (measured), so the page says so itself.
      if (isShown) {
        shown.push(client);
        port.onMessage.addListener(function (m) { if (m && m.nook === 'gone') shown = shown.filter(function (c) { return c !== client; }); });
        return;
      }
      // Of the rest only the offscreen document is listed. Another page is answered through the message's source.
      if (port.name !== LINK) return;
      pages.push(client);
      port.onDisconnect.addListener(function () { pages = pages.filter(function (c) { return c !== client; }); });
      waiting.splice(0).forEach(function (f) { f(); });
    };
    onLink.nookLink = true;
    root.runtime.onConnect.addListener(onLink);
    var matchAll = clients.matchAll, get = clients.get;
    clients.matchAll = function (options) {
      var type = (options && options.type) || 'window';
      return matchAll.call(clients, options).then(function (found) {
        if (type !== 'window' && type !== 'all') return found;
        function all() { return found.concat(pages, shown); }
        if (pages.length || !root.offscreen) return all();
        // A restarted worker has no link yet to a document that outlived the last one. Nook asks the document for it.
        return native('offscreen', 'link').then(function (exists) {
          if (!exists || pages.length) return all();
          return new Promise(function (done) { waiting.push(done); setTimeout(done, 2000); }).then(all);
        }, all);
      });
    };
    clients.get = function (id) {
      var mine = pages.concat(shown).filter(function (c) { return c.id === id; })[0];
      return mine ? Promise.resolve(mine) : get.call(clients, id);
    };
  }

  // In an extension page: what it posts to the worker goes over the link. Nook marks the offscreen document before this runs.
  function workerLink(root) {
    var sw = g.navigator && g.navigator.serviceWorker, proto = g.ServiceWorker && g.ServiceWorker.prototype;
    if (inBackground(root) || !sw || !proto || keep.indexOf(sw) >= 0) return;
    keep.push(sw);
    var offscreen = !!g.__nookOffscreen, post = null, active = null;
    function open() {
      if (post) return post;
      var port = root.runtime.connect({ name: offscreen ? LINK : PAGE_LINK });
      post = link(port, 'p', function (data, ports) {
        var e = new MessageEvent('message', { data: data, ports: ports });
        Object.defineProperty(e, 'source', { value: active });
        sw.dispatchEvent(e);
      });
      port.onDisconnect.addListener(function () { post = null; });
      return post;
    }
    // A page whose extension has been unloaded posts to nobody, as before.
    proto.postMessage = function (data, transfer) { try { open()(data, transfer); } catch (e) {} };
    try { sw.getRegistration().then(function (r) { active = (r && r.active) || null; }, function () {}); } catch (e) {}
    if (!offscreen) return;
    // Nook asks for the link again when a restarted worker looks for its document.
    g.addEventListener('nook-relink', function () { try { open(); } catch (e) {} });
    // WebKit leaves `controller` null in an extension page. Chrome sets it for the offscreen document.
    var controller = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(sw), 'controller');
    if (controller && controller.get) {
      Object.defineProperty(sw, 'controller', { get: function () { return controller.get.call(sw) || active; }, configurable: true });
    }
    try { open(); } catch (e) {}
  }

  // Nobody but the shim listens, under either name of the namespace: the port closes, as with no listener at all.
  function closeUnheard(port) {
    if (!roots.some(function (r) { return r.runtime.onConnect.hasListeners(); })) { try { port.disconnect(); } catch (e) {} }
  }

  // Chrome counts an extension's open pages among its worker's clients. Here each top-level page holds a port to the
  // worker for as long as it shows, and the worker lists it.
  // ponytail: a page that outlives its worker is listed again only once it is next shown.
  function shownPages(root) {
    var event = root.runtime.onConnect, doc = g.document, port = null;
    if (inBackground(root)) {
      // With an offscreen document or a side panel, windowlessTabs has already kept the shim's ports from the
      // extension's listeners.
      if (keep.indexOf(event) < 0) {
        rewire(event, function (f, args) {
          if (isLink(args[0])) return f.nookLink ? f.apply(this, args) : undefined;
          if (!f.nookLink) return f.apply(this, args);
          return void closeUnheard(args[0]);
        });
      }
      workerClients(root);
      return;
    }
    // Given scripts as well as a worker, WebKit runs the scripts as a page, and a page has no clients (measured).
    var background = root.runtime.getManifest().background || {}, worker = background.service_worker && !background.scripts && !background.page;
    if (!BACKGROUND_SHIM || !worker || !doc || g.top !== g || keep.indexOf(doc) >= 0) return;
    keep.push(doc);
    // WebKit loads a popup before it shows it, and the worker may ask in between: a popup counts until it has shown.
    var loading = false;
    try { loading = root.extension.getViews({ type: 'popup' }).indexOf(g) >= 0; } catch (e) {}
    function show(e) {
      var leaving = !!e && e.type === 'pagehide', sw = g.navigator && g.navigator.serviceWorker;
      if (leaving || doc.visibilityState === 'visible') loading = false;
      var visible = !leaving && (loading || doc.visibilityState === 'visible');
      if (visible === !!port) return;
      try {
        if (!visible) { port.postMessage({ nook: 'gone' }); port.disconnect(); port = null; return; }
        port = root.runtime.connect({ name: SHOWN_LINK });
        link(port, 'p', function (data, ports) { if (sw) sw.dispatchEvent(new MessageEvent('message', { data: data, ports: ports })); });
        port.onDisconnect.addListener(function () { port = null; });
      } catch (e) { port = null; }
    }
    doc.addEventListener('visibilitychange', show);
    // A popup that closes is told so here, whether or not it ever counted as visible.
    if (g.addEventListener) { g.addEventListener('pagehide', show); g.addEventListener('pageshow', show); }
    show();
  }

  // What Chrome defines and WebKit lacks in the namespaces both have, and the few namespaces whose absence stops a background script at startup.
  function tables() { return __NOOK_TABLES__; }
  function surface(root) {
    add(root, 'storage.managed', function () {
      return { get: stubFunction('get', {}), set: stubFunction('set'), remove: stubFunction('remove'), clear: stubFunction('clear'),
               getBytesInUse: stubFunction('getBytesInUse', 0), getKeys: stubFunction('getKeys', []), onChanged: inertEvent() };
    });
    if (IDENTITY === 'firefox') {
      add(root, 'runtime.getBrowserInfo', function () {
        return stubFunction('getBrowserInfo', { name: 'Firefox', vendor: 'Mozilla', version: '__FIREFOX_MAJOR__.0', buildID: '20260101000000' });
      });
    }
    // A content script stops here, as in Chrome, and never parses the tables.
    if (!inExtensionOrigin) return;
    var T = tables();
    bridged(root, T);
    shownPages(root);
    Object.keys(T.enums).forEach(function (path) { add(root, path, function () { return T.enums[path]; }); });
    T.events.forEach(function (path) { add(root, path, inertEvent); });
    // A build told it runs in Chrome calls Chrome's functions without asking whether they exist.
    if (IDENTITY !== 'firefox') {
      var replies = {
        'action.getUserSettings': { isOnToolbar: true },
        'action.getBadgeTextColor': [255, 255, 255, 255],
        'cookies.getPartitionKey': {},
        'declarativeNetRequest.getAvailableStaticRuleCount': 30000,
        'declarativeNetRequest.getDisabledRuleIds': [],
        'declarativeNetRequest.testMatchOutcome': { matchedRules: [] },
        'i18n.detectLanguage': { isReliable: false, languages: [] },
        'runtime.requestUpdateCheck': { status: 'no_update' },
        'tabs.getZoomSettings': { mode: 'automatic', scope: 'per-origin', defaultZoomFactor: 1 }
      };
      T.functions.forEach(function (path) { add(root, path, function () { return stubFunction(path.split('.')[1], replies[path]); }); });
    }

    function self() {
      var m = root.runtime.getManifest();
      return { id: root.runtime.id, name: m.name, shortName: m.short_name || m.name, version: m.version, description: m.description || '',
               enabled: true, mayDisable: true, installType: 'normal', type: 'extension', permissions: m.permissions || [], hostPermissions: m.host_permissions || [] };
    }
    var known = {
      management: { getSelf: stubFunction('getSelf', self) },
      // Nothing is shown, and the extension is told so.
      notifications: {
        create: stubFunction('create', function (id) { return typeof id === 'string' ? id : 'nook-' + Date.now(); }),
        getAll: stubFunction('getAll', {}), getPermissionLevel: stubFunction('getPermissionLevel', 'denied')
      }
    };
    Object.keys(T.stubs).forEach(function (name) {
      var def = T.stubs[name];
      add(root, name, function () {
        var o = {};
        def.functions.forEach(function (f) { o[f] = stubFunction(f); });
        def.events.forEach(function (e) { o[e] = inertEvent(); });
        Object.keys(def.enums).forEach(function (e) { o[e] = def.enums[e]; });
        // Read-only settings: each reports a value the extension cannot change.
        Object.keys(def.settings).forEach(function (group) {
          o[group] = {};
          Object.keys(def.settings[group]).forEach(function (s) {
            o[group][s] = { get: stubFunction('get', { value: def.settings[group][s], levelOfControl: 'not_controllable' }),
                            set: stubFunction('set'), clear: stubFunction('clear'), onChange: inertEvent() };
          });
        });
        return Object.assign(o, known[name]);
      });
    });
  }

  // A WebSocket that a service worker can open. In the system WebKit of macOS 27.2 a worker's `new WebSocket(url)` to an
  // address its policy allows never returns (measured): WebKit runs the worker on its process's main run loop, and the
  // socket's channel waits on that same thread (sample: WorkerMainRunLoop::postTaskForMode, constructJSWebSocket1,
  // WebSocket::connect, WorkerThreadableWebSocketChannel, waitWithSTWParticipation, BinarySemaphore::waitUntil). The
  // worker, the offscreen document and the side panel share that process, so the whole extension freezes for good.
  // That cannot be detected without freezing, so a store build's worker always gets this one: one native port per
  // socket, and Nook opens the connection. Without that channel each socket fails as a dropped connection, which is
  // still better than a frozen extension. Pages keep WebKit's, which works there. Remove it once WebKit is repaired.
  var SOCKET_TEXT = { SyntaxError: 'The string did not match the expected pattern.', SecurityError: 'The operation is insecure.',
                      InvalidStateError: 'The object is in an invalid state.', InvalidAccessError: 'The object does not support the operation or argument.' };
  function webSockets() {
    if (!inExtensionOrigin || !(g.clients && g.registration) || typeof g.EventTarget !== 'function' || typeof g.CloseEvent !== 'function') return;
    var CONNECTING = 0, OPEN = 1, CLOSING = 2, CLOSED = 3, states = new WeakMap(), add = EventTarget.prototype.addEventListener,
        remove = EventTarget.prototype.removeEventListener, dispatch = EventTarget.prototype.dispatchEvent;
    function error(name) { return new DOMException(SOCKET_TEXT[name], name); }
    function state(socket) {
      var s = states.get(socket);
      if (!s) throw new TypeError('Can only call WebSocket members on instances of WebSocket');
      return s;
    }
    function utf8(text) { return new TextEncoder().encode(text).length; }
    function wellFormed(text) { text = String(text); return typeof text.toWellFormed === 'function' ? text.toWellFormed() : text; }
    function base64(bytes) {
      var text = '';
      for (var i = 0; i < bytes.length; i += 0x8000) text += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
      return btoa(text);
    }
    function unbase64(text) {
      var raw = atob(text), bytes = new Uint8Array(raw.length);
      for (var i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
      return bytes;
    }
    function fire(socket, event) { dispatch.call(socket, event); }

    function WebSocket(url) {
      if (!new.target) throw new TypeError("Failed to construct 'WebSocket': Please use the 'new' operator.");
      if (!arguments.length) throw new TypeError('Not enough arguments');
      var u, protocols = arguments[1];
      try { u = new URL(String(url), g.location.href); } catch (e) { throw error('SyntaxError'); }
      if (u.protocol === 'http:') u.protocol = 'ws:'; else if (u.protocol === 'https:') u.protocol = 'wss:';
      // A fragment, even an empty one, is refused: href keeps its '#'.
      if ((u.protocol !== 'ws:' && u.protocol !== 'wss:') || u.href.indexOf('#') >= 0) throw error('SyntaxError');
      if (!mayConnect(u)) throw error('SecurityError');
      var list = protocols === undefined ? [] : protocols !== null && typeof protocols === 'object' && typeof protocols[Symbol.iterator] === 'function'
        ? Array.from(protocols, String) : [String(protocols)];
      list.forEach(function (p, i) { if (!/^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$/.test(p) || list.indexOf(p) !== i) throw error('SyntaxError'); });
      var socket = Reflect.construct(EventTarget, [], new.target);
      var s = { url: u.href, origin: u.origin, readyState: CONNECTING, protocol: '', bufferedAmount: 0, binaryType: 'blob',
                queue: [], reading: false, port: null, handlers: {} };
      states.set(socket, s);
      try {
        s.port = connect();
        s.port.onMessage.addListener(function (m) { heard(socket, s, m); });
        s.port.onDisconnect.addListener(function () { s.port = null; ended(socket, s, 1006, '', false); });
        s.port.postMessage({ socket: { url: s.url, protocols: list } });
      } catch (e) {
        // Never inside the constructor: the extension has not added a listener yet.
        setTimeout(function () { ended(socket, s, 1006, '', false); }, 0);
      }
      return socket;
    }

    // What Nook posts on the port: {opened: {protocol}}, {text}, {data: <base64>}, {sent: <bytes>}, last {closed}.
    function heard(socket, s, m) {
      if (!m || s.readyState === CLOSED) return;
      if (m.opened && s.readyState === CONNECTING) {
        s.readyState = OPEN;
        s.protocol = String(m.opened.protocol || '');
        fire(socket, new Event('open'));
      } else if ((typeof m.text === 'string' || typeof m.data === 'string') && s.readyState === OPEN) {
        var data = typeof m.text === 'string' ? m.text : unbase64(m.data);
        if (typeof data !== 'string') data = s.binaryType === 'arraybuffer' ? data.buffer : new Blob([data]);
        fire(socket, new MessageEvent('message', { data: data, origin: s.origin }));
      } else if (typeof m.sent === 'number') {
        s.bufferedAmount = Math.max(0, s.bufferedAmount - m.sent);
      } else if (m.closed) {
        ended(socket, s, Number(m.closed.code) || 1006, String(m.closed.reason || ''), m.closed.wasClean === true);
      }
    }

    function ended(socket, s, code, reason, wasClean) {
      if (s.readyState === CLOSED) return;
      s.readyState = CLOSED;
      s.queue = [];
      if (s.port) { try { s.port.disconnect(); } catch (e) {} s.port = null; }
      if (!wasClean) fire(socket, new Event('error'));
      fire(socket, new CloseEvent('close', { code: code, reason: reason, wasClean: wasClean }));
    }

    // In the order sent: a Blob is read before it leaves, and what was sent after it waits.
    function pump(s) {
      while (s.queue.length && !s.reading && s.port) {
        var item = s.queue[0];
        if (item.blob) {
          s.reading = true;
          item.blob.arrayBuffer().then(function (buffer) { return new Uint8Array(buffer); }, function () { return new Uint8Array(0); }).then(function (bytes) {
            s.reading = false;
            if (s.queue[0] !== item) return;
            s.queue[0] = { bytes: bytes };
            pump(s);
          });
          return;
        }
        s.queue.shift();
        try { s.port.postMessage(item.close ? { close: item.close } : item.bytes ? { data: base64(item.bytes) } : { text: item.text }); } catch (e) {}
      }
    }

    WebSocket.prototype = Object.create(EventTarget.prototype);
    Object.setPrototypeOf(WebSocket, EventTarget);
    Object.defineProperty(WebSocket.prototype, 'constructor', { value: WebSocket, writable: true, configurable: true });
    Object.defineProperty(WebSocket.prototype, Symbol.toStringTag, { value: 'WebSocket', configurable: true });
    ['CONNECTING', 'OPEN', 'CLOSING', 'CLOSED'].forEach(function (name, i) {
      [WebSocket, WebSocket.prototype].forEach(function (o) { Object.defineProperty(o, name, { value: i, enumerable: true }); });
    });
    function member(name, get, set) {
      Object.defineProperty(WebSocket.prototype, name, { get: get, set: set, enumerable: true, configurable: true });
    }
    ['url', 'readyState', 'protocol', 'bufferedAmount'].forEach(function (name) {
      member(name, function () { return state(this)[name]; });
    });
    // ponytail: no Sec-WebSocket-Extensions is reported, so extensions stays empty; report it when one matters.
    member('extensions', function () { state(this); return ''; });
    member('binaryType', function () { return state(this).binaryType; }, function (value) {
      if (value === 'blob' || value === 'arraybuffer') state(this).binaryType = value;
    });
    // An event handler keeps the place among the listeners it took when first set, and null removes it.
    ['open', 'message', 'error', 'close'].forEach(function (type) {
      member('on' + type, function () { var h = state(this).handlers[type]; return h ? h.f : null; }, function (f) {
        var s = state(this), h = s.handlers[type];
        if (typeof f !== 'function') {
          if (h) { remove.call(this, type, h.call); delete s.handlers[type]; }
          return;
        }
        if (h) { h.f = f; return; }
        h = s.handlers[type] = { f: f };
        h.call = function (e) { return h.f.call(this, e); };
        add.call(this, type, h.call);
      });
    });
    WebSocket.prototype.send = function (data) {
      var s = state(this), item;
      if (!arguments.length) throw new TypeError('Not enough arguments');
      if (s.readyState === CONNECTING) throw error('InvalidStateError');
      if (typeof Blob === 'function' && data instanceof Blob) item = { blob: data, size: data.size };
      else if (data instanceof ArrayBuffer) item = { bytes: new Uint8Array(data.slice(0)) };
      else if (ArrayBuffer.isView(data)) item = { bytes: new Uint8Array(data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength)) };
      else item = { text: wellFormed(data) };
      s.bufferedAmount += item.size !== undefined ? item.size : item.bytes ? item.bytes.length : utf8(item.text);
      // Once closing, a message counts and goes nowhere, as in a browser.
      if (s.readyState !== OPEN) return;
      s.queue.push(item);
      pump(s);
    };
    WebSocket.prototype.close = function (code, reason) {
      var s = state(this), frame = {};
      if (code !== undefined) {
        // WebIDL's [Clamp] unsigned short: clamped, then rounded half to even.
        var n = Math.min(Math.max(Number(code) || 0, 0), 65535), whole = Math.floor(n);
        code = n - whole > 0.5 || (n - whole === 0.5 && whole % 2) ? whole + 1 : whole;
        if (code !== 1000 && (code < 3000 || code > 4999)) throw error('InvalidAccessError');
        frame.code = code;
      }
      if (reason !== undefined) {
        frame.reason = wellFormed(reason);
        if (utf8(frame.reason) > 123) throw error('SyntaxError');
      }
      if (s.readyState === CLOSING || s.readyState === CLOSED) return;
      // Before the socket opened Nook drops the connection, and the socket fails as a browser's does.
      s.readyState = CLOSING;
      s.queue.push({ close: frame });
      pump(s);
    };
    Object.defineProperty(g, 'WebSocket', { value: WebSocket, writable: true, configurable: true, enumerable: false });

    // wss: anywhere, ws: to this machine only, and both only where the extension's own policy allows. Nook's socket does
    // not pass through WebKit, which would apply it.
    var LOCAL = ['localhost', '127.0.0.1', '[::1]'], policy;
    function mayConnect(u) {
      if (u.protocol === 'ws:' && LOCAL.indexOf(u.hostname) < 0) return false;
      if (policy === undefined) policy = connectSources();
      return !policy || policy.some(function (source) { return sourceMatches(source, u); });
    }
    // connect-src, else default-src, of content_security_policy.extension_pages; null when neither is there.
    function connectSources() {
      var csp = null, directives = {};
      try { csp = g.chrome.runtime.getManifest().content_security_policy; } catch (e) {}
      var text = csp && typeof csp === 'object' ? csp.extension_pages : null;
      if (typeof text !== 'string') return null;
      text.split(';').forEach(function (directive) {
        var tokens = directive.trim().split(/\s+/), name = tokens.shift().toLowerCase();
        if (name && !directives.hasOwnProperty(name)) directives[name] = tokens.filter(Boolean);
      });
      return directives['connect-src'] || directives['default-src'] || null;
    }
    // CSP3 matches the address the handshake fetches, which is http: for ws: and https: for wss:.
    // ponytail: scheme sources, host sources (a `*.` wildcard, a port, a path), 'self', * and 'none' only; a nonce, a
    // hash or another keyword matches nothing. Read more forms when an extension needs them.
    function sourceMatches(source, u) {
      var scheme = u.protocol === 'wss:' ? 'https' : 'http', own = g.location.protocol.slice(0, -1), lower = source.toLowerCase();
      function schemeMatches(a) { return a === scheme || (a === 'http' && scheme === 'https') || a === 'ws' || (a === 'wss' && scheme === 'https'); }
      if (lower === '*') return true;
      if (lower === "'self'") return u.protocol === g.location.protocol && u.host === g.location.host;
      var only = /^([a-z][a-z0-9+.\-]*):$/.exec(lower);
      if (only) return schemeMatches(only[1]);
      var m = /^(?:([a-z][a-z0-9+.\-]*):\/\/)?(\*|(?:\*\.)?[a-z0-9\-]+(?:\.[a-z0-9\-]+)*)(?::(\d+|\*))?(\/[^?#]*)?$/i.exec(source);
      if (!m || !schemeMatches((m[1] || own).toLowerCase())) return false;
      var host = m[2].toLowerCase(), port = m[3];
      if (host !== '*' && (host.indexOf('*.') === 0 ? u.hostname.slice(-(host.length - 1)) !== host.slice(1) : u.hostname !== host)) return false;
      // No port in the source is the default port only.
      if (port !== '*' && (port === undefined ? u.port !== '' : Number(port) !== Number(u.port || (scheme === 'https' ? 443 : 80)))) return false;
      return pathMatches(m[4] || '', u.pathname);
    }
    // CSP3's path-part match: a path ending in '/' is a prefix, any other the whole path, piece by decoded piece.
    function pathMatches(a, b) {
      if (!a || (a === '/' && !b)) return true;
      var exact = a.charAt(a.length - 1) !== '/', listA = a.split('/'), listB = b.split('/');
      if (listA.length > listB.length || (exact && listA.length !== listB.length)) return false;
      if (!exact) listA.pop();
      function decoded(piece) { try { return decodeURIComponent(piece); } catch (e) { return piece; } }
      return listA.every(function (piece, i) { return decoded(piece) === decoded(listB[i]); });
    }
  }

  // A side panel's frame of one of the extension's own sites, which Nook shows in a view of its own laid over the frame
  // (measured): under Nook's origin WebKit refuses the frame, and under the Chrome origin it blocks the framed page's
  // scripts. The frame stays on its first, empty document. What the extension posts to it and what the site posts
  // back cross through Nook as JSON, ports too. Nook gives its handler to the side panels of store builds only.
  // ponytail: one hosted frame per panel, no ports through ports, a port lives as long as its frame; widen if an
  // extension needs more.
  function hostedFrames() {
    var handlers = g.webkit && g.webkit.messageHandlers, nook = handlers && handlers.nookFrameHost, doc = g.document;
    if (!inExtensionOrigin || !nook || !doc || g.top !== g) return;
    var hosted = null;
    function send(m) { try { nook.postMessage(m); } catch (e) {} }
    function json(v) { try { return JSON.stringify(v); } catch (e) { return undefined; } }
    function originOf(url) { try { var o = new URL(url).origin; return o && o !== 'null' ? o : null; } catch (e) { return null; } }
    function normal(url) { try { var u = new URL(url); u.hash = ''; return u.href; } catch (e) { return null; } }
    function px(v) { return parseFloat(v) || 0; }
    // A message JSON cannot carry is dropped with one warning that names its type; nothing throws into the extension.
    function dropped(message) {
      var type = message && typeof message === 'object' && typeof message.type === 'string' ? message.type : typeof message;
      console.warn('Nook: a message to the hosted frame cannot cross as JSON and was dropped: ' + type);
    }
    function relay(h, port, key) {
      h.ports[key] = port;
      port.onmessage = function (e) {
        var d = json(e.data);
        if (d === undefined) return dropped(e.data);
        if (hosted === h) send({ op: 'port', token: h.token, key: key, data: d });
      };
    }
    // The frame's content box in CSS pixels of the viewport; hidden when it takes no room, gone once it left the page.
    function boxOf(h) {
      var el = h.el, box = { state: 'gone', x: 0, y: 0, width: 0, height: 0 };
      if (!el.isConnected || el.contentWindow !== h.win) return box;
      var r = el.getBoundingClientRect(), cs = g.getComputedStyle(el);
      box.x = r.left + el.clientLeft + px(cs.paddingLeft);
      box.y = r.top + el.clientTop + px(cs.paddingTop);
      box.width = Math.max(0, el.clientWidth - px(cs.paddingLeft) - px(cs.paddingRight));
      box.height = Math.max(0, el.clientHeight - px(cs.paddingTop) - px(cs.paddingBottom));
      box.state = box.width > 0 && box.height > 0 && cs.visibility !== 'hidden' ? 'shown' : 'hidden';
      return box;
    }
    function measure() {
      var h = hosted;
      if (!h) return;
      h.timer = null;
      var box = boxOf(h), last = [box.state, box.x, box.y, box.width, box.height].join(' ');
      if (last === h.last) return;
      h.last = last;
      send({ op: 'box', token: h.token, state: box.state, x: box.x, y: box.y, width: box.width, height: box.height });
      if (box.state === 'gone') unhost();
    }
    // Measured once in the next turn after something that may move the frame: no timer runs while nothing changes.
    function later() { var h = hosted; if (h && !h.timer) h.timer = setTimeout(measure, 0); }
    function watch(h) {
      if (typeof g.ResizeObserver === 'function') {
        var sizes = new g.ResizeObserver(later);
        sizes.observe(h.el);
        if (doc.documentElement) sizes.observe(doc.documentElement);
        h.watchers.push(function () { sizes.disconnect(); });
      }
      if (typeof g.MutationObserver === 'function') {
        var changes = new g.MutationObserver(later);
        changes.observe(doc, { subtree: true, childList: true, attributes: true });
        h.watchers.push(function () { changes.disconnect(); });
      }
      g.addEventListener('resize', later);
      doc.addEventListener('scroll', later, true);
      h.watchers.push(function () { g.removeEventListener('resize', later); doc.removeEventListener('scroll', later, true); });
    }
    function unhost() {
      var h = hosted;
      if (!h) return;
      hosted = null;
      h.restore();
      h.watchers.forEach(function (stop) { try { stop(); } catch (e) {} });
      if (h.timer) clearTimeout(h.timer);
    }
    // Nook asks for the frame of the page that is starting to load `url`, and hosts it when there is one.
    function host(token, url) {
      var want = normal(url), origin = originOf(url), frames = doc.getElementsByTagName('iframe'), el = null;
      for (var i = 0; i < frames.length; i++) {
        if (normal(frames[i].src) !== want) continue;
        // The frame hosted now is taken again only when no other has that address.
        if (!el || (hosted && el === hosted.el)) el = frames[i];
      }
      var win = el && el.contentWindow;
      if (!win || !want || !origin) return null;
      // The same frame again (its address changed): its own postMessage comes back first.
      if (hosted && hosted.el === el) unhost();
      var h = { token: token, el: el, win: win, origin: origin, ports: {}, made: 0, last: '', timer: null, watchers: [] };
      var original = win.postMessage;
      // The frame's own postMessage, to the site with the wrapper as its sender: only for `*` or the site's origin, as
      // the frame's would check; `/` is this page's origin, never the site's.
      function post(message, options) {
        var target = options, transfer = arguments[2];
        if (options && typeof options === 'object') { target = options.targetOrigin; transfer = options.transfer; }
        target = target === undefined ? '/' : String(target);
        if (hosted !== h || (target !== '*' && originOf(target) !== h.origin)) return;
        var data = json(message);
        if (data === undefined) return dropped(message);
        var keys = [];
        (Array.isArray(transfer) ? transfer : []).forEach(function (port) {
          if (!port || typeof port.postMessage !== 'function') return;
          var key = 'p' + h.made++;
          relay(h, port, key);
          keys.push(key);
        });
        send({ op: 'post', token: h.token, data: data, targetOrigin: target, ports: keys });
      }
      try { win.postMessage = post; } catch (e) {}
      // A frame whose document this page cannot reach (a sandbox without allow-same-origin) stays as it is.
      if (win.postMessage !== post) return null;
      unhost();
      // The frame's own empty document paints white under Nook's view until the site has loaded (measured: about 1 s).
      var opacity = el.style.opacity;
      el.style.opacity = '0';
      h.restore = function () {
        try { if (win.postMessage === post) win.postMessage = original; } catch (e) {}
        el.style.opacity = opacity;
      };
      hosted = h;
      watch(h);
      var box = boxOf(h), attributes = {};
      h.last = [box.state, box.x, box.y, box.width, box.height].join(' ');
      ['allow', 'sandbox', 'referrerpolicy', 'name'].forEach(function (k) { var v = el.getAttribute(k); if (v !== null) attributes[k] = v; });
      return Object.assign(attributes, box);
    }
    // What the site posted to its parent, from its frame, with its real origin; ports become this page's.
    function deliver(h, d) {
      var data;
      try { data = JSON.parse(d.data); } catch (e) { return; }
      var ports = (Array.isArray(d.ports) ? d.ports : []).map(function (key) {
        var channel = new MessageChannel();
        relay(h, channel.port1, String(key));
        return channel.port2;
      });
      var event;
      try { event = new MessageEvent('message', { data: data, origin: String(d.origin), source: h.win, ports: ports }); } catch (e) { return; }
      g.dispatchEvent(event);
    }
    g.addEventListener('nook-frame', function (e) {
      var d = e.detail;
      if (!d || typeof d !== 'object') return;
      if (d.op === 'host') {
        try { d.answer = host(String(d.token), String(d.url)); } catch (x) { d.answer = null; }
        return;
      }
      var h = hosted;
      if (!h || d.token !== h.token) return;
      if (d.op === 'message') deliver(h, d);
      else if (d.op === 'port' && h.ports.hasOwnProperty(d.key)) { try { h.ports[d.key].postMessage(JSON.parse(d.data)); } catch (x) {} }
      // Nook could not show it after all: the frame is the page's own again.
      else if (d.op === 'unhost') unhost();
    });
  }

  // Each part stands alone: a failure in one must never stop the extension's own code from loading.
  [identity, globals, imports, blobURLs, hostedFrames].forEach(function (part) { try { part(); } catch (e) {} });
  var roots = g.browser && g.browser !== g.chrome ? [g.chrome, g.browser] : [g.chrome];
  roots.forEach(function (root) {
    // newTabs after surface: tabGroups keeps WebKit's own tabs.get, from before the per-tab pass newTabs adds. external
    // after surface too, which gives onMessageExternal where WebKit has none, and navigations, which gives the
    // webNavigation events WebKit lacks.
    [channel, startup, installed, answers, extensionPages, ownChannel, surface, external, alarms, newTabs, navigations].forEach(function (part) { try { part(root); } catch (e) {} });
  });
  // After the channel, which it rides on.
  try { webSockets(); } catch (e) {}
})();
