// Runs the generated shim against a stand-in for WebKit's extension API, which throws where
// WebKit throws, and checks what the extension's code would then see.
//   node scripts/check-extension-compat.mjs
import assert from 'assert/strict';
import { readFileSync } from 'fs';
import { fileURLToPath } from 'url';
import path from 'path';
import vm from 'vm';

const root = path.dirname(fileURLToPath(new URL('.', import.meta.url)));
const shim = readFileSync(path.join(root, 'Nook/Managers/ExtensionManager/NookExtensionCompat.js'), 'utf8');

// Built inside the context, so its objects share a realm with the shim's as they do in WebKit.
const webkit = `
  function invalid(what, why) { return new Error('Invalid call to ' + what + '(). ' + why); }
  class Navigator {}
  Object.defineProperty(Navigator.prototype, 'userAgent', { get() { return 'Safari'; }, configurable: true });
  globalThis.navigator = new Navigator();
  globalThis.chrome = {
    runtime: { id: KIND === 'page' ? undefined : 'abc', getManifest() { return { name: 'N', version: '1.2' }; } },
    i18n: { getMessage(name) { if (!name) throw invalid('i18n.getMessage', "The 'name' value is invalid, because it cannot be empty."); return 'text:' + name; } },
    storage: { local: { set(items) {
      if (Object.getPrototypeOf(items) !== Object.prototype) throw invalid('storageArea.set', "The 'items' value is invalid, because an object is expected.");
      this.saved = items; return Promise.resolve();
    } } },
  };
  // Nook on the other end of the channel: answers requests, and posts events down any open port.
  globalThis.nook = { requests: [], ports: [], granted: false, document: null, panels: [], post(m) { this.ports.forEach(p => p.deliver(m)); } };
  if (KIND === 'extension') {
    chrome.runtime.getManifest = () => ({ name: 'N', version: '1.2', permissions: PERMISSIONS });
    chrome.runtime.sendNativeMessage = (application, request, callback) => {
      // WebKit sets runtime.lastError for the length of a callback whose message failed.
      if (callback) { nook.raised = request.args[0]; chrome.runtime.lastError = { message: 'Invalid call to runtime.sendNativeMessage(). ' + request.args[0] }; callback(); delete chrome.runtime.lastError; return undefined; }
      nook.requests.push(application + ' ' + request.api + '.' + request.method);
      if (application !== 'com.gstudios.nook.compat') return Promise.reject(new Error('host not found'));
      if (request.api === 'debugger' && globalThis.NOOK_DEBUGGER) return Promise.resolve(NOOK_DEBUGGER.call(request.method, request.args));
      if (request.api === 'tabGroups' && globalThis.NOOK_GROUPS) return Promise.resolve(NOOK_GROUPS.call(request.method, request.args));
      if (request.api === 'downloads' && globalThis.NOOK_DOWNLOADS) return Promise.resolve(NOOK_DOWNLOADS.call(request.method, request.args));
      const key = request.api + '.' + request.method;
      if (key === 'offscreen.createDocument') {
        if (nook.document) return Promise.resolve({ error: 'Only a single offscreen document may be created.' });
        nook.document = { url: 'webkit-extension://abc/' + request.args[0].url, documentId: 'doc-1' };
        return Promise.resolve({ result: null });
      }
      if (key === 'offscreen.document') return Promise.resolve({ result: nook.document });
      if (key === 'offscreen.hasDocument') return Promise.resolve({ result: !!nook.document });
      if (key === 'offscreen.link') return Promise.resolve({ result: false });
      // Every open side panel of the extension. With panels set to null Nook fails the call.
      if (key === 'sidePanel.contexts' && nook.panels) return Promise.resolve({ result: nook.panels });
      if (key === 'notifications.create') return Promise.resolve({ result: typeof request.args[0] === 'string' ? request.args[0] : 'made-up-id' });
      if (key === 'idle.queryState') return Promise.resolve(typeof request.args[0] === 'number' ? { result: 'active' } : { error: 'A detection interval in seconds is required.' });
      if (key === 'nook.nativeMessagingGranted') return Promise.resolve({ result: nook.granted });
      if (key === 'nook.requestNativeMessaging') { nook.granted = true; return Promise.resolve({ result: true }); }
      // What the extension's load was, as Nook says; 'never' is a Nook that does not answer.
      if (key === 'nook.load' && nook.load !== undefined) return nook.load === 'never' ? new Promise(() => {}) : Promise.resolve({ result: nook.load });
      return Promise.resolve({ error: key + ' is not available' });
    };
    chrome.runtime.connectNative = application => {
      const listeners = [];
      const port = { application, posted: [], onMessage: { addListener: f => listeners.push(f) }, onDisconnect: { addListener() {} },
                     postMessage(m) { this.posted.push(m); }, deliver(m) { listeners.forEach(f => f(m)); } };
      nook.ports.push(port);
      return port;
    };
  }
  // An event whose listeners the check can fire, as WebKit would; fireEach gives each listener arguments of its own.
  function liveEvent() {
    const listeners = [];
    return { addListener: f => { listeners.push(f); }, removeListener: f => { listeners.splice(listeners.indexOf(f), 1); },
             hasListener: f => listeners.includes(f), hasListeners: () => listeners.length > 0, fire: (...args) => listeners.map(f => f(...args)),
             fireEach: make => listeners.slice().map(f => f(...make())), count: () => listeners.length };
  }
  // A port as WebKit hands one to an onConnect listener, each listener its own (measured). Its events have
  // addListener, removeListener and hasListener only, and keep a function once, as Chrome's do. Its sender is a fresh copy
  // on each read, of a configurable property. disconnect() fires its own onDisconnect, once, and postMessage then throws.
  function webkitPort(name, url, tab) {
    const event = () => { const e = liveEvent(), add = e.addListener; delete e.hasListeners; e.addListener = f => { if (!e.hasListener(f)) add(f); }; return e; };
    const port = { name, closed: 0, posted: [], onMessage: event(), onDisconnect: event(),
      disconnect() { if (this !== port) throw new TypeError('Illegal invocation'); if (this.closed++ === 0) port.onDisconnect.fire(port); },
      postMessage(m) { if (this !== port) throw new TypeError('Illegal invocation'); if (this.closed) throw invalid('port.postMessage', 'The port is disconnected.'); this.posted.push(m); } };
    Object.defineProperty(port, 'sender', { get() { return { url, origin: 'webkit-extension://abc', tab: Object.assign({}, tab) }; }, configurable: true });
    globalThis.lastPort = port;
    (globalThis.webkitPorts = globalThis.webkitPorts || []).push(port);
    return [port];
  }
  chrome.runtime.onMessage = liveEvent();
  chrome.runtime.onConnect = liveEvent();
  if (KIND === 'extension') chrome.runtime.onMessageExternal = liveEvent();
  // WebKit's patterns have no port: one that names a port is refused, as one with no scheme is.
  const refused = p => typeof p !== 'string' || !p.includes('://') || p.split('://')[1].split('/')[0].includes(':');
  if (KIND === 'extension') Object.assign(chrome, {
    scripting: { registerContentScripts(scripts) {
      for (const s of scripts) for (const m of s.matches || []) if (refused(m)) return Promise.reject(invalid('scripting.registerContentScripts', "Script with ID '" + s.id + "' has an invalid match pattern '" + m + "'."));
      this.registered = scripts; return Promise.resolve();
    } },
    webNavigation: {}, action: {},
    tabs: { onCreated: liveEvent(), onUpdated: liveEvent(), onRemoved: liveEvent(), query(query) {
      for (const u of [].concat((query && query.url) || [])) if (refused(u)) throw invalid('tabs.query', "The 'url' value is invalid, because '" + u + "' is not a valid pattern.");
      const tabs = Promise.resolve(globalThis.TABS || []), cb = arguments[arguments.length - 1];
      return typeof cb === 'function' ? void tabs.then(cb) : tabs;
    } },
    permissions: {
      contains(query) {
        for (const p of query.permissions || []) if (p !== 'tabs' && p !== 'nativeMessaging') throw invalid('permissions.contains', "The 'permissions' value is invalid, because '" + p + "' is not a valid permission.");
        for (const o of query.origins || []) if (refused(o)) throw invalid('permissions.contains', "The 'origins' value is invalid, because '" + o + "' is not a valid pattern.");
        this.asked = query.origins;
        return Promise.resolve(true);
      },
      getAll() { return Promise.resolve({ permissions: ['tabs', 'nativeMessaging'], origins: [] }); },
      request(query) { return Promise.resolve(true); },
      remove(query) { return Promise.resolve(true); },
    },
    contextMenus: { made: [], create(props) {
      for (const c of props.contexts || []) if (!['all', 'page', 'link', 'action'].includes(c)) throw invalid('menus.create', "The 'contexts' value is invalid, because '" + c + "' is not a valid context.");
      this.made.push(props.contexts.join('+')); return props.id;
    } },
    webRequest: { onBeforeRequest: { addListener(listener, filter) {
      for (const u of filter.urls) if (/^wss?:/.test(u)) throw invalid('addListener', "The 'urls' value is invalid, because '" + u + "' is an invalid match pattern.");
      this.urls = filter.urls;
    } } },
    declarativeNetRequest: { calls: 0, updateSessionRules(options) {
      this.calls++;
      // WebKit knows these header names (measured) and refuses a rule that names any other, in either list.
      const known = ['user-agent', 'authorization', 'accept-language', 'cookie', 'origin', 'referer'];
      const unknown = r => [].concat((r.action && r.action.requestHeaders) || [], (r.action && r.action.responseHeaders) || [])
          .map(h => h.header).find(h => !known.includes(h.toLowerCase()));
      const i = options.addRules.findIndex(r => r.bad || unknown(r));
      if (i >= 0) return Promise.reject(invalid('declarativeNetRequest.updateSessionRules', "The 'addRules' value is invalid, because an error with rule at index " + i + ': Rule with id ' + options.addRules[i].id + ' is invalid.' +
          (unknown(options.addRules[i]) ? ' The header \`' + unknown(options.addRules[i]) + '\` is not recognized.' : '')));
      this.rules = options.addRules; return Promise.resolve();
    } },
  });
  globalThis.browser = chrome;
`;

function load(identity, kind = 'extension', { permissions = [], ownsChannel = false, globals = {}, before = '', empty = null, backgroundShim = true } = {}) {
    const location = kind === 'extension' ? { protocol: 'webkit-extension:', host: 'abc', href: 'webkit-extension://abc/sw.js' }
                                          : { protocol: 'https:', host: 'site.test', href: 'https://site.test/' };
    const context = vm.createContext({ KIND: kind, PERMISSIONS: permissions, location, setTimeout, clearTimeout, URL, console: { warn() {}, error() {} }, ...globals });
    vm.runInContext(webkit, context);
    vm.runInContext(before, context);
    // The patcher writes the list of empty scripts as a string holding JSON. A shim it never touched has none.
    const listed = empty ? shim.replace("'__NOOK_EMPTY_SCRIPTS__'", JSON.stringify(JSON.stringify(empty))) : shim;
    vm.runInContext(listed.replace('__NOOK_IDENTITY__', identity).replace('__NOOK_OWNS_CHANNEL__', String(ownsChannel))
        .replace('__NOOK_BACKGROUND_SHIM__', String(backgroundShim)), context);
    return { context, run: code => vm.runInContext(code, context) };
}

// The extension's own pages and worker, as a Chrome store build.
const { context, run } = load('chrome');
assert.match(run('navigator.userAgent'), / Chrome\/\d+\./);
assert.equal(run('navigator.userAgentData.brands[1].brand'), 'Google Chrome');
assert.equal(run('typeof requestIdleCallback'), 'function');

assert.equal(await run(`chrome.permissions.contains({ permissions: ['bookmarks'] })`), false);
assert.equal(await run(`chrome.permissions.contains({ permissions: ['tabs'] })`), true);
assert.equal(await run(`new Promise(done => chrome.permissions.contains({ permissions: ['tabs', 'offscreen'] }, done))`), false);

// An address pattern with a port, which Chrome takes and WebKit refuses, is asked again without it.
assert.equal(await run(`chrome.permissions.contains({ origins: ['http://localhost:8080/*', 'https://example.com/*', '*://*.example.org:*/*'] })`), true);
assert.equal(run(`JSON.stringify(chrome.permissions.asked)`), '["http://localhost/*","https://example.com/*","*://*.example.org/*"]');
// Both of WebKit's refusals in one call, each in its turn.
assert.equal(await run(`chrome.permissions.contains({ permissions: ['bookmarks'], origins: ['http://localhost:*/*'] })`), false);
// A pattern that is wrong for another reason is still an error.
await assert.rejects(async () => run(`chrome.permissions.contains({ origins: ['nonsense'] })`), /not a valid pattern/);
// A tab search keeps to the port that was asked for, since WebKit's pattern matches them all.
run(`globalThis.TABS = [{ id: 1, url: 'http://localhost:8080/a' }, { id: 2, url: 'http://localhost:3000/b' }, { id: 3, url: 'http://localhost/c' }]`);
const found = code => run(`(${code}).then(tabs => tabs.map(t => t.id).join())`);
assert.equal(await found(`chrome.tabs.query({ url: 'http://localhost:8080/*' })`), '1');
assert.equal(await found(`chrome.tabs.query({ url: ['http://localhost:80/*', 'http://localhost:3000/*'] })`), '2,3');
assert.equal(await found(`chrome.tabs.query({ url: 'http://localhost:*/*' })`), '1,2,3');
assert.equal(await found(`chrome.tabs.query({ url: 'http://localhost/*' })`), '1,2,3');
assert.equal(await found(`new Promise(done => chrome.tabs.query({ url: 'http://localhost:3000/*' }, done))`), '2');
assert.throws(() => run(`chrome.tabs.query({ url: 'nonsense' })`), /not a valid pattern/);
run(`globalThis.TABS = undefined`);
// A content script registered for one port is registered for the host.
await run(`chrome.scripting.registerContentScripts([{ id: 'a', matches: ['http://localhost:3000/*', 'https://example.com/*'], js: ['a.js'] }])`);
assert.equal(run(`JSON.stringify(chrome.scripting.registered[0].matches)`), '["http://localhost/*","https://example.com/*"]');
await assert.rejects(async () => run(`chrome.scripting.registerContentScripts([{ id: 'b', matches: ['nonsense'], js: ['a.js'] }])`), /invalid match pattern/);

assert.equal(run(`chrome.i18n.getMessage('')`), '');
assert.equal(run(`chrome.i18n.getMessage('title')`), 'text:title');

await run(`chrome.storage.local.set(new (class State { constructor() { this.a = 1; } })())`);
assert.equal(run('JSON.stringify(chrome.storage.local.saved)'), '{"a":1}');
assert.equal(run('Object.getPrototypeOf(chrome.storage.local.saved) === Object.prototype'), true);

run(`chrome.webRequest.onBeforeRequest.addListener(() => {}, { urls: ['ws://*/*', 'https://a.example/*', 'wss://*/*'] })`);
assert.equal(run('chrome.webRequest.onBeforeRequest.urls.join()'), 'https://a.example/*');
run(`chrome.webRequest.onBeforeRequest.urls = null; chrome.webRequest.onBeforeRequest.addListener(() => {}, { urls: ['ws://*/*'] })`);
assert.equal(run('chrome.webRequest.onBeforeRequest.urls'), null);

// One rejected rule leaves the batch; the rest goes in.
await run(`chrome.declarativeNetRequest.updateSessionRules({ addRules: [{ id: 1 }, { id: 2, bad: true }, { id: 3 }] })`);
assert.equal(run('chrome.declarativeNetRequest.rules.map(r => r.id).join()'), '1,3');
// Hundreds of rejected rules cost a bounded number of calls, then the kinds WebKit rejects most go at once.
run('chrome.declarativeNetRequest.calls = 0');
await run(`chrome.declarativeNetRequest.updateSessionRules({ addRules: Array.from({ length: 500 }, (_, i) =>
    i % 2 ? { id: i, bad: true, condition: { regexFilter: 'x' } } : { id: i }) })`);
assert.ok(run('chrome.declarativeNetRequest.calls') <= 43, 'retries are capped');
assert.equal(run('chrome.declarativeNetRequest.rules.length'), 250);
assert.equal(await run(`new Promise(done => chrome.declarativeNetRequest.updateSessionRules({ addRules: [{ id: 9, bad: true }] }, () => done('called')))`), 'called');
// headerRuleKeepsKnownHeaders: a header WebKit does not know leaves its rule, and the rule keeps the headers WebKit knows.
// Claude 1.0.109 sets User-Agent and anthropic-client-platform in one rule.
const headers = 'rs => JSON.stringify(rs.map(r => [r.id, ...["requestHeaders", "responseHeaders"].map(k => r.action && r.action[k] && r.action[k].map(h => h.header))]))';
// The warning names the headers taken out of the rules that stay.
run(`globalThis.warned = []; console.warn = (...parts) => warned.push(parts.join(' '))`);
run(`globalThis.claudeRule = { id: 1, action: { type: 'modifyHeaders', requestHeaders: [{ header: 'User-Agent', operation: 'set', value: 'Chrome' },
  { header: 'anthropic-client-platform', operation: 'set', value: 'extension' }] }, condition: { urlFilter: '|https://claude.ai/' } }`);
await run(`chrome.declarativeNetRequest.updateSessionRules({ addRules: [claudeRule, { id: 2 }] })`);
assert.equal(run(`(${headers})(chrome.declarativeNetRequest.rules)`), '[[1,["User-Agent"],null],[2,null,null]]');
// The extension's rule is its own, and stays as it gave it.
assert.equal(run('claudeRule.action.requestHeaders.length'), 2);
assert.equal(run('warned.pop()'), '[Nook] declarativeNetRequest.updateSessionRules: headers left out of the rules kept, WebKit does not know them: anthropic-client-platform');
// headerRuleWithOnlyUnknownHeadersDropped: a rule left with no header in either list leaves the batch; a rule with several
// unknown headers keeps its known one; a good rule stays.
await run(`chrome.declarativeNetRequest.updateSessionRules({ addRules: [
  { id: 3, action: { type: 'modifyHeaders', requestHeaders: [{ header: 'x-a', operation: 'set', value: '1' }], responseHeaders: [{ header: 'x-b', operation: 'remove' }] } },
  { id: 4, action: { type: 'modifyHeaders', requestHeaders: [{ header: 'x-c', operation: 'remove' }, { header: 'Origin', operation: 'remove' }],
                     responseHeaders: [{ header: 'x-d', operation: 'remove' }] } },
  { id: 5 }] })`);
assert.equal(run(`(${headers})(chrome.declarativeNetRequest.rules)`), '[[4,["Origin"],null],[5,null,null]]');
assert.equal(run('warned.pop()'), '[Nook] declarativeNetRequest.updateSessionRules: 1 rules left out, WebKit does not support them; headers left out of the rules kept, WebKit does not know them: x-c, x-d');

// Enums and events Chrome defines, added where the namespace exists and only there.
assert.equal(run('chrome.runtime.OnInstalledReason.INSTALL'), 'install');
assert.equal(run('chrome.scripting.ExecutionWorld.ISOLATED'), 'ISOLATED');
assert.equal(run('typeof chrome.runtime.onUpdateAvailable.addListener'), 'function');
assert.equal(run('typeof chrome.webNavigation.onHistoryStateUpdated.addListener'), 'function');
assert.equal(run('chrome.windows'), undefined);
// A Chrome build also gets Chrome's functions in those namespaces.
assert.equal((await run('chrome.action.getUserSettings()')).isOnToolbar, true);
assert.equal(JSON.stringify(await run('chrome.runtime.getContexts({})')), '[]');
assert.equal(JSON.stringify(await run('chrome.storage.managed.get()')), '{}');

// The stubbed namespaces are plain objects with every member; the rest stay undefined.
assert.equal(run(`'create' in chrome.notifications && 'onButtonClicked' in chrome.notifications`), true);
assert.equal(run(`chrome.notifications.onClicked.addListener(() => {})`), undefined);
assert.equal(await run('chrome.notifications.getPermissionLevel()'), 'denied');
assert.equal(await run(`chrome.notifications.create('id-1', {})`), 'id-1');
assert.equal((await run('chrome.management.getSelf()')).name, 'N');
assert.equal((await run('chrome.privacy.services.passwordSavingEnabled.get({})')).levelOfControl, 'not_controllable');
assert.equal(run('chrome.privacy.IPHandlingPolicy.DEFAULT'), 'default');
for (const absent of ['offscreen', 'sidePanel', 'identity', 'downloads', 'idle']) {
    assert.equal(run(`chrome.${absent}`), undefined, `${absent} is not stubbed`);
}

// A menu for the toolbar button under its MV2 name goes in under the name WebKit knows, and an unknown context is left out.
assert.equal(run(`chrome.contextMenus.create({ id: 'a', title: 't', contexts: ['browser_action', 'page'] })`), 'a');
assert.equal(run(`chrome.contextMenus.create({ id: 'b', title: 't', contexts: ['page_action', 'action', 'launcher'] })`), 'b');
assert.equal(run(`chrome.contextMenus.create({ id: 'c', title: 't', contexts: ['launcher'] })`), 'c');
assert.equal(run(`chrome.contextMenus.made.join()`), 'page+action,action');
// Any other failure is the extension's to see.
assert.throws(() => run(`chrome.contextMenus.create({ id: 'd', title: 't', contexts: 5 })`), /not iterable/);

// Every patched namespace object is held, or WebKit rebuilds it bare.
assert.ok(run('__nookCompat.includes(chrome.scripting) && __nookCompat.includes(chrome.permissions)'));
// A second copy of the shim in the same context does nothing.
const held = run('__nookCompat.length');
vm.runInContext(shim.replace('__NOOK_IDENTITY__', 'firefox'), context);
assert.equal(run('__nookCompat.length'), held);
assert.match(run('navigator.userAgent'), / Chrome\//);

// A Firefox add-on is told it runs in Firefox.
const firefox = load('firefox');
assert.match(firefox.run('navigator.userAgent'), / Firefox\/\d+/);
assert.equal(firefox.run('navigator.userAgentData'), undefined);
assert.equal((await firefox.run('browser.runtime.getBrowserInfo()')).name, 'Firefox');
assert.equal(firefox.run('browser.runtime.getContexts'), undefined);

// A content script gets the identity and the answers, and no namespace Chrome would not give it.
const content = load('chrome', 'content');
assert.match(content.run('navigator.userAgent'), / Chrome\//);
assert.equal(content.run(`chrome.i18n.getMessage('')`), '');
assert.equal(content.run('chrome.notifications'), undefined);
assert.equal(content.run('chrome.runtime.OnInstalledReason'), undefined);

// In a page's own world there is no extension, and the shim leaves everything alone.
const page = load('chrome', 'page');
assert.equal(page.run('navigator.userAgent'), 'Safari');
assert.equal(page.run('typeof __nookCompat'), 'undefined');

// The native bridge. An API exists only for an extension whose manifest asks for it.
assert.equal(run('chrome.offscreen'), undefined);
const bridged = load('chrome', 'extension', { permissions: ['offscreen', 'nativeMessaging'], ownsChannel: true });
assert.equal(bridged.run(`typeof chrome.offscreen.createDocument + ' ' + chrome.offscreen.Reason.DOM_PARSER`), 'function DOM_PARSER');
assert.equal(await bridged.run(`chrome.offscreen.createDocument({ url: 'off.html', reasons: ['DOM_PARSER'], justification: 'x' })`), undefined);
assert.equal(await bridged.run('chrome.offscreen.hasDocument()'), true);
// A failure is a rejection, or runtime.lastError for the length of a callback.
await assert.rejects(bridged.run(`chrome.offscreen.createDocument({ url: 'off.html', reasons: ['DOM_PARSER'] })`), /Only a single offscreen document/);
assert.equal(await bridged.run(`new Promise(done => chrome.offscreen.createDocument({ url: 'off.html', reasons: ['BLOBS'] }, () => done(chrome.runtime.lastError.message)))`),
             'Invalid call to runtime.sendNativeMessage(). Only a single offscreen document may be created.');
assert.equal(bridged.run('chrome.runtime.lastError'), undefined);
// runtime.getContexts answers for the offscreen document, and honours the filter.
const contexts = await bridged.run(`chrome.runtime.getContexts({ contextTypes: ['OFFSCREEN_DOCUMENT'] })`);
assert.equal(contexts.length, 1);
assert.equal(contexts[0].documentUrl, 'webkit-extension://abc/off.html');
assert.equal(contexts[0].documentOrigin, 'webkit-extension://abc');
assert.equal((await bridged.run(`chrome.runtime.getContexts({ contextTypes: ['TAB'] })`)).length, 0);
assert.equal((await bridged.run(`chrome.runtime.getContexts({ documentUrls: ['webkit-extension://abc/other.html'] })`)).length, 0);
// The offscreen document is a tab only to WebKit. The extension hears nothing of a tab in no window,
// and a message from the document carries no sender.tab, as in Chrome.
bridged.run(`globalThis.seen = [];
  globalThis.onCreated = t => seen.push('created ' + t.id); chrome.tabs.onCreated.addListener(onCreated);
  chrome.tabs.onUpdated.addListener((id, change, t) => seen.push('updated ' + id));
  chrome.tabs.onRemoved.addListener((id, info) => seen.push('removed ' + id));
  chrome.runtime.onMessage.addListener((m, sender, reply) => { seen.push(m + ' tab:' + (sender.tab ? sender.tab.id : 'none')); return m === 'async'; });`);
bridged.run(`chrome.tabs.onCreated.fire({ id: 1, windowId: 7 }); chrome.tabs.onCreated.fire({ id: 2, windowId: -1 });
  chrome.tabs.onUpdated.fire(1, {}, { id: 1, windowId: 7 }); chrome.tabs.onUpdated.fire(2, {}, { id: 2, windowId: -1 });
  chrome.tabs.onRemoved.fire(1, { windowId: 7 }); chrome.tabs.onRemoved.fire(2, { windowId: -1 });`);
assert.equal(bridged.run('seen.join()'), 'created 1,updated 1,removed 1');
assert.equal(bridged.run(`JSON.stringify(chrome.runtime.onMessage.fire('page', { tab: { id: 1, windowId: 7 } }, () => {}))`), '[false]');
assert.equal(bridged.run(`JSON.stringify(chrome.runtime.onMessage.fire('async', { url: 'x', tab: { id: 2, windowId: -1 } }, () => {}))`), '[true]');
assert.equal(bridged.run('seen.slice(3).join()'), 'page tab:1,async tab:none');
// A listener is added once, is found again, and comes off.
assert.equal(bridged.run(`chrome.tabs.onCreated.addListener(onCreated); chrome.tabs.onCreated.count() + ' ' + chrome.tabs.onCreated.hasListener(onCreated)`), '1 true');
assert.equal(bridged.run(`chrome.tabs.onCreated.removeListener(onCreated); chrome.tabs.onCreated.count() + ' ' + chrome.tabs.onCreated.hasListener(onCreated)`), '0 false');
// An extension without the offscreen API hears every tab WebKit tells it of.
assert.equal(run(`globalThis.windowless = []; chrome.tabs.onCreated.addListener(t => windowless.push(t.id)); chrome.tabs.onCreated.fire({ id: 2, windowId: -1 }); windowless.join()`), '2');

// Every request went to Nook's own application and nowhere else.
assert.ok(bridged.run('nook.requests.length > 0 && nook.requests.every(r => r.startsWith("com.gstudios.nook.compat "))'));

// nativeMessaging is in the manifest only as Nook's channel, so the extension is told it has none.
assert.equal(JSON.stringify((await bridged.run('chrome.permissions.getAll()')).permissions), '["tabs"]');
assert.equal(await bridged.run(`chrome.permissions.contains({ permissions: ['nativeMessaging'] })`), false);
assert.equal(await bridged.run(`chrome.permissions.contains({ permissions: ['tabs'] })`), true);
// Once the person grants it through Nook, it shows.
assert.equal(await bridged.run(`chrome.permissions.request({ permissions: ['nativeMessaging', 'tabs'] })`), true);
assert.equal(await bridged.run(`chrome.permissions.contains({ permissions: ['nativeMessaging'] })`), true);
assert.equal(JSON.stringify((await bridged.run('chrome.permissions.getAll()')).permissions), '["tabs","nativeMessaging"]');
// An extension that declared nativeMessaging itself is not second-guessed.
const own = load('chrome', 'extension', { permissions: ['offscreen', 'nativeMessaging'], ownsChannel: false });
assert.equal(JSON.stringify((await own.run('chrome.permissions.getAll()')).permissions), '["tabs","nativeMessaging"]');
assert.ok(own.run('nook.requests.length === 0'));

// windowlessSenderUnderChromeScheme: a side panel's own address reaches a Chrome build under Chrome's
// scheme, on a message and on a port, from the first event: Nook marks the offscreen document's hidden tab pinned, and a
// panel's not. The offscreen document keeps WebKit's address; another address, and a page in a window, keep theirs.
// The realms have Claude's manifest shape: no side_panel key, the panel opened with a per-tab path.
const PANEL_URL = 'webkit-extension://abc/sidepanel.html?tabId=3', OFFSCREEN_URL = 'webkit-extension://abc/offscreen.html';
const windowlessRealm = (permissions, before = '') => {
    const realm = load('chrome', 'extension', { permissions, globals: { EventTarget, MessageEvent, MessageChannel }, before });
    realm.run(`globalThis.urls = []; chrome.runtime.onMessage.addListener((m, sender) => { urls.push(sender.url + ' ' + sender.origin + ' tab:' + sender.tab); });
      chrome.runtime.onConnect.addListener(port => urls.push('port ' + port.sender.url + ' tab:' + port.sender.tab));`);
    return realm;
};
// The tab WebKit gives a sender of each kind, as Nook's hidden tabs describe themselves.
const windowlessTab = pinned => `{ id: ${pinned ? 5 : 6}, windowId: -1, pinned: ${pinned} }`;
const windowlessSend = (realm, kind) => {
    const [url, tab] = kind === 'panel' ? [PANEL_URL, windowlessTab(false)] : [OFFSCREEN_URL, windowlessTab(true)];
    realm.run(`chrome.runtime.onConnect.fireEach(() => webkitPort('${kind}', '${url}', ${tab}));
      chrome.runtime.onMessage.fire('m', { url: '${url}', origin: 'webkit-extension://abc', tab: ${tab} }, () => {});`);
    return realm.run('urls.splice(0)').join('\n');
};
const panelSenders = 'port chrome-extension://abc/sidepanel.html?tabId=3 tab:undefined\nchrome-extension://abc/sidepanel.html?tabId=3 chrome-extension://abc tab:undefined';
// WebKit gives each listener a port of its own, so each gets a proxy of its own, whose methods act on its own port.
const portsRealm = windowlessRealm(['offscreen', 'sidePanel']);
portsRealm.run(`globalThis.heardPorts = []; chrome.runtime.onConnect.addListener(p => heardPorts.push(p)); chrome.runtime.onConnect.addListener(p => heardPorts.push(p));`);
windowlessSend(portsRealm, 'panel');
assert.equal(portsRealm.run(`heardPorts[0] !== heardPorts[1] && heardPorts.every(p => p.name === 'panel' && p.sender === p.sender && p.sender.tab === undefined)`), true);
portsRealm.run('heardPorts[0].disconnect()');
assert.equal(portsRealm.run('webkitPorts.slice(-2).map(p => p.closed).join()'), '1,0');
// sidePanelPortIsOneObject: through the port onConnect gave, onMessage and onDisconnect listeners get that
// same port, whose sender is renamed and has no tab; removeListener and hasListener find the functions the extension
// passed; a listener added twice reaches WebKit's event as the same function twice; a set keyed by the port empties when
// it disconnects. WebKit passes its own port to these listeners (lastPort here).
const onePort = windowlessRealm(['offscreen', 'sidePanel']);
onePort.run(`globalThis.onePort = { got: [], ports: new Set() };
  chrome.runtime.onConnect.addListener(p => {
    onePort.port = p; onePort.ports.add(p);
    onePort.a = (m, q) => onePort.got.push('a ' + m + ' ' + (q === p) + ' ' + q.sender.url + ' ' + q.sender.tab);
    onePort.b = (m, q) => onePort.got.push('b ' + m + ' ' + (q === p));
    p.onMessage.addListener(onePort.a);
    p.onMessage.addListener(onePort.b);
    p.onDisconnect.addListener(q => { onePort.got.push('gone ' + (q === p) + ' ' + q.sender.url); onePort.ports.delete(q); });
  });`);
windowlessSend(onePort, 'panel');
onePort.run(`lastPort.onMessage.fire('one', lastPort)`);
assert.equal(onePort.run(`onePort.got.splice(0).join('|')`), 'a one true chrome-extension://abc/sidepanel.html?tabId=3 undefined|b one true');
assert.equal(onePort.run(`onePort.port.onMessage.hasListener(onePort.a) + ' ' + onePort.port.onMessage.hasListener(() => {})`), 'true false');
onePort.run(`onePort.port.onMessage.removeListener(onePort.a)`);
assert.equal(onePort.run(`onePort.port.onMessage.hasListener(onePort.a) + ' ' + onePort.port.onMessage.hasListener(onePort.b)`), 'false true');
onePort.run(`lastPort.onMessage.fire('two', lastPort)`);
assert.equal(onePort.run(`onePort.got.splice(0).join('|')`), 'b two true');
// Added again, it reaches WebKit's event as the same function, which keeps it once.
onePort.run(`onePort.port.onMessage.addListener(onePort.b)`);
assert.equal(onePort.run(`lastPort.onMessage.count()`), 1);
onePort.run(`lastPort.onDisconnect.fire(lastPort)`);
assert.equal(onePort.run(`onePort.got.splice(0).join('|') + ' ' + onePort.ports.size`), 'gone true chrome-extension://abc/sidepanel.html?tabId=3 0');
// Anything but a function reaches WebKit's event as given, for WebKit to refuse; members read through.
onePort.run(`onePort.port.onMessage.addListener('not a function')`);
assert.equal(onePort.run(`lastPort.onMessage.count() + ' ' + lastPort.onMessage.hasListener('not a function')`), '2 true');
// The port's events have WebKit's members and no other, and reflection reads what the port answers.
assert.equal(onePort.run(`onePort.port.name + ' ' + ['onMessage', 'onDisconnect'].map(e => ['addListener', 'hasListener', 'removeListener', 'hasListeners'].map(k => typeof onePort.port[e][k])).join()`),
             'panel function,function,function,undefined,function,function,function,undefined');
assert.equal(onePort.run(`['sender', 'onMessage', 'onDisconnect'].map(k => Object.getOwnPropertyDescriptor(onePort.port, k).value === onePort.port[k]).join()`), 'true,true,true');
assert.equal(onePort.run(`Object.getOwnPropertyDescriptor(onePort.port, 'sender').value.url + ' ' + Object.getOwnPropertyDescriptor(onePort.port, 'name').value`),
             'chrome-extension://abc/sidepanel.html?tabId=3 panel');
// sidePanelPortsEndWithTheirTab: WebKit tells neither end of a port that the other went. When Nook ends a
// side panel's or the offscreen document's tab, every port that came from it disconnects at this end: its onDisconnect
// listeners fire once, with the port, and its postMessage then throws as a disconnected port's does. A port the extension
// disconnected itself fires nothing, there as in Chrome; WebKit's own event, should it come, fires nothing twice; a port
// of another tab, or of a tab in a window, is left as it is. The extension never hears of the windowless tab itself.
const tabPorts = windowlessRealm(['offscreen', 'sidePanel']);
tabPorts.run(`globalThis.tabPorts = { got: [], ports: {} };
  chrome.tabs.onRemoved.addListener(id => tabPorts.got.push('extension heard tab ' + id));
  chrome.runtime.onConnect.addListener(p => {
    tabPorts.ports[p.name] = p;
    p.onDisconnect.addListener(q => tabPorts.got.push('gone ' + p.name + ' ' + (q === p)));
    p.onDisconnect.addListener(q => tabPorts.got.push('also ' + p.name));
  });`);
const openPort = (name, tab, url = PANEL_URL) => tabPorts.run(`chrome.runtime.onConnect.fireEach(() => webkitPort('${name}', '${url}', ${tab})); webkitPorts.slice(-1)[0]`);
const removeTab = (id, windowId = -1) => { tabPorts.run(`chrome.tabs.onRemoved.fire(${id}, { windowId: ${windowId}, isWindowClosing: false })`); return tabPorts.run(`tabPorts.got.splice(0).join('|')`); };
// The shim listens for tabs only once such a port came: an extension that never has one is not woken by every tab.
assert.equal(tabPorts.run('chrome.tabs.onRemoved.count()'), 1);
openPort('panel', windowlessTab(false));
assert.equal(tabPorts.run('chrome.tabs.onRemoved.count()'), 2);
openPort('self', windowlessTab(false));
openPort('offscreen', windowlessTab(true), OFFSCREEN_URL);
openPort('other', '{ id: 8, windowId: -1, pinned: false }');
const windowPort = openPort('window', '{ id: 1, windowId: 7, pinned: false }', 'webkit-extension://abc/tab.html');
tabPorts.run(`tabPorts.ports.self.disconnect()`);
assert.equal(tabPorts.run(`tabPorts.got.splice(0).join('|')`), '');
assert.equal(removeTab(6), 'gone panel true|also panel');
assert.match(tabPorts.run(`try { tabPorts.ports.panel.postMessage('x'); 'posted'; } catch (e) { e.message; }`), /The port is disconnected\.$/);
tabPorts.run(`tabPorts.ports.other.postMessage('still')`);
assert.equal(removeTab(6) + tabPorts.run(`webkitPorts.filter(p => p.name === 'panel').map(p => (p.onDisconnect.fire(p), p.closed)).join()`) + tabPorts.run(`tabPorts.got.join('|')`), '1,1');
assert.equal(removeTab(5), 'gone offscreen true|also offscreen');
assert.equal(removeTab(1, 7) + ' ' + windowPort.closed, 'extension heard tab 1 0');
assert.equal(removeTab(8), 'gone other true|also other');
const offscreenSenders = `port ${OFFSCREEN_URL} tab:undefined\n${OFFSCREEN_URL} webkit-extension://abc tab:undefined`;
const workerGlobals = `globalThis.registration = {}; globalThis.clients = { matchAll: () => Promise.resolve([]), get: () => Promise.resolve(undefined) };`;
// A worker that starts on its panel's port and message: renamed at once, and no question to Nook.
const wokenByPanel = windowlessRealm(['offscreen', 'sidePanel'], workerGlobals);
assert.equal(windowlessSend(wokenByPanel, 'panel'), panelSenders);
assert.equal(wokenByPanel.run(`nook.requests.filter(r => r.endsWith('offscreen.document')).length`), 0);
// One that starts on the offscreen document's: kept.
const wokenByOffscreen = windowlessRealm(['offscreen', 'sidePanel'], workerGlobals);
assert.equal(windowlessSend(wokenByOffscreen, 'offscreen'), offscreenSenders);
// Both kinds in one extension, in either order, and in a page of it.
assert.equal(windowlessSend(wokenByOffscreen, 'panel'), panelSenders);
assert.equal(windowlessSend(wokenByPanel, 'offscreen'), offscreenSenders);
const pageRealm = windowlessRealm(['offscreen', 'sidePanel']);
assert.equal(windowlessSend(pageRealm, 'offscreen') + '\n' + windowlessSend(pageRealm, 'panel'), offscreenSenders + '\n' + panelSenders);
// Another address and a page in a window keep theirs.
pageRealm.run(`chrome.runtime.onMessage.fire('m', { url: 'https://site.test/', origin: 'https://site.test', tab: ${windowlessTab(false)} }, () => {});
  chrome.runtime.onMessage.fire('m', { url: 'webkit-extension://abc/popup.html', tab: { id: 1, windowId: 7, pinned: false } }, () => {});`);
assert.equal(pageRealm.run(`urls.splice(0).join('\\n')`), 'https://site.test/ https://site.test tab:undefined\nwebkit-extension://abc/popup.html undefined tab:[object Object]');
// An extension without the offscreen API has only panels among its windowless pages.
assert.equal(windowlessSend(windowlessRealm(['sidePanel'], workerGlobals), 'panel'), panelSenders);

// contentScriptForExtensionPagesRefused: a script registered for extension pages, under either
// scheme WebKit's patterns take for them, is refused in Chrome's words, in either form of the call, and WebKit never sees
// it; any other script goes through.
const scriptRealm = load('chrome', 'extension', { permissions: ['scripting'] });
await assert.rejects(scriptRealm.run(`chrome.scripting.registerContentScripts([{ id: 'ok', matches: ['https://example.com/*'], js: ['a.js'] }, { id: 'x', matches: ['https://a.test/*', 'chrome-extension://*/*'], js: ['a.js'] }])`),
                     { message: "Script with ID 'x' has invalid value for matches[1]: Invalid scheme." });
await assert.rejects(scriptRealm.run(`chrome.scripting.registerContentScripts([{ id: 'w', matches: ['webkit-extension://*/*'], js: ['a.js'], world: 'MAIN' }])`),
                     { message: "Script with ID 'w' has invalid value for matches[0]: Invalid scheme." });
await assert.rejects(scriptRealm.run(`chrome.scripting.registerContentScripts([{ id: 'v', matches: ['https://a.test/*'], excludeMatches: ['https://b.test/*', 'Webkit-Extension://abc/*'], js: ['a.js'] }])`),
                     { message: "Script with ID 'v' has invalid value for exclude_matches[1]: Invalid scheme." });
assert.equal(await scriptRealm.run(`new Promise(done => chrome.scripting.registerContentScripts([{ id: 'y', matches: ['https://a.test/*'], excludeMatches: ['CHROME-EXTENSION://abc/*'], js: ['a.js'] }], () => done(chrome.runtime.lastError.message)))`),
             "Invalid call to runtime.sendNativeMessage(). Script with ID 'y' has invalid value for exclude_matches[0]: Invalid scheme.");
assert.equal(scriptRealm.run('chrome.scripting.registered'), undefined);
// Only a pattern that starts with such a scheme names one.
await scriptRealm.run(`chrome.scripting.registerContentScripts([{ id: 'fine', matches: ['https://example.com/*', 'https://a.test/webkit-extension:x'], js: ['a.js'] }])`);
assert.equal(scriptRealm.run('chrome.scripting.registered[0].id'), 'fine');
// Such an origin is refused as Chrome refuses it (read in Chrome for Testing 157, where request says so once it has a
// gesture), naming the first one, in either form of the call; any other origin is WebKit's to answer.
for (const [call, origins, named] of [['contains', ['https://a.test/*', 'chrome-extension://*/*'], 'chrome-extension://*/*'],
    ['request', ['Chrome-Extension://abc/*'], 'Chrome-Extension://abc/*'], ['remove', ['webkit-extension://*/*', 'chrome-extension://*/*'], 'webkit-extension://*/*']]) {
  await assert.rejects(scriptRealm.run(`chrome.permissions.${call}({ origins: ${JSON.stringify(origins)} })`), { message: `Invalid value for origin pattern ${named}: Invalid scheme.` });
}
assert.equal(await scriptRealm.run(`new Promise(done => chrome.permissions.contains({ origins: ['webkit-extension://abc/*'] }, v => done(v + ' ' + chrome.runtime.lastError.message)))`),
             'undefined Invalid call to runtime.sendNativeMessage(). Invalid value for origin pattern webkit-extension://abc/*: Invalid scheme.');
assert.equal(await scriptRealm.run(`chrome.permissions.contains({ origins: ['https://a.test/*', 'https://a.test/chrome-extension:x'] })`), true);

// webNavigation's two same-document events. Nook names the tab by address and place; the id comes from
// WebKit's own tabs.onUpdated for the same change, whichever of the two arrives first.
assert.equal(run('chrome.webNavigation.onHistoryStateUpdated.hasListeners()'), false);
const navigating = load('chrome', 'extension', { permissions: ['webNavigation'] });
const pause = ms => new Promise(done => setTimeout(done, ms));
const fire = (url, tabIndex = 0) => navigating.run(`nook.post({ event: 'webNavigation.onHistoryStateUpdated', args: [{ url: '${url}', tabIndex: ${tabIndex}, frameId: 0 }] })`);
navigating.run(`globalThis.got = [];
  const on = chrome.webNavigation.onHistoryStateUpdated;
  on.addListener(d => got.push(d.tabId + ' ' + d.url + ' ' + ('tabIndex' in d)));
  on.addListener(d => got.push('suffix'), { url: [{ hostSuffix: 'example.com', pathPrefix: '/a' }] });
  on.addListener(d => got.push('equals'), { url: [{ hostEquals: 'example.com' }, { hostEquals: 'www.example.com', ports: [[400, 500]] }] });
  on.addListener(d => got.push('dotted'), { url: [{ hostContains: '.example.', schemes: ['https'], queryContains: 'x=1' }] });
  on.addListener(d => got.push('regex'), { url: [{ urlMatches: '^https://www[.]example[.]com/a[?]x=[0-9]$' }] });
  on.addListener(d => got.push('other'), { url: [{ hostPrefix: 'example' }, { urlEquals: 'https://www.example.com/a' }, { unknownKey: 'x' }] });`);
await pause(5);
assert.equal(JSON.stringify(navigating.run('nook.ports[0].posted.pop()')), '{"subscribe":["webNavigation.onHistoryStateUpdated"],"lazy":false}');
navigating.run(`chrome.tabs.onUpdated.fire(7, { url: 'https://www.example.com:443/a?x=1#top' }, {})`);
fire('https://www.example.com:443/a?x=1#top');
await pause(5);
assert.equal(navigating.run('got.sort().join()'), '7 https://www.example.com:443/a?x=1#top false,dotted,equals,regex,suffix');
// Nook's event first, then the update.
navigating.run('got.length = 0');
fire('https://other.test/b');
navigating.run(`chrome.tabs.onUpdated.fire(9, { status: 'complete' }, {}); chrome.tabs.onUpdated.fire(9, { url: 'https://other.test/b' }, {})`);
await pause(5);
assert.equal(navigating.run('got.join()'), '9 https://other.test/b false');
// No update, as after a worker restart: the tab is found by address, and by place when two tabs share it.
navigating.run(`got.length = 0; globalThis.TABS = [{ id: 4, url: 'https://q.test/', index: 2 }, { id: 5, url: 'https://q.test/', index: 3 }, { id: 6, url: 'https://one.test/', index: 9 }]`);
fire('https://q.test/', 3);
fire('https://one.test/', 0);
fire('https://nowhere.test/', 0);
await pause(450);
assert.equal(navigating.run('got.sort().join()'), '5 https://q.test/ false,6 https://one.test/ false');
// A removed listener hears nothing more, and Nook is told when the last one goes.
navigating.run(`globalThis.one = d => got.push('one'); chrome.webNavigation.onReferenceFragmentUpdated.addListener(one);`);
await pause(5);
assert.equal(navigating.run('nook.ports[0].posted.pop().subscribe.length'), 2);
navigating.run(`chrome.webNavigation.onReferenceFragmentUpdated.removeListener(one)`);
await pause(5);
assert.equal(navigating.run('nook.ports[0].posted.pop().subscribe.join()'), 'webNavigation.onHistoryStateUpdated');

// webNavigation's details say how a navigation happened, as Chrome's do. WebKit's commits say nothing of it, and Claude
// 1.0.109's watcher, reading details.transitionQualifiers.includes('forward_back'), threw. WebKit here hands each listener
// its own copy of the details, and keeps a clock the check moves.
const navWebKit = `
  function copyingEvent() {
    const listeners = [];
    return { addListener: f => { listeners.push(f); }, removeListener: f => { const i = listeners.indexOf(f); if (i >= 0) listeners.splice(i, 1); },
             hasListener: f => listeners.includes(f), hasListeners: () => listeners.length > 0, count: () => listeners.length,
             fire: d => listeners.slice().forEach(f => f(JSON.parse(JSON.stringify(d)))) };
  }
  chrome.webNavigation.onBeforeNavigate = copyingEvent();
  chrome.webNavigation.onCommitted = copyingEvent();
  globalThis.moved = [];
  for (const name of ['goBack', 'goForward', 'reload']) chrome.tabs[name] = function () {
    const cb = arguments[arguments.length - 1];
    moved.push(name);
    return typeof cb === 'function' ? void cb() : Promise.resolve();
  };
  const realNow = Date.now;
  globalThis.CLOCK = 0;
  Date.now = () => realNow() + CLOCK;
`;
const navigation = before => load('chrome', 'extension', { permissions: ['webNavigation', 'tabs'], before: navWebKit + before });
const nav = navigation('');
const commit = (shim, tabId, url, extra = '') =>
    shim.run(`chrome.webNavigation.onCommitted.fire({ tabId: ${tabId}, frameId: 0, url: '${url}', timeStamp: Date.now() + Math.random()${extra} })`);
const setOut = (shim, tabId, url, frameId = 0) =>
    shim.run(`chrome.webNavigation.onBeforeNavigate.fire({ tabId: ${tabId}, frameId: ${frameId}, url: '${url}', timeStamp: Date.now() })`);
const told = shim => shim.run('seen.splice(0).join("|")');
nav.run(`globalThis.seen = [];
  globalThis.heard = name => d => seen.push(name + ' ' + d.tabId + ' ' + d.transitionType + ' ' + JSON.stringify(d.transitionQualifiers));
  globalThis.first = heard('commit');
  chrome.webNavigation.onCommitted.addListener(first);
  chrome.webNavigation.onHistoryStateUpdated.addListener(heard('history'));
  chrome.webNavigation.onReferenceFragmentUpdated.addListener(heard('fragment'));`);
await pause(5);
// navigationDetailsAlwaysPresent: a commit WebKit tells, of the main frame or another, and the two same-document events
// Nook tells, carry both keys; what was given stays.
commit(nav, 5, 'https://a.test/');
nav.run(`chrome.webNavigation.onCommitted.fire({ tabId: 5, frameId: 3, url: 'https://f.test/', timeStamp: 1 })`);
commit(nav, 5, 'https://a.test/2', `, transitionType: 'typed', transitionQualifiers: ['from_address_bar']`);
assert.equal(told(nav), 'commit 5 link []|commit 5 link []|commit 5 typed ["from_address_bar"]');
nav.run(`chrome.tabs.onUpdated.fire(7, { url: 'https://b.test/x' }, {}); nook.post({ event: 'webNavigation.onHistoryStateUpdated', args: [{ url: 'https://b.test/x', tabIndex: 0, frameId: 0 }] })`);
nav.run(`chrome.tabs.onUpdated.fire(7, { url: 'https://b.test/x#y' }, {});
  nook.post({ event: 'webNavigation.onReferenceFragmentUpdated', args: [{ url: 'https://b.test/x#y', tabIndex: 0, frameId: 0, transitionType: 'auto_bookmark', transitionQualifiers: ['client_redirect'] }] })`);
await pause(5);
assert.equal(told(nav), 'history 7 link []|fragment 7 auto_bookmark ["client_redirect"]');
// historyNavigationIsMarked: the next main-frame commit of a tab this context sent back or forward says so, to every
// listener of that commit, once. Another tab's commit and a frame's leave the mark alone.
nav.run(`chrome.webNavigation.onCommitted.addListener(heard('again'))`);
assert.equal(await nav.run(`chrome.tabs.goBack(5).then(() => moved.join())`), 'goBack');
commit(nav, 6, 'https://c.test/');
nav.run(`chrome.webNavigation.onCommitted.fire({ tabId: 5, frameId: 2, url: 'https://f.test/', timeStamp: 2 })`);
commit(nav, 5, 'https://a.test/');
commit(nav, 5, 'https://a.test/3');
assert.equal(told(nav), 'commit 6 link []|again 6 link []|commit 5 link []|again 5 link []|commit 5 link ["forward_back"]|again 5 link ["forward_back"]|commit 5 link []|again 5 link []');
await new Promise(done => nav.run('chrome.tabs.goForward')(5, done));
commit(nav, 5, 'https://a.test/2');
assert.equal(told(nav), 'commit 5 link ["forward_back"]|again 5 link ["forward_back"]');
// A listener removed hears nothing more.
nav.run(`chrome.webNavigation.onCommitted.removeListener(first)`);
// reloadIsMarked: a reload this context made is the commit's type; one that names no tab marks none.
nav.run(`chrome.tabs.reload(5, { bypassCache: true })`);
commit(nav, 5, 'https://a.test/2');
nav.run(`chrome.tabs.reload()`);
commit(nav, 5, 'https://a.test/2');
assert.equal(told(nav), 'again 5 reload []|again 5 link []');
// redirectIsMarked: a commit at another address than the tab set out for, apart from the fragment. A frame setting out
// is not the tab, and an address is compared with one commit only.
setOut(nav, 5, 'https://a.test/start');
commit(nav, 5, 'https://b.test/end');
setOut(nav, 5, 'https://a.test/p#x');
commit(nav, 5, 'https://a.test/p#y');
commit(nav, 5, 'https://d.test/');
setOut(nav, 5, 'https://c.test/', 4);
commit(nav, 5, 'https://e.test/');
nav.run('chrome.tabs.goBack(5)');
setOut(nav, 5, 'https://a.test/old');
commit(nav, 5, 'https://a.test/new');
assert.equal(told(nav), 'again 5 link ["server_redirect"]|again 5 link []|again 5 link []|again 5 link []|again 5 link ["forward_back","server_redirect"]');
// marksExpire: a mark lasts 10 s.
nav.run('chrome.tabs.goBack(5); CLOCK += 10001');
commit(nav, 5, 'https://a.test/');
nav.run('chrome.tabs.goBack(5); CLOCK += 9000');
commit(nav, 5, 'https://a.test/');
assert.equal(told(nav), 'again 5 link []|again 5 link ["forward_back"]');
// A commit is decided once for its own listeners only: the next commit at the same address is new, timeStamp or not.
nav.run('chrome.tabs.goBack(5)');
nav.run(`chrome.webNavigation.onCommitted.fire({ tabId: 5, frameId: 0, url: 'https://a.test/same' })`);
await pause(5);
nav.run(`chrome.webNavigation.onCommitted.fire({ tabId: 5, frameId: 0, url: 'https://a.test/same' })`);
// An address set out for lasts 60 s, for a slow navigation: one that never committed (a download, a 204) is then forgotten.
setOut(nav, 5, 'https://a.test/slow');
nav.run('CLOCK += 10001');
commit(nav, 5, 'https://b.test/arrived');
setOut(nav, 5, 'https://a.test/download');
nav.run('CLOCK += 60001');
commit(nav, 5, 'https://b.test/later');
assert.equal(told(nav), 'again 5 link ["forward_back"]|again 5 link []|again 5 link ["server_redirect"]|again 5 link []');
// historyMoveInOneDocumentIsMarked: a move back or forward inside one document is marked too, on the tab's next main-frame
// event of the three, as Chrome's onHistoryStateUpdated says forward_back; the mark serves that event alone. A reload's
// mark waits for its commit.
const sameDocument = (event, url) => nav.run(`chrome.tabs.onUpdated.fire(7, { url: '${url}' }, {});
  nook.post({ event: 'webNavigation.${event}', args: [{ url: '${url}', tabIndex: 0, frameId: 0, timeStamp: Date.now() + Math.random() }] })`);
nav.run('chrome.tabs.goBack(7)');
sameDocument('onHistoryStateUpdated', 'https://b.test/back');
await pause(5);
commit(nav, 7, 'https://b.test/next');
nav.run('chrome.tabs.goForward(7)');
sameDocument('onReferenceFragmentUpdated', 'https://b.test/next#f');
await pause(5);
nav.run('chrome.tabs.reload(7)');
sameDocument('onHistoryStateUpdated', 'https://b.test/r');
await pause(5);
commit(nav, 7, 'https://b.test/r');
assert.equal(told(nav), 'history 7 link ["forward_back"]|again 7 link []|fragment 7 link ["forward_back"]|history 7 link []|again 7 reload []');
// A worker restarted between the call and the commit knows of no mark, and its listeners still get both keys.
nav.run('chrome.tabs.goBack(5)');
const navRestarted = navigation('');
navRestarted.run(`globalThis.seen = []; chrome.webNavigation.onCommitted.addListener(d => seen.push(d.transitionType + ' ' + JSON.stringify(d.transitionQualifiers)))`);
commit(navRestarted, 5, 'https://a.test/');
assert.equal(told(navRestarted), 'link []');
// bothRoots: `browser` shares the events and has a tabs object of its own; its calls mark the same tabs.
const navRoots = navigation(`globalThis.browser = Object.assign({}, chrome, { tabs: Object.assign({}, chrome.tabs), webNavigation: Object.assign({}, chrome.webNavigation) });`);
navRoots.run(`globalThis.seen = [];
  chrome.webNavigation.onCommitted.addListener(d => seen.push('chrome ' + JSON.stringify(d.transitionQualifiers)));
  browser.webNavigation.onCommitted.addListener(d => seen.push('browser ' + JSON.stringify(d.transitionQualifiers)));
  browser.tabs.goBack(5);`);
setOut(navRoots, 5, 'https://a.test/');
commit(navRoots, 5, 'https://b.test/');
assert.equal(told(navRoots), 'chrome ["forward_back","server_redirect"]|browser ["forward_back","server_redirect"]');
assert.equal(navRoots.run('chrome.webNavigation.onBeforeNavigate.count()'), 1);
// noWebNavigationListenerAddedForNothing: the shim listens for where a tab sets out only while the extension listens for
// commits, and adds nothing else; Nook is told of no event the extension does not listen for.
const navQuiet = navigation('');
const counts = () => navQuiet.run('chrome.webNavigation.onBeforeNavigate.count() + " " + chrome.webNavigation.onCommitted.count()');
navQuiet.run('chrome.tabs.goBack(5); chrome.tabs.goForward(5); chrome.tabs.reload(5)');
assert.equal(counts(), '0 0');
navQuiet.run(`chrome.webNavigation.onHistoryStateUpdated.addListener(() => {})`);
assert.equal(counts(), '0 0');
navQuiet.run(`globalThis.one = () => {}; globalThis.two = () => {}; chrome.webNavigation.onCommitted.addListener(one); chrome.webNavigation.onCommitted.addListener(two)`);
assert.equal(counts(), '1 2');
navQuiet.run(`chrome.webNavigation.onCommitted.removeListener(one)`);
assert.equal(counts(), '1 1');
navQuiet.run(`chrome.webNavigation.onCommitted.removeListener(two)`);
assert.equal(counts(), '0 0');
await pause(5);
assert.equal(navQuiet.run('nook.ports[0].posted.at(-1).subscribe.join()'), 'webNavigation.onHistoryStateUpdated');

// idle: asked of Nook, and told by Nook. An extension that did not ask for it has no such namespace.
assert.equal(navigating.run('chrome.idle'), undefined);
const idling = load('chrome', 'extension', { permissions: ['idle'] });
assert.equal(await idling.run('chrome.idle.queryState(60)'), 'active');
assert.equal(await idling.run(`new Promise(done => chrome.idle.queryState('soon', () => done(chrome.runtime.lastError.message)))`), 'Invalid call to runtime.sendNativeMessage(). A detection interval in seconds is required.');
assert.equal(idling.run('chrome.idle.IdleState.LOCKED'), 'locked');
idling.run(`globalThis.states = []; chrome.idle.onStateChanged.addListener(s => states.push(s))`);
await pause(5);
assert.equal(idling.run('nook.ports[0].posted.pop().subscribe.join()'), 'idle.onStateChanged');
idling.run(`nook.post({ event: 'idle.onStateChanged', args: ['locked'] }); nook.post({ event: 'idle.onOther', args: ['x'] })`);
assert.equal(idling.run('states.join()'), 'locked');

// notifications: real for an extension that declares it, and the phase 1 stand-in, which shows nothing, for one that does not.
assert.equal(await idling.run('chrome.notifications.getPermissionLevel()'), 'denied');
const notifying = load('chrome', 'extension', { permissions: ['notifications'] });
assert.equal(await notifying.run(`chrome.notifications.create('mine', { type: 'basic', title: 't', message: 'm' })`), 'mine');
assert.equal(await notifying.run(`new Promise(done => chrome.notifications.create({ type: 'basic', title: 't', message: 'm' }, done))`), 'made-up-id');
assert.equal(notifying.run('nook.requests.filter(r => r.endsWith("notifications.create")).length'), 2);
notifying.run(`globalThis.clicks = []; chrome.notifications.onButtonClicked.addListener((id, index) => clicks.push(id + ' ' + index))`);
await pause(5);
notifying.run(`nook.post({ event: 'notifications.onButtonClicked', args: ['mine', 1] })`);
assert.equal(notifying.run('clicks.join()'), 'mine 1');

// identity: the redirect address is answered here and at once, as Chrome answers it.
const signing = load('chrome', 'extension', { permissions: ['identity'] });
assert.equal(signing.run(`[chrome.identity.getRedirectURL(), chrome.identity.getRedirectURL('cb'), chrome.identity.getRedirectURL('/cb')].join()`),
             'https://abc.chromiumapp.org/,https://abc.chromiumapp.org/cb,https://abc.chromiumapp.org/cb');
assert.equal(signing.run('nook.requests.length'), 0);
assert.equal(notifying.run('chrome.identity'), undefined);

// The offscreen document and the worker. WebKit joins neither to the other as a service worker client,
// so clients.matchAll() and postMessage in both directions run over one runtime port.
function portPair(name, sender) {
    // Closing one end tells the other nothing, as between an extension's own contexts in WebKit.
    const end = () => { const heard = []; return { name, sender, heard, closed: 0, onMessage: { addListener: f => heard.push(f) }, onDisconnect: { addListener() {} }, disconnect() { this.closed++; } }; };
    const a = end(), b = end();
    a.postMessage = m => { const copy = JSON.parse(JSON.stringify(m)); queueMicrotask(() => b.heard.forEach(f => f(copy))); };
    b.postMessage = m => { const copy = JSON.parse(JSON.stringify(m)); queueMicrotask(() => a.heard.forEach(f => f(copy))); };
    return [a, b];
}
const dom = { EventTarget, MessageEvent, MessageChannel };
const worker = load('chrome', 'extension', { permissions: ['offscreen'], globals: dom, before: `
  globalThis.registration = {};
  const target = new EventTarget();
  globalThis.dispatchEvent = e => target.dispatchEvent(e);
  globalThis.addEventListener = (type, f) => target.addEventListener(type, f);
  globalThis.clients = { matchAll: () => Promise.resolve([]), get: () => Promise.resolve(undefined) };` });
// A port no listener of the extension's hears closes, once, as with no listener at all; one it hears stays open.
const [, offscreenUnheard] = portPair('own', {});
worker.context.chrome.runtime.onConnect.fire(offscreenUnheard);
worker.run(`globalThis.ownPorts = []; chrome.runtime.onConnect.addListener(p => ownPorts.push(p.name));`);
const [, offscreenHeard] = portPair('own', {});
worker.context.chrome.runtime.onConnect.fire(offscreenHeard);
assert.equal(offscreenUnheard.closed + ' ' + offscreenHeard.closed + ' ' + worker.run('ownPorts.splice(0).join()'), '1 0 own');
worker.run(`
  globalThis.heard = [];
  addEventListener('message', e => {
    heard.push(e.data);
    if (e.ports[0]) { e.ports[0].onmessage = m => heard.push('port ' + m.data); e.ports[0].postMessage('ping'); }
    e.source.postMessage('back');
  });`);
assert.equal((await worker.run('clients.matchAll()')).length, 0);
const connect = info => {
    const [mine, theirs] = portPair(info.name, { url: 'webkit-extension://abc/off.html' });
    queueMicrotask(() => worker.context.chrome.runtime.onConnect.fire(theirs));
    return mine;
};
const offscreenPage = load('chrome', 'extension', { permissions: ['offscreen'], globals: { ...dom, CONNECT: connect }, before: `
  globalThis.__nookOffscreen = true;
  globalThis.addEventListener = () => {};
  globalThis.nowhere = 0;
  globalThis.ServiceWorker = class ServiceWorker { postMessage() { nowhere++; } };
  class Container extends EventTarget { get controller() { return null; } getRegistration() { return Promise.resolve({ active: new ServiceWorker() }); } }
  navigator.serviceWorker = new Container();
  chrome.runtime.connect = CONNECT;` });
await new Promise(done => setTimeout(done, 10));
assert.equal(JSON.stringify((await worker.run('clients.matchAll()')).map(c => c.url + ' ' + c.type)), '["webkit-extension://abc/off.html window"]');
assert.equal((await worker.run(`clients.matchAll({ type: 'worker' })`)).length, 0);
assert.equal(offscreenPage.run('navigator.serviceWorker.controller instanceof ServiceWorker'), true);
offscreenPage.run(`globalThis.got = [];
  navigator.serviceWorker.addEventListener('message', e => got.push(e.data));
  globalThis.pipe = new MessageChannel();
  pipe.port1.onmessage = e => { got.push('port ' + e.data); pipe.port1.postMessage('pong'); };
  navigator.serviceWorker.getRegistration().then(r => r.active.postMessage('hello', [pipe.port2]));`);
await new Promise(done => setTimeout(done, 100));
assert.equal(worker.run('heard.join()'), 'hello,port pong');
assert.equal(offscreenPage.run('got.sort().join()'), 'back,port ping');
assert.equal(offscreenPage.run('nowhere'), 0);
// The link is the shim's own: the extension's onConnect listeners never see it.
assert.equal(worker.run('ownPorts.length'), 0);
// Any other page of the extension reaches the worker the same way, from its first post on. It is answered through
// the message's source, is not one of the worker's clients, and keeps the null controller WebKit gives it.
let pageLinks = 0;
const connectPage = info => { pageLinks++; const [mine, theirs] = portPair(info.name, { url: 'webkit-extension://abc/popup.html' });
                              queueMicrotask(() => worker.context.chrome.runtime.onConnect.fire(theirs)); return mine; };
const plainPage = load('chrome', 'extension', { permissions: ['offscreen'], globals: { ...dom, CONNECT: connectPage }, before: `
  globalThis.addEventListener = () => {};
  globalThis.nowhere = 0;
  globalThis.ServiceWorker = class ServiceWorker { postMessage() { nowhere++; } };
  class Container extends EventTarget { get controller() { return null; } getRegistration() { return Promise.resolve({ active: new ServiceWorker() }); } }
  navigator.serviceWorker = new Container();
  chrome.runtime.connect = CONNECT;` });
await pause(10);
assert.equal(pageLinks, 0);
worker.run('heard.length = 0');
plainPage.run(`globalThis.got = [];
  navigator.serviceWorker.addEventListener('message', e => got.push(e.data + ' from worker:' + (e.source instanceof ServiceWorker)));
  navigator.serviceWorker.getRegistration().then(r => { r.active.postMessage('from popup'); r.active.postMessage('again'); });`);
await pause(100);
assert.equal(worker.run('heard.join()'), 'from popup,again');
assert.equal(plainPage.run('got.join()'), 'back from worker:true,back from worker:true');
assert.equal(plainPage.run('nowhere + " " + navigator.serviceWorker.controller'), '0 null');
// A post from a page whose extension is gone throws nothing, as WebKit's own does not.
const orphan = load('chrome', 'extension', { permissions: ['offscreen'], globals: dom, before: `
  globalThis.addEventListener = () => {};
  globalThis.ServiceWorker = class ServiceWorker { postMessage() {} };
  class Container extends EventTarget { get controller() { return null; } getRegistration() { return Promise.resolve({ active: new ServiceWorker() }); } }
  navigator.serviceWorker = new Container();
  chrome.runtime.connect = () => { throw new Error('Extension context invalidated.'); };` });
assert.equal(orphan.run(`new ServiceWorker().postMessage('x')`), undefined);
assert.equal(pageLinks, 1);
assert.equal((await worker.run('clients.matchAll()')).length, 1);
assert.equal(worker.run('ownPorts.length'), 0);

// A page that shows is one of its worker's clients under Chrome's scheme, with or without an offscreen document:
// 1Password's worker asks whether its popup is open before it tells the popup anything. Hidden, the page is gone.
const plainWorker = load('chrome', 'extension', { globals: dom, before: `
  globalThis.registration = {};
  globalThis.dispatchEvent = () => {};
  globalThis.clients = { matchAll: () => Promise.resolve([]), get: () => Promise.resolve(undefined) };` });
plainWorker.run(`globalThis.ownPorts = []; chrome.runtime.onConnect.addListener(p => ownPorts.push(p.name));`);
let shownLinks = 0;
const connectShown = info => { shownLinks++; const [mine, theirs] = portPair(info.name, { url: 'webkit-extension://abc/popup/index.html#x' });
                               queueMicrotask(() => plainWorker.context.chrome.runtime.onConnect.fire(theirs)); return mine; };
const shownPage = (doc, { extra = '', ...options } = {}) => load('chrome', 'extension', { ...options, globals: { ...dom, CONNECT: connectShown, document: doc }, before: `
  globalThis.top = globalThis;
  ${extra}
  navigator.serviceWorker = new EventTarget();
  globalThis.got = [];
  navigator.serviceWorker.addEventListener('message', e => got.push(e.data));
  chrome.runtime.getManifest = () => ({ name: 'N', version: '1.2', background: globalThis.BOTH ? { service_worker: 'sw.js', scripts: ['bg.js'] } : { service_worker: 'sw.js' } });
  chrome.runtime.connect = CONNECT;` });
const shownClients = async () => JSON.stringify((await plainWorker.run(`clients.matchAll({ type: 'window' })`)).map(c => c.url + ' ' + c.visibilityState));
const popupDocument = Object.assign(new EventTarget(), { visibilityState: 'visible' });
const popup = shownPage(popupDocument);
await pause(10);
assert.equal(await shownClients(), '["chrome-extension://abc/popup/index.html#x visible"]');
plainWorker.run(`clients.matchAll().then(found => found[0].postMessage('to popup'))`);
await pause(10);
assert.equal(popup.run('got.join()'), 'to popup');
popupDocument.visibilityState = 'hidden';
popupDocument.dispatchEvent(new Event('visibilitychange'));
await pause(10);
assert.equal(await shownClients(), '[]');
popupDocument.visibilityState = 'visible';
popupDocument.dispatchEvent(new Event('visibilitychange'));
await pause(10);
assert.equal(await shownClients(), '["chrome-extension://abc/popup/index.html#x visible"]');
assert.equal(shownLinks, 2);
// A hidden page holds no port. A popup does: WebKit loads it before it shows it, and it counts from then on.
shownPage(Object.assign(new EventTarget(), { visibilityState: 'hidden' }));
await pause(10);
assert.equal(shownLinks, 2);
const popupLoading = Object.assign(new EventTarget(), { visibilityState: 'hidden' });
shownPage(popupLoading, { extra: `chrome.extension = { getViews: () => [globalThis] };` });
await pause(10);
assert.equal(shownLinks, 3);
assert.equal(JSON.parse(await shownClients()).length, 2);
// Once it has shown, hidden means closed, whether or not WebKit has let go of the page.
for (const state of ['visible', 'hidden']) { popupLoading.visibilityState = state; popupLoading.dispatchEvent(new Event('visibilitychange')); }
await pause(10);
assert.equal(JSON.parse(await shownClients()).length, 1);
// A popup that closes before it ever counted as visible leaves the list too. WebKit tells it of the page going,
// and then of a change in visibility with nothing changed.
const unseenDocument = Object.assign(new EventTarget(), { visibilityState: 'hidden' });
const unseen = shownPage(unseenDocument, { extra: `chrome.extension = { getViews: () => [globalThis] }; globalThis.addEventListener = (type, f) => { (globalThis.on = globalThis.on || {})[type] = f; };` });
await pause(10);
assert.equal(JSON.parse(await shownClients()).length, 2);
unseen.run(`on.pagehide({ type: 'pagehide' })`);
unseenDocument.dispatchEvent(new Event('visibilitychange'));
await pause(10);
assert.equal(JSON.parse(await shownClients()).length, 1);
assert.equal(shownLinks, 4);
// A page in a frame, a page whose background has no shim to answer, and a page of an extension that also lists
// background scripts, which WebKit runs in place of the worker, hold no port.
shownPage(Object.assign(new EventTarget(), { visibilityState: 'visible' }), { backgroundShim: false });
shownPage(Object.assign(new EventTarget(), { visibilityState: 'visible' }), { extra: `globalThis.BOTH = true;` });
load('chrome', 'extension', { globals: { ...dom, CONNECT: connectShown, document: Object.assign(new EventTarget(), { visibilityState: 'visible' }) }, before: `
  globalThis.top = {};
  chrome.runtime.getManifest = () => ({ name: 'N', version: '1.2', background: { service_worker: 'sw.js' } });
  chrome.runtime.connect = CONNECT;` });
await pause(10);
assert.equal(shownLinks, 4);
// The extension's listeners hear their own ports and none of the shim's. With no listener of its own a port closes.
const [, foreign] = portPair('own', {});
plainWorker.context.chrome.runtime.onConnect.fire(foreign);
assert.equal(plainWorker.run('ownPorts.join()'), 'own');
const silentWorker = load('chrome', 'extension', { globals: dom, before: `
  globalThis.registration = {};
  globalThis.clients = { matchAll: () => Promise.resolve([]), get: () => Promise.resolve(undefined) };` });
const [, near] = portPair('own', {});
silentWorker.context.chrome.runtime.onConnect.fire(near);
assert.equal(near.closed, 1);

// A content script's first message waits for the worker. WebKit answers a message with nothing while the worker has
// no listener yet, so the shim asks until the worker's shim answers, and only then sends what the extension sent.
const starting = load('chrome', 'content', { before: `
  globalThis.sent = [];
  globalThis.workerUpAfter = 2;
  chrome.runtime.sendMessage = function (m) {
    const ping = !!m && m.__nookCompatPing === 1, cb = typeof arguments[arguments.length - 1] === 'function' ? arguments[arguments.length - 1] : null;
    sent.push(ping ? 'ping' : m);
    const reply = Promise.resolve(ping ? (sent.filter(x => x === 'ping').length > workerUpAfter ? true : undefined) : 'reply:' + m);
    return cb ? void reply.then(cb) : reply;
  };` });
const first = starting.run(`Promise.all([chrome.runtime.sendMessage('a'), new Promise(done => chrome.runtime.sendMessage('b', done)), chrome.runtime.sendMessage('c')])`);
assert.equal(starting.run('sent.join()'), 'ping');
assert.equal((await first).join(), 'reply:a,reply:b,reply:c');
assert.equal(starting.run('sent.join()'), 'ping,ping,ping,a,b,c');
// Once the worker has answered, nothing more is asked.
assert.equal(await starting.run(`chrome.runtime.sendMessage('d')`), 'reply:d');
assert.equal(starting.run('sent.length'), 7);
// A worker that never answers is messaged all the same, once the wait has run out. The wait is by the clock:
// here each pause runs a hundred times faster and the clock a hundred times faster with it.
const fast = { setTimeout: (f, ms) => setTimeout(f, ms / 100), Date: { now: () => Date.now() * 100 } };
const stuck = load('chrome', 'content', { globals: fast, before: `
  globalThis.pings = 0;
  chrome.runtime.sendMessage = m => Promise.resolve(m && m.__nookCompatPing === 1 ? void pings++ : 'late:' + m);` });
assert.equal(await stuck.run(`chrome.runtime.sendMessage('x')`), 'late:x');
assert.ok(stuck.run('pings') >= 8 && stuck.run('pings') <= 20, 'the wait backs off: ' + stuck.run('pings'));
// A hidden page's timers run a second apart or worse. The wait still ends after its four seconds.
const hidden = load('chrome', 'content', { globals: { setTimeout: (f, ms) => setTimeout(f, 10), Date: { now: () => Date.now() * 100 } }, before: `
  globalThis.pings = 0;
  chrome.runtime.sendMessage = m => Promise.resolve(m && m.__nookCompatPing === 1 ? void pings++ : 'late:' + m);` });
assert.equal(await hidden.run(`chrome.runtime.sendMessage('x')`), 'late:x');
assert.ok(hidden.run('pings') <= 6, 'a throttled page asks a few times, not fourteen: ' + hidden.run('pings'));
// A background Nook could not put the shim in has nobody to answer, and its own listeners are never asked.
const alone = load('chrome', 'content', { backgroundShim: false, before: `globalThis.native = () => 'native'; chrome.runtime.sendMessage = native;` });
assert.equal(alone.run('chrome.runtime.sendMessage === native'), true);
// The worker's shim answers the question, and no listener of the extension's sees it, in the worker or in a page.
worker.run(`globalThis.messages = []; chrome.runtime.onMessage.addListener(m => { messages.push(m); });`);
assert.equal(worker.run(`globalThis.answers = []; chrome.runtime.onMessage.fire({ __nookCompatPing: 1 }, {}, a => answers.push(a)); answers.join() + ' ' + messages.length`), 'true 0');
worker.run(`chrome.runtime.onMessage.fire('real', {}, () => {})`);
assert.equal(worker.run('messages.join()'), 'real');
// An MV2 background page is the background too, and answers.
const mv2 = load('firefox', 'extension', { before: `globalThis.window = globalThis; chrome.extension = { getBackgroundPage: () => globalThis };` });
assert.equal(mv2.run(`globalThis.answers = []; chrome.runtime.onMessage.fire({ __nookCompatPing: 1 }, {}, a => answers.push(a)); answers.join()`), 'true');
// The extension is told of its own listeners only, not of the shim's.
assert.equal(mv2.run('chrome.runtime.onMessage.hasListeners()'), false);
assert.equal(mv2.run('chrome.runtime.onMessage.addListener(() => {}); chrome.runtime.onMessage.hasListeners()'), true);
plainPage.run(`globalThis.messages = []; chrome.runtime.onMessage.addListener(m => { messages.push(m); });`);
assert.equal(plainPage.run(`globalThis.answers = []; chrome.runtime.onMessage.fire({ __nookCompatPing: 1 }, {}, a => answers.push(a)); answers.length + ' ' + messages.length`), '0 0');
// A page of its own keeps sendMessage as WebKit made it: only a content script can be ahead of the worker.
const ownPage = load('chrome', 'extension', { before: `globalThis.native = () => 'native'; chrome.runtime.sendMessage = native;` });
assert.equal(ownPage.run('chrome.runtime.sendMessage === native'), true);

// A worker's import of a script that holds nothing is not made: WebKit would run the waiting microtasks after it,
// which Chrome does not, and Tampermonkey's startup depends on the difference.
const importing = load('chrome', 'extension', { empty: ['test.js', 'lib/blank file.js'], globals: { IMPORTED: [] },
                                                before: `globalThis.importScripts = (...urls) => { IMPORTED.push(urls.join('+')); };` });
importing.run(`importScripts('/test.js'); importScripts('test.js', './lib/blank%20file.js'); importScripts('/a.js', '/test.js', 'b.js');
  importScripts('https://cdn.test/test.js'); importScripts('/lib/test.js');`);
assert.equal(importing.context.IMPORTED.join(), '/a.js+b.js,https://cdn.test/test.js,/lib/test.js');
// With nothing listed, importScripts is WebKit's own.
const importingAll = load('chrome', 'extension', { before: `globalThis.native = () => {}; globalThis.importScripts = native;` });
assert.equal(importingAll.run('importScripts === native'), true);

// chrome.debugger. Nook knows a tab by its handle, the tab's item id, and names the tab WebKit asked it about while a
// probe was open: the shim asks WebKit the tab's zoom in between. Nook keeps one extension's sessions here, and
// outlives a shim instance as it outlives the extension's worker.
function debuggerNook(tabs) {
    const item = id => tabs.some(t => t.id === id) ? 'item-' + id : undefined;
    return {
        tabs, item, probes: {}, sessions: {}, refused: new Set(), made: 0, nulls: 0, broken: null,
        sawTab(id) { Object.values(this.probes).forEach(seen => seen.add(item(id))); },
        call(method, [first, second, third]) {
            const ok = value => ({ result: value === undefined ? null : value }), no = error => ({ error });
            // The next call of the method named `broken` fails, once.
            if (method === this.broken) { this.broken = null; return no('debugger.' + method + ' failed'); }
            if (method === 'beginProbe') { const token = 'probe-' + ++this.made; this.probes[token] = new Set(); return ok(token); }
            if (method === 'endProbe') {
                const seen = this.probes[first];
                delete this.probes[first];
                // Another realm of the extension probing at the same moment.
                if (this.nulls > 0) { this.nulls--; return ok(null); }
                return ok(seen && seen.size === 1 ? [...seen][0] : null);
            }
            if (method === 'attached') return ok(Object.keys(this.sessions));
            if (method === 'attach') {
                if (!tabs.some(t => item(t.id) === first) || this.refused.has(first)) return no('noTab');
                if (second !== '1.3') return no('Requested protocol version is not supported: ' + second + '.');
                if (this.sessions[first]) return no('alreadyAttached');
                this.sessions[first] = true;
                return ok();
            }
            if (!this.sessions[first]) return no('notAttached');
            if (method === 'detach') { delete this.sessions[first]; return ok(); }
            if (second === 'Nope.nothing') return no(`{"code":-32601,"message":"'Nope.nothing' wasn't found"}`);
            return ok({ method: second, params: third });
        },
    };
}
const debugging = (nook, permissions = ['debugger']) => load('chrome', 'extension', { permissions, globals: { NOOK_DEBUGGER: nook }, before: `
  globalThis.TABS = NOOK_DEBUGGER.tabs;
  const known = id => NOOK_DEBUGGER.tabs.find(t => t.id === id);
  // WebKit asks Nook about the tab whose zoom the extension asks for.
  chrome.tabs.getZoom = id => known(id) ? (NOOK_DEBUGGER.sawTab(id), Promise.resolve(1)) : Promise.reject(new Error('Invalid tab identifier ' + id + '.'));
  chrome.tabs.get = id => known(id) ? Promise.resolve(known(id)) : Promise.reject(new Error('Invalid tab identifier ' + id + '.'));` });
const refusal = (shim, code) => shim.run(code).then(() => 'no refusal', e => e.message);
const probes = shim => shim.run(`nook.requests.filter(r => r.endsWith(' debugger.beginProbe')).length`);

// namespaceHiddenWithoutPermission: only an extension that declares `debugger` has the namespace.
assert.equal(run('chrome.debugger'), undefined);
assert.equal(debugging(debuggerNook([]), ['tabs']).run('chrome.debugger'), undefined);

const debuggedTabs = [
    { id: 7, windowId: 1, url: 'https://a.test/', title: 'A', favIconUrl: 'https://a.test/icon.png' },
    { id: 8, windowId: 1, url: 'https://b.test/', title: 'B' },
    { id: 9, windowId: 1, url: 'nook://settings', title: 'Settings' },
    // The offscreen document and the extension's own side panel are tabs only to WebKit.
    { id: 10, windowId: -1, url: 'webkit-extension://abc/off.html', title: '' },
    { id: 11, windowId: 2, url: 'webkit-extension://abc/panel.html', title: 'Panel' },
];
const nookDebugger = debuggerNook(debuggedTabs);
const dbg = debugging(nookDebugger);
assert.equal(dbg.run(`[typeof chrome.debugger.attach, chrome.debugger.DetachReason.TARGET_CLOSED, chrome.debugger.TargetInfoType.PAGE].join()`),
             'function,target_closed,page');

// attachResolvesTab: the probe asks WebKit the tab's zoom, WebKit tells Nook the tab, and Nook attaches to it.
assert.equal(await dbg.run(`chrome.debugger.attach({ tabId: 7 }, '1.3')`), undefined);
assert.equal(JSON.stringify(Object.keys(nookDebugger.sessions)), '["item-7"]');
assert.equal(probes(dbg), 1);

// sendCommandPassesThrough: the command and its result cross unchanged, and the tab's handle is not probed again.
assert.equal(JSON.stringify(await dbg.run(`chrome.debugger.sendCommand({ tabId: 7 }, 'Runtime.evaluate', { expression: '1' })`)),
             '{"method":"Runtime.evaluate","params":{"expression":"1"}}');
assert.equal(await dbg.run(`new Promise(done => chrome.debugger.sendCommand({ tabId: 7 }, 'Page.enable', r => done(JSON.stringify(r))))`),
             '{"method":"Page.enable","params":{}}');
// A CDP error is already Chrome's text.
assert.equal(await refusal(dbg, `chrome.debugger.sendCommand({ tabId: 7 }, 'Nope.nothing')`), `{"code":-32601,"message":"'Nope.nothing' wasn't found"}`);
assert.equal(probes(dbg), 1);

// eventsCarryTabId: a listener hears the tab by the id the client named it with. Nook is asked for the events only
// once the extension listens.
assert.equal(dbg.run('nook.ports.length'), 0);
dbg.run(`globalThis.heard = [];
  chrome.debugger.onEvent.addListener((source, method, params) => heard.push(JSON.stringify([source, method, params])));
  chrome.debugger.onDetach.addListener((source, reason) => heard.push(JSON.stringify([source, reason])));`);
await pause(5);
assert.equal(dbg.run('nook.ports[0].posted.pop().subscribe.sort().join()'), 'debugger.onDetach,debugger.onEvent');
dbg.run(`nook.post({ event: 'debugger.onEvent', args: ['item-7', 'Runtime.consoleAPICalled', { type: 'log' }] })`);
await pause(5);
assert.equal(dbg.run('heard.join(" ")'), '[{"tabId":7},"Runtime.consoleAPICalled",{"type":"log"}]');

// alreadyAttachedMessage: Nook's tokens become Chrome's messages, which name the tab. Other refusals cross unchanged.
assert.equal(await refusal(dbg, `chrome.debugger.attach({ tabId: 7 }, '1.3')`), 'Another debugger is already attached to the tab with id: 7.');
assert.equal(await refusal(dbg, `chrome.debugger.sendCommand({ tabId: 8 }, 'Page.enable')`), 'Debugger is not attached to the tab with id: 8.');
assert.equal(await refusal(dbg, `chrome.debugger.detach({ tabId: 8 })`), 'Debugger is not attached to the tab with id: 8.');
assert.equal(await refusal(dbg, `chrome.debugger.attach({ tabId: 8 }, '9.9')`), 'Requested protocol version is not supported: 9.9.');

// callbackFormSetsLastError: a callback hears a failure through runtime.lastError, raised with Chrome's text.
assert.equal(await dbg.run(`new Promise(done => chrome.debugger.attach({ tabId: 7 }, '1.3', () => done(chrome.runtime.lastError && nook.raised)))`),
             'Another debugger is already attached to the tab with id: 7.');
assert.equal(await dbg.run(`new Promise(done => chrome.debugger.sendCommand({ tabId: 8 }, 'Page.enable', () => done(chrome.runtime.lastError && nook.raised)))`),
             'Debugger is not attached to the tab with id: 8.');
assert.equal(dbg.run('chrome.runtime.lastError'), undefined);

// A tab Nook refuses is worded by what it shows, as Chrome words it. A tab nobody has is found so by the probe, once.
nookDebugger.refused.add('item-8').add('item-9');
const cannotAccess = 'Cannot access contents of the page. Extension manifest must request permission to access the respective host.';
assert.equal(await refusal(dbg, `chrome.debugger.attach({ tabId: 8 }, '1.3')`), cannotAccess);
// Without the tabs permission WebKit leaves the address out.
delete debuggedTabs[1].url;
assert.equal(await refusal(dbg, `chrome.debugger.attach({ tabId: 8 }, '1.3')`), cannotAccess);
debuggedTabs[1].url = 'https://b.test/';
assert.equal(await refusal(dbg, `chrome.debugger.attach({ tabId: 9 }, '1.3')`), 'Cannot access a chrome:// URL');
nookDebugger.refused.clear();
const probed = probes(dbg);
assert.equal(await refusal(dbg, `chrome.debugger.attach({ tabId: 99 }, '1.3')`), 'No tab with given id 99.');
assert.equal(probes(dbg), probed + 1);

// targetIdRoundTrip: getTargets lists the tabs a client may name, each with the target id that names it again.
assert.equal(JSON.stringify(await dbg.run('chrome.debugger.getTargets()')), JSON.stringify([
    { type: 'page', id: 'nook-tab-7', tabId: 7, url: 'https://a.test/', title: 'A', attached: true, faviconUrl: 'https://a.test/icon.png' },
    { type: 'page', id: 'nook-tab-8', tabId: 8, url: 'https://b.test/', title: 'B', attached: false },
    { type: 'page', id: 'nook-tab-9', tabId: 9, url: 'nook://settings', title: 'Settings', attached: false }]));
assert.equal(await dbg.run(`chrome.debugger.getTargets().then(targets => chrome.debugger.attach({ targetId: targets[1].id }, '1.3'))`), undefined);
assert.equal(JSON.stringify(Object.keys(nookDebugger.sessions)), '["item-7","item-8"]');
assert.equal((await dbg.run(`chrome.debugger.sendCommand({ targetId: 'nook-tab-8' }, 'Page.enable')`)).method, 'Page.enable');
// A client that attached by target hears of it by target, and Chrome's messages say target.
dbg.run(`heard.length = 0; nook.post({ event: 'debugger.onEvent', args: ['item-8', 'Page.loadEventFired', {}] })`);
await pause(5);
assert.equal(dbg.run('heard.join(" ")'), '[{"targetId":"nook-tab-8"},"Page.loadEventFired",{}]');
assert.equal(await refusal(dbg, `chrome.debugger.attach({ targetId: 'nook-tab-8' }, '1.3')`), 'Another debugger is already attached to the target with id: nook-tab-8.');
assert.equal(await refusal(dbg, `chrome.debugger.attach({ targetId: 'page-1' }, '1.3')`), 'No target with given id page-1.');
assert.equal(await refusal(dbg, `chrome.debugger.attach({ targetId: 'nook-tab-99' }, '1.3')`), 'No target with given id nook-tab-99.');
assert.equal(await refusal(dbg, `chrome.debugger.attach({}, '1.3')`), 'Either tab id or extension id must be specified.');
// Nook ends the session when the tab closes: the client hears of it by target.
delete nookDebugger.sessions['item-8'];
dbg.run(`heard.length = 0; nook.post({ event: 'debugger.onDetach', args: ['item-8', 'target_closed'] })`);
await pause(5);
assert.equal(dbg.run('heard.join(" ")'), '[{"targetId":"nook-tab-8"},"target_closed"]');
assert.equal(await refusal(dbg, `chrome.debugger.detach({ targetId: 'nook-tab-8' })`), 'Debugger is not attached to the target with id: nook-tab-8.');

// After a worker restart the shim knows no handle. getTargets asks Nook which sessions are this extension's, and
// probes the tabs only until it has found theirs.
const listing = debugging(nookDebugger);
assert.equal(JSON.stringify((await listing.run('chrome.debugger.getTargets()')).map(t => t.tabId + ' ' + t.attached)), '["7 true","8 false","9 false"]');
assert.equal(probes(listing), 1);

// A probe another realm crossed answers null and is asked again after a short pause. Past five retries there is no tab.
const retrying = debugging(nookDebugger);
nookDebugger.nulls = 2;
assert.equal((await retrying.run(`chrome.debugger.sendCommand({ tabId: 7 }, 'Page.enable')`)).method, 'Page.enable');
assert.equal(probes(retrying), 3);
nookDebugger.nulls = 6;
assert.equal(await refusal(retrying, `chrome.debugger.sendCommand({ tabId: 8 }, 'Page.enable')`), 'No tab with given id 8.');
assert.equal(probes(retrying), 9);
// Probes in one realm run one at a time: two open at once would each see both tabs, and answer neither.
const parallel = debugging(nookDebugger);
await parallel.run(`Promise.allSettled([chrome.debugger.sendCommand({ tabId: 7 }, 'Page.enable'), chrome.debugger.sendCommand({ tabId: 8 }, 'Page.enable')])`);
assert.equal(probes(parallel), 2);
// A probe answers only for the tab it asked about. Here the worker asks about a tab nobody has, slowly, while the panel
// asks about tab 7: the worker's probe sees tab 7 alone, and must not take its handle, now or later.
const slowWorker = debugging(nookDebugger), panel = debugging(nookDebugger);
slowWorker.run(`const zoom = chrome.tabs.getZoom; chrome.tabs.getZoom = id => new Promise(done => setTimeout(done, 20)).then(() => zoom(id));`);
const [missing] = await Promise.all([refusal(slowWorker, `chrome.debugger.sendCommand({ tabId: 99 }, 'Page.enable')`),
                                     panel.run(`chrome.debugger.sendCommand({ tabId: 7 }, 'Page.enable')`)]);
assert.equal(missing, 'No tab with given id 99.');
assert.equal(await refusal(slowWorker, `chrome.debugger.sendCommand({ tabId: 99 }, 'Page.enable')`), 'No tab with given id 99.');
// A probe Nook fails is the caller's failure only: the next call probes again.
for (const step of ['beginProbe', 'endProbe']) {
    const recovering = debugging(nookDebugger);
    nookDebugger.broken = step;
    assert.equal(await refusal(recovering, `chrome.debugger.sendCommand({ tabId: 7 }, 'Page.enable')`), 'debugger.' + step + ' failed');
    assert.equal((await recovering.run(`chrome.debugger.sendCommand({ tabId: 7 }, 'Page.enable')`)).method, 'Page.enable');
}

// Later events wait their turn even when the handle is learnt meanwhile, here by a command while the tab list comes late.
const racing = debugging(nookDebugger);
racing.run(`globalThis.heard = []; chrome.debugger.onEvent.addListener((source, method) => heard.push(method));`);
await pause(5);
racing.run(`chrome.tabs.query = () => new Promise(done => setTimeout(() => done(TABS), 30));
  nook.post({ event: 'debugger.onEvent', args: ['item-7', 'Network.one', {}] });
  chrome.debugger.sendCommand({ tabId: 7 }, 'Page.enable').then(() => nook.post({ event: 'debugger.onEvent', args: ['item-7', 'Network.two', {}] }));`);
await pause(80);
assert.equal(racing.run('heard.join()'), 'Network.one,Network.two');

// A listener that throws stops neither the other listeners nor later events, queued or not.
const throwing = debugging(nookDebugger);
throwing.run(`globalThis.heard = [];
  chrome.debugger.onEvent.addListener(() => { throw new Error('listener bug'); });
  chrome.debugger.onEvent.addListener((source, method) => heard.push(method));`);
await pause(5);
throwing.run(`nook.post({ event: 'debugger.onEvent', args: ['item-7', 'Page.one', {}] }); nook.post({ event: 'debugger.onEvent', args: ['item-7', 'Page.two', {}] });`);
await pause(20);
throwing.run(`nook.post({ event: 'debugger.onEvent', args: ['item-7', 'Page.three', {}] })`);
assert.equal(throwing.run('heard.join()'), 'Page.one,Page.two,Page.three');

// workerRestart: an event for a handle the fresh shim does not know waits while it probes the tabs, later events of that
// handle wait behind it, and a handle no tab answers to is dropped.
const restarted = debugging(nookDebugger);
restarted.run(`globalThis.heard = [];
  chrome.debugger.onEvent.addListener((source, method) => heard.push(JSON.stringify([source, method])));
  chrome.debugger.onDetach.addListener((source, reason) => heard.push(JSON.stringify([source, reason])));`);
await pause(5);
delete nookDebugger.sessions['item-7'];
restarted.run(`nook.post({ event: 'debugger.onEvent', args: ['item-7', 'Network.one', {}] });
  nook.post({ event: 'debugger.onEvent', args: ['item-gone', 'Network.lost', {}] });
  nook.post({ event: 'debugger.onEvent', args: ['item-7', 'Network.two', {}] });
  nook.post({ event: 'debugger.onDetach', args: ['item-7', 'target_closed'] });`);
assert.equal(restarted.run('heard.length'), 0);
await pause(50);
assert.equal(restarted.run('heard.join(" ")'), '[{"tabId":7},"Network.one"] [{"tabId":7},"Network.two"] [{"tabId":7},"target_closed"]');

// chrome.tabGroups. Nook keeps an extension's groups, which name its tabs and windows by its own ids, and outlives a
// shim instance as it outlives the extension's worker. Its events are posted by the check. While `holding`, the
// memberships wait for release(); the method named `broken` fails once. A probe ties a tab id to the one item WebKit
// asked about while it was open (`tied`); `nulls` answers that many probes false, as another realm probing at the same
// moment makes Nook answer.
function groupsNook() {
    return {
        groups: {}, groupOf: {}, last: 0, asked: [], holding: false, held: [], broken: null, probes: {}, made: 0, nulls: 0, tied: {},
        release() { this.holding = false; this.held.splice(0).forEach(f => f()); },
        sawTab(id) { Object.values(this.probes).forEach(seen => seen.add('item-' + id)); },
        call(method, [first, second]) {
            const ok = value => ({ result: value === undefined ? null : value }), missing = id => ({ error: 'No group with id: ' + id + '.' });
            // A probe asks nothing about the groups: `asked` leaves it out.
            if (!/Probe$/.test(method)) this.asked.push(method + ' ' + JSON.stringify([first, second].filter(a => a !== undefined)));
            if (method === this.broken) { this.broken = null; return { error: 'tabGroups.' + method + ' failed' }; }
            if (method === 'beginProbe') { const token = 'probe-' + ++this.made; this.probes[token] = new Set(); return ok(token); }
            if (method === 'endProbe') {
                const seen = this.probes[first];
                delete this.probes[first];
                if (this.nulls > 0) { this.nulls--; return ok(false); }
                if (!seen || seen.size !== 1 || second === undefined) return ok(false);
                this.tied[second] = [...seen][0];
                return ok(true);
            }
            if (method === 'memberships') {
                const answer = ok(Object.fromEntries(Object.entries(this.groupOf)));
                return this.holding ? new Promise(done => this.held.push(() => done(answer))) : answer;
            }
            const move = (tabs, to) => tabs.forEach(t => { if (to === -1) delete this.groupOf[t]; else this.groupOf[t] = to; });
            if (method === 'group') {
                if (first.groupId !== undefined && !this.groups[first.groupId]) return missing(first.groupId);
                const id = first.groupId !== undefined ? first.groupId : ++this.last;
                this.groups[id] = this.groups[id] || { id, title: '', color: 'grey', collapsed: false, windowId: first.windowId };
                move(first.tabIds, id);
                return ok(id);
            }
            if (method === 'ungroup') { move(first, -1); return ok(); }
            if (method === 'groupsOf') return ok(first.map(t => this.groupOf[t] ?? -1));
            if (method === 'tabClosed') { move([first], -1); return ok(); }
            if (method === 'query') return ok(Object.values(this.groups).filter(g => Object.keys(first).every(k => g[k] === first[k])));
            if (!this.groups[first]) return missing(first);
            if (method === 'update') Object.assign(this.groups[first], second);
            return ok(this.groups[first]);
        },
    };
}
const groupedTabs = [
    { id: 7, windowId: 1, url: 'https://a.test/' },
    { id: 8, windowId: 1, url: 'https://b.test/' },
    { id: 9, windowId: 2, url: 'https://c.test/' },
];
// WebKit gives a fresh copy of a tab on every read, and knows nothing of groups.
const grouping = (nook, { permissions = ['tabGroups'], globals = {}, before = '' } = {}) => load('chrome', 'extension', { permissions, globals: { NOOK_GROUPS: nook, TABS: groupedTabs, ...globals }, before: `
  globalThis.webkitQueries = [];
  const copy = t => t && Object.assign({}, t);
  const known = id => copy(TABS.find(t => t.id === id));
  // Answers by callback or promise, and fails through runtime.lastError for a callback, as WebKit does.
  const reply = (args, promise) => {
    const cb = typeof args[args.length - 1] === 'function' ? args[args.length - 1] : null;
    if (!cb) return promise;
    promise.then(v => cb(v), e => { chrome.runtime.lastError = { message: e.message }; cb(); delete chrome.runtime.lastError; });
  };
  const tabs = chrome.tabs;
  tabs.get = function (id) { return reply(arguments, known(id) ? Promise.resolve(known(id)) : Promise.reject(new Error('Invalid tab identifier ' + id + '.'))); };
  tabs.getCurrent = function () { return reply(arguments, Promise.resolve(globalThis.CURRENT_TAB && known(CURRENT_TAB))); };
  tabs.query = function (query) { webkitQueries.push(Object.keys(query).join()); return reply(arguments, Promise.resolve(TABS.filter(t => query.windowId === undefined || t.windowId === query.windowId).map(copy))); };
  tabs.create = function () { return reply(arguments, Promise.resolve(known(9))); };
  tabs.update = function (id) { return reply(arguments, Promise.resolve(known(id))); };
  tabs.duplicate = function (id) { return reply(arguments, Promise.resolve(known(id))); };
  // WebKit asks Nook about the tab whose zoom the extension asks for.
  tabs.getZoom = function (id) {
    nook.requests.push('zoom ' + id);
    if (!known(id)) return reply(arguments, Promise.reject(new Error('Invalid tab identifier ' + id + '.')));
    NOOK_GROUPS.sawTab(id);
    if (globalThis.NOOK_DEBUGGER) NOOK_DEBUGGER.sawTab(id);
    return reply(arguments, Promise.resolve(1));
  };
  const window = (id, options) => ({ id, focused: id === 1, tabs: options && options.populate ? TABS.filter(t => t.windowId === id).map(copy) : undefined });
  chrome.windows = {
    WINDOW_ID_CURRENT: -2,
    get: function (id, options) { return reply(arguments, Promise.resolve(window(id, options))); },
    getAll: function (options) { return reply(arguments, Promise.resolve([window(1, options), window(2, options)])); },
    getCurrent: function (options) { return reply(arguments, Promise.resolve(window(1, options))); },
    getLastFocused: function (options) { return reply(arguments, Promise.resolve(window(1, options))); },
    create: function () { return reply(arguments, Promise.resolve(window(2, { populate: true }))); },
  };
  ${before}` });
const groupsAsked = (shim, method) => shim.run(`nook.requests.filter(r => r.endsWith(' tabGroups.${method}')).length`);

// tabGroupsHiddenWithoutPermission: no namespace, and tabs.group stays the stub a Chrome build gets, which asks nobody.
const ungroupedNook = groupsNook();
const ungrouped = grouping(ungroupedNook, { permissions: ['tabs'] });
assert.equal(ungrouped.run('chrome.tabGroups'), undefined);
assert.equal(await ungrouped.run('chrome.tabs.group({ tabIds: 7 })'), undefined);
assert.equal(await ungrouped.run('chrome.tabs.ungroup(7)'), undefined);
assert.equal((await ungrouped.run('chrome.tabs.get(7)')).groupId, undefined);
assert.equal(ungrouped.run('nook.requests.length'), 0);
assert.equal(JSON.stringify(ungroupedNook.asked), '[]');

const groupNook = groupsNook();
const grouped = grouping(groupNook);
assert.equal(grouped.run(`[chrome.tabGroups.TAB_GROUP_ID_NONE, chrome.tabGroups.Color.ORANGE, typeof chrome.tabGroups.update, typeof chrome.tabGroups.onUpdated.addListener].join()`),
             '-1,orange,function,function');

// tabsGroupReturnsId: tab ids as an array or a number; a new group goes to the window asked for, else to the first tab's.
assert.equal(await grouped.run('chrome.tabs.group({ tabIds: [7], createProperties: { windowId: 3 } })'), 1);
assert.equal(groupNook.groups[1].windowId, 3);
assert.equal(await grouped.run('chrome.tabs.group({ tabIds: 9 })'), 2);
assert.equal(groupNook.groups[2].windowId, 2);
assert.equal(await grouped.run('chrome.tabs.group({ tabIds: 8, groupId: 1 })'), 1);
assert.equal(groupNook.asked.at(-1), 'group [{"tabIds":[8],"windowId":1,"groupId":1}]');
// Every tab must exist, as in Chrome, and Nook is not asked when one does not.
const groupCalls = groupsAsked(grouped, 'group');
assert.equal(await refusal(grouped, 'chrome.tabs.group({ tabIds: [7, 99] })'), 'No tab with id: 99.');
assert.equal(groupsAsked(grouped, 'group'), groupCalls);
// Each tab is looked up as WebKit gives it, past the per-tab pass: its group is not asked for.
const groupReads = groupsAsked(grouped, 'groupsOf');
assert.equal(await grouped.run('chrome.tabs.group({ tabIds: [8], groupId: 1 })'), 1);
assert.equal(groupsAsked(grouped, 'groupsOf'), groupReads);
assert.equal(await refusal(grouped, 'chrome.tabs.group({ tabIds: 7, groupId: 5 })'), 'No group with id: 5.');
assert.equal(await grouped.run('chrome.tabs.ungroup(9)'), undefined);
assert.equal(groupNook.asked.at(-1), 'ungroup [[9]]');

// tabsGetCarriesGroupId: every tab the extension reads has its group, at one question to Nook per result.
const pick = (code, map = 'r => r.groupId') => grouped.run(`(${code}).then(${map})`);
let asked = groupsAsked(grouped, 'groupsOf');
assert.equal(await pick('chrome.tabs.get(7)'), 1);
assert.equal(await pick('chrome.tabs.get(9)'), -1);
assert.equal(await pick('chrome.tabs.query({})', 'tabs => tabs.map(t => t.id + ":" + t.groupId).join()'), '7:1,8:1,9:-1');
assert.equal(await pick('chrome.tabs.create({})'), -1);
assert.equal(await pick('chrome.tabs.update(8, {})'), 1);
assert.equal(await pick('chrome.tabs.duplicate(7)'), 1);
assert.equal(groupsAsked(grouped, 'groupsOf'), asked + 6);
// A page that is no tab reads none, and Nook is not asked.
assert.equal(await grouped.run('chrome.tabs.getCurrent()'), undefined);
assert.equal(groupsAsked(grouped, 'groupsOf'), asked + 6);
grouped.run('globalThis.CURRENT_TAB = 8');
assert.equal(await pick('chrome.tabs.getCurrent()'), 1);
// The tabs of a populated window, all of them at once; a window without tabs costs nothing.
asked = groupsAsked(grouped, 'groupsOf');
const windowGroups = 'w => [].concat(w).map(w => w.tabs.map(t => t.id + ":" + t.groupId).join()).join("|")';
assert.equal(await pick('chrome.windows.getAll({ populate: true })', windowGroups), '7:1,8:1|9:-1');
assert.equal(await pick('chrome.windows.get(2, { populate: true })', windowGroups), '9:-1');
assert.equal(await pick('chrome.windows.getCurrent({ populate: true })', windowGroups), '7:1,8:1');
assert.equal(await pick('chrome.windows.getLastFocused({ populate: true })', windowGroups), '7:1,8:1');
assert.equal(await pick('chrome.windows.create({})', windowGroups), '9:-1');
assert.equal(groupsAsked(grouped, 'groupsOf'), asked + 5);
assert.equal(await pick('chrome.windows.getCurrent()', 'w => w.id + " " + w.tabs'), '1 undefined');
assert.equal(groupsAsked(grouped, 'groupsOf'), asked + 5);
// eventsAreSynchronousAfterLoad: a listener of tabs.onCreated and tabs.onUpdated hears the tab with its group in the turn
// WebKit delivers it, from the memberships the context loaded once, when the first such listener came.
grouped.run(`globalThis.heard = [];
  chrome.tabs.onCreated.addListener(t => heard.push('created ' + t.id + ':' + t.groupId));
  chrome.tabs.onUpdated.addListener((id, change, t) => heard.push('updated ' + id + ':' + t.groupId + ' ' + JSON.stringify(change)));
  chrome.tabs.onUpdated.addListener((id, change, t) => heard.push('again ' + id + ':' + t.groupId));`);
await pause(5);
asked = groupsAsked(grouped, 'groupsOf');
assert.equal(grouped.run(`chrome.tabs.onCreated.fire({ id: 8, windowId: 1 }); chrome.tabs.onUpdated.fire(7, { status: 'complete' }, { id: 7, windowId: 1 }); heard.join()`),
             'created 8:1,updated 7:1 {"status":"complete"},again 7:1');
assert.equal(groupsAsked(grouped, 'groupsOf'), asked);
assert.equal(groupsAsked(grouped, 'memberships'), 1);

// eventsKeepOrderAcrossKinds: until the memberships are in, as in a worker WebKit just woke for a tab event, every tab
// event waits, in the order it came; after, none does.
groupNook.holding = true;
const waking = grouping(groupNook, { before: `chrome.tabs.onActivated = liveEvent();` });
waking.run(`globalThis.heard = [];
  chrome.tabs.onCreated.addListener(t => heard.push('created ' + t.id + ':' + t.groupId));
  chrome.tabs.onActivated.addListener(info => heard.push('activated ' + info.tabId));
  globalThis.gone = t => heard.push('gone'); chrome.tabs.onCreated.addListener(gone);`);
waking.run(`chrome.tabs.onCreated.fire({ id: 8, windowId: 1 }); chrome.tabs.onActivated.fire({ tabId: 8, windowId: 1 })`);
// removedListenerNotCalled: a listener removed while its event waits is not called.
waking.run('chrome.tabs.onCreated.removeListener(gone)');
await pause(5);
assert.equal(waking.run('heard.join()'), '');
groupNook.release();
await pause(5);
assert.equal(waking.run('heard.join()'), 'created 8:1,activated 8');
assert.equal(waking.run(`heard.length = 0; chrome.tabs.onCreated.fire({ id: 9, windowId: 2 }); chrome.tabs.onActivated.fire({ tabId: 9, windowId: 2 }); heard.join()`),
             'created 9:-1,activated 9');
// Memberships Nook fails to give hold nothing back: the tabs read as in no group.
groupNook.broken = 'memberships';
const unloaded = grouping(groupNook);
unloaded.run(`globalThis.heard = []; chrome.tabs.onCreated.addListener(t => heard.push(t.id + ':' + t.groupId))`);
unloaded.run(`chrome.tabs.onCreated.fire({ id: 8, windowId: 1 })`);
await pause(5);
assert.equal(unloaded.run('heard.join()'), '8:-1');
// A change of group heard while events wait is told behind them.
groupNook.holding = true;
const behind = grouping(groupNook);
behind.run(`globalThis.heard = []; chrome.tabs.onUpdated.addListener((id, change, t) => heard.push(JSON.stringify(change) + ' ' + t.groupId))`);
behind.run(`chrome.tabs.onUpdated.fire(8, { title: 'B' }, { id: 8, windowId: 1 })`);
await pause(5);
behind.run(`nook.post({ event: 'tabGroups.memberChanged', args: [8, 1] })`);
await pause(5);
assert.equal(behind.run('heard.join()'), '');
groupNook.release();
await pause(5);
assert.equal(behind.run('heard.join()'), '{"title":"B"} 1,{"groupId":1} 1');

// queryByGroupId: WebKit never sees the key; the tabs are kept by the group the pass gave them.
grouped.run('webkitQueries.length = 0');
assert.equal(await pick('chrome.tabs.query({ groupId: 1 })', 'tabs => tabs.map(t => t.id).join()'), '7,8');
assert.equal(await pick('chrome.tabs.query({ groupId: chrome.tabGroups.TAB_GROUP_ID_NONE, windowId: 2 })', 'tabs => tabs.map(t => t.id).join()'), '9');
assert.equal(await pick('chrome.tabs.query({ groupId: 42 })', 'tabs => tabs.length'), 0);
assert.equal(grouped.run('webkitQueries.join("|")'), '|windowId|');

// memberChangeFiresTabsOnUpdated: Nook says a tab changed group; the extension hears it as Chrome tells it, with the tab
// as it now reads, in every context that listens for updates, and Nook is asked for the changes only while one does.
await pause(5);
assert.match(JSON.stringify(grouped.run('nook.ports[0].posted.at(-1)')), /"tabGroups\.memberChanged"/);
const quiet = grouping(groupNook);
await pause(5);
assert.equal(quiet.run('nook.ports.length'), 0);
const listening = grouping(groupNook);
listening.run(`globalThis.heard = []; chrome.tabs.onUpdated.addListener((id, change, t) => heard.push(id + ' ' + JSON.stringify(change) + ' ' + t.groupId));`);
await pause(5);
grouped.run('heard.length = 0');
// memberChangeUpdatesMirrorBeforeEvent: the change reaches the extension with the group in the change and in the tab,
// and a later update of the tab carries it at once.
assert.equal(await grouped.run('chrome.tabs.group({ tabIds: 9, groupId: 2 })'), 2);
for (const shim of [grouped, listening, quiet]) shim.run(`nook.post({ event: 'tabGroups.memberChanged', args: [9, 2] })`);
await pause(5);
assert.equal(grouped.run('heard.join()'), 'updated 9:2 {"groupId":2},again 9:2');
assert.equal(listening.run('heard.join()'), '9 {"groupId":2} 2');
asked = groupsAsked(grouped, 'groupsOf');
assert.equal(grouped.run(`heard.length = 0; chrome.tabs.onUpdated.fire(9, { status: 'loading' }, { id: 9, windowId: 2 }); heard.join()`),
             'updated 9:2 {"status":"loading"},again 9:2');
assert.equal(groupsAsked(grouped, 'groupsOf'), asked);
// A tab that closed meanwhile is no update.
grouped.run(`heard.length = 0; nook.post({ event: 'tabGroups.memberChanged', args: [99, -1] })`);
await pause(5);
assert.equal(grouped.run('heard.length'), 0);
// The last listener gone, Nook is told.
const unlisten = grouping(groupNook);
unlisten.run('globalThis.only = () => {}; chrome.tabs.onUpdated.addListener(only)');
await pause(5);
assert.equal(JSON.stringify(unlisten.run('nook.ports[0].posted.at(-1)')), '{"subscribe":["tabGroups.memberChanged"],"lazy":false}');
unlisten.run('chrome.tabs.onUpdated.removeListener(only)');
await pause(5);
assert.equal(JSON.stringify(unlisten.run('nook.ports[0].posted.at(-1)')), '{"subscribe":[],"lazy":false}');

// The background tells Nook of each tab that closes, so a group does not keep it.
const groupWorker = grouping(groupNook, { before: `globalThis.registration = {}; globalThis.clients = { matchAll: () => Promise.resolve([]), get: () => Promise.resolve(undefined) };` });
groupNook.asked.length = 0;
groupWorker.run('chrome.tabs.onRemoved.fire(9, { windowId: 2, isWindowClosing: false })');
await pause(5);
assert.equal(groupNook.asked.join(), 'tabClosed [9]');
assert.equal(groupNook.groupOf[9], undefined);
// A page does not.
grouped.run('chrome.tabs.onRemoved.fire(8, { windowId: 1, isWindowClosing: false })');
await pause(5);
assert.equal(groupNook.asked.join(), 'tabClosed [9]');

// A worker that restarts finds its groups where Nook keeps them.
const restartedWorker = grouping(groupNook);
assert.equal(await restartedWorker.run('chrome.tabs.get(8).then(t => t.groupId)'), 1);
assert.equal(await restartedWorker.run('chrome.tabGroups.get(1).then(g => g.id)'), 1);

// tabGroups.query: the current window is the one windows.getCurrent names.
assert.equal(JSON.stringify(await grouped.run('chrome.tabGroups.query({})')), JSON.stringify(Object.values(groupNook.groups)));
assert.equal((await grouped.run('chrome.tabGroups.query({ windowId: chrome.windows.WINDOW_ID_CURRENT })')).map(g => g.id).join(), '');
assert.equal(groupNook.asked.at(-1), 'query [{"windowId":1}]');
assert.equal(await grouped.run('chrome.tabGroups.update(2, { title: "Claude", color: chrome.tabGroups.Color.ORANGE, collapsed: false }).then(g => g.title + " " + g.color)'), 'Claude orange');

// callbackForms: each answers its callback, and a failure sets runtime.lastError for the length of the callback.
const called = code => grouped.run(`new Promise(done => ${code})`);
assert.equal(await called('chrome.tabs.group({ tabIds: [8], createProperties: { windowId: 1 } }, id => done(id))'), 3);
assert.equal(await called('chrome.tabs.group({ tabIds: 99 }, id => done(chrome.runtime.lastError && nook.raised))'), 'No tab with id: 99.');
assert.equal(await called('chrome.tabs.group({ tabIds: 8, groupId: 42 }, () => done(chrome.runtime.lastError && nook.raised))'), 'No group with id: 42.');
assert.equal(await called('chrome.tabs.ungroup([8], () => done(String(chrome.runtime.lastError)))'), 'undefined');
assert.equal(await called('chrome.tabs.get(7, t => done(t.groupId))'), 1);
assert.equal(await called('chrome.tabs.get(99, t => done(String(t) + " " + chrome.runtime.lastError.message))'), 'undefined Invalid tab identifier 99.');
assert.equal(await called('chrome.tabs.query({ groupId: 1 }, tabs => done(tabs.map(t => t.id).join()))'), '7');
assert.equal(await called('chrome.windows.getAll({ populate: true }, ws => done(ws[0].tabs[0].groupId))'), 1);
assert.equal(await called('chrome.tabGroups.get(2, g => done(g.title))'), 'Claude');
assert.equal(await called('chrome.tabGroups.get(42, () => done(chrome.runtime.lastError && nook.raised))'), 'No group with id: 42.');
assert.equal(await called('chrome.tabGroups.query({ windowId: chrome.windows.WINDOW_ID_CURRENT }, gs => done(gs.map(g => g.id).join()))'), '3');
assert.equal(await called('chrome.tabGroups.update(2, { collapsed: true }, g => done(g.collapsed))'), true);
assert.equal(grouped.run('chrome.runtime.lastError'), undefined);

// failedGroupReadRejects: a call whose groups Nook could not give fails, and never answers wrongly.
groupNook.broken = 'groupsOf';
assert.equal(await refusal(grouped, 'chrome.tabs.query({ groupId: 1 })'), 'tabGroups.groupsOf failed');
groupNook.broken = 'groupsOf';
assert.equal(await called('chrome.tabs.query({ groupId: 1 }, tabs => done(String(tabs) + " " + (chrome.runtime.lastError && nook.raised)))'), 'undefined tabGroups.groupsOf failed');
groupNook.broken = 'groupsOf';
assert.equal(await called('chrome.tabs.get(7, t => done(String(t) + " " + (chrome.runtime.lastError && nook.raised)))'), 'undefined tabGroups.groupsOf failed');
assert.equal(grouped.run('chrome.runtime.lastError'), undefined);

// The shim's own watcher of tab updates, for webNavigation, is no listener of the extension's: nothing is kept for it.
const navigatingGroups = grouping(groupNook, { permissions: ['tabGroups', 'webNavigation'] });
navigatingGroups.run('chrome.webNavigation.onHistoryStateUpdated.addListener(() => {})');
await pause(5);
assert.equal(navigatingGroups.run('nook.ports[0].posted.at(-1).subscribe.join()'), 'webNavigation.onHistoryStateUpdated');

// tabsGroupLocatesTabs: once Nook grouped them, the realm locates each tab of the call it has not located before, with
// the debugger's probe: tabGroups.beginProbe, the question WebKit tells Nook of, then tabGroups.endProbe with the tab id.
// Nook keeps which of its tabs that is; tabs.group answers as before, without waiting for it, so the check waits for
// what locating does, and for something later where it checks that nothing more happened: one realm probes in order.
const probeSteps = (shim, from = 0) => shim.run(`nook.requests.slice(${from}).map(r => r.replace('com.gstudios.nook.compat ', ''))
  .filter(r => /^(zoom |(tabGroups|debugger)\\.(group|beginProbe|endProbe)$)/.test(r)).join()`);
async function until(done, what) {
    const deadline = performance.now() + 5000;
    while (!done()) {
        if (performance.now() > deadline) assert.fail('still waiting for ' + what);
        await pause(2);
    }
}
const locatingNook = groupsNook(), locating = grouping(locatingNook);
assert.equal(await locating.run('chrome.tabs.group({ tabIds: [7, 8] })'), 1);
await until(() => locatingNook.tied[8], 'tab 8 located');
assert.equal(probeSteps(locating), 'tabGroups.group,tabGroups.beginProbe,zoom 7,tabGroups.endProbe,tabGroups.beginProbe,zoom 8,tabGroups.endProbe');
assert.deepEqual(locatingNook.tied, { 7: 'item-7', 8: 'item-8' });
// A tab located once is not located again in that realm; another realm locates it again.
let stepsFrom = locating.run('nook.requests.length');
assert.equal(await locating.run('chrome.tabs.group({ tabIds: [8, 9], groupId: 1 })'), 1);
await until(() => locatingNook.tied[9], 'tab 9 located');
assert.equal(probeSteps(locating, stepsFrom), 'tabGroups.group,tabGroups.beginProbe,zoom 9,tabGroups.endProbe');
const relocating = grouping(locatingNook);
delete locatingNook.tied[8];
assert.equal(await relocating.run('chrome.tabs.group({ tabIds: [8], groupId: 1 })'), 1);
await until(() => locatingNook.tied[8], 'tab 8 located again');
assert.equal(probeSteps(relocating), 'tabGroups.group,tabGroups.beginProbe,zoom 8,tabGroups.endProbe');
// A call Nook refuses locates nothing: the next call's probe is the realm's first.
const refusing = grouping(locatingNook);
assert.equal(await refusal(refusing, 'chrome.tabs.group({ tabIds: 7, groupId: 42 })'), 'No group with id: 42.');
delete locatingNook.tied[9];
assert.equal(await refusing.run('chrome.tabs.group({ tabIds: 9, groupId: 1 })'), 1);
await until(() => locatingNook.tied[9], 'tab 9 located');
assert.equal(probeSteps(refusing), 'tabGroups.group,tabGroups.group,tabGroups.beginProbe,zoom 9,tabGroups.endProbe');
// A refused tabs.group the extension does not catch is still an unhandled rejection: the shim attaches nothing to it.
const unhandled = [], onUnhandled = e => unhandled.push(e && e.message);
process.on('unhandledRejection', onUnhandled);
grouping(locatingNook).run('chrome.tabs.group({ tabIds: 7, groupId: 42 }); undefined');
await until(() => unhandled.length, 'the unhandled rejection');
process.off('unhandledRejection', onUnhandled);
assert.deepEqual(unhandled, ['No group with id: 42.']);
// A false answer, as when another realm probes at the same moment, is asked again after a short pause, five times at most.
locatingNook.nulls = 2;
const retried = grouping(locatingNook);
delete locatingNook.tied[7];
assert.equal(await retried.run('chrome.tabs.group({ tabIds: [7], groupId: 1 })'), 1);
await until(() => locatingNook.tied[7], 'tab 7 located');
assert.equal(groupsAsked(retried, 'beginProbe'), 3);
locatingNook.nulls = 6;
delete locatingNook.tied[9];
delete locatingNook.tied[8];
assert.equal(await retried.run('chrome.tabs.group({ tabIds: [9], groupId: 1 })'), 1);
assert.equal(await retried.run('chrome.tabs.group({ tabIds: [8], groupId: 1 })'), 1);
await until(() => locatingNook.tied[8], 'tab 8 located');
assert.equal(groupsAsked(retried, 'beginProbe') + ' ' + locatingNook.tied[9], '10 undefined');
// A tab WebKit cannot find is not asked again, and its probe ends without the tab id: a tab another realm asked about
// meanwhile is not taken for it.
const vanished = grouping(locatingNook, { before: `const zoom = tabs.getZoom;
  tabs.getZoom = id => id === 7 ? (NOOK_GROUPS.sawTab(8), Promise.reject(new Error('Invalid tab identifier.'))) : zoom(id);` });
delete locatingNook.tied[7];
delete locatingNook.tied[8];
assert.equal(await vanished.run('chrome.tabs.group({ tabIds: [7], groupId: 1 })'), 1);
assert.equal(await vanished.run('chrome.tabs.group({ tabIds: [8], groupId: 1 })'), 1);
await until(() => locatingNook.tied[8], 'tab 8 located');
assert.equal(groupsAsked(vanished, 'beginProbe') + ' ' + groupsAsked(vanished, 'endProbe') + ' ' + locatingNook.tied[7], '2 2 undefined');
// locatingNeverFailsGroup: a probe Nook fails leaves tabs.group as it was.
for (const step of ['beginProbe', 'endProbe']) {
    const failing = grouping(locatingNook);
    locatingNook.broken = step;
    assert.equal(await failing.run('chrome.tabs.group({ tabIds: [8], groupId: 1 })'), 1);
    await until(() => locatingNook.broken === null, step + ' failed');
    locatingNook.broken = step;
    assert.equal(await failing.run(`new Promise(done => chrome.tabs.group({ tabIds: [8], groupId: 1 }, id => done(id + ' ' + chrome.runtime.lastError)))`), '1 undefined');
    await until(() => locatingNook.broken === null, step + ' failed');
}
// abandonedLocate: a question WebKit never answers holds neither tabs.group nor the realm's probes. Past Nook's probe
// lifetime, after which its token is stale anyway, the locate ends its probe without the tab id, and the debugger's
// probe that waited behind it runs. Here the realm's timers of 2 s or more take 20 ms.
const waitingNook = groupsNook(), waitingDebugger = debuggerNook(groupedTabs);
const unanswered = grouping(waitingNook, { permissions: ['tabGroups', 'debugger'],
                                    globals: { NOOK_DEBUGGER: waitingDebugger, setTimeout: (f, ms) => setTimeout(f, ms >= 2000 ? 20 : ms) },
                                    before: `const zoom = tabs.getZoom; tabs.getZoom = id => id === 9 ? (nook.requests.push('zoom 9'), new Promise(() => {})) : zoom(id);` });
assert.equal(await unanswered.run('chrome.tabs.group({ tabIds: [9] })'), 1);
const attached = unanswered.run(`chrome.debugger.attach({ tabId: 7 }, '1.3').then(() => 'attached')`);
assert.equal(await Promise.race([attached, pause(2000).then(() => 'held')]), 'attached');
assert.equal(probeSteps(unanswered), 'tabGroups.group,tabGroups.beginProbe,zoom 9,tabGroups.endProbe,debugger.beginProbe,zoom 7,debugger.endProbe');
assert.deepEqual(waitingNook.tied, {});
// A question answered at once leaves no timer of the locate's pending: the realm's timers of 2 s or more are counted.
const longTimers = new Set();
const counted = grouping(groupsNook(), { globals: {
    setTimeout: (f, ms) => { const t = setTimeout(() => { longTimers.delete(t); f(); }, ms); if (ms >= 2000) longTimers.add(t); return t; },
    clearTimeout: t => { longTimers.delete(t); clearTimeout(t); } } });
assert.equal(await counted.run('chrome.tabs.group({ tabIds: [7, 8] })'), 1);
await until(() => groupsAsked(counted, 'endProbe') === 2, 'both tabs located');
assert.equal(longTimers.size, 0);
// probesNeverOverlap: the debugger's probes and the tab groups' run one at a time in a realm, here with questions that
// take a while: two open at once in a context would each see both tabs, and answer neither.
const bothNook = groupsNook(), bothDebugger = debuggerNook(groupedTabs);
const both = grouping(bothNook, { permissions: ['tabGroups', 'debugger'], globals: { NOOK_DEBUGGER: bothDebugger },
                                  before: `const zoom = tabs.getZoom; tabs.getZoom = id => new Promise(done => setTimeout(done, 10)).then(() => zoom(id));` });
await both.run(`Promise.all([chrome.tabs.group({ tabIds: [7, 9] }), chrome.debugger.attach({ tabId: 8 }, '1.3')])`);
await until(() => groupsAsked(both, 'endProbe') === 2, 'both tabs located');
const opened = probeSteps(both).split(',').filter(step => /Probe$/.test(step));
assert.equal(opened.length, 6);
assert.match(opened.join(), /^((tabGroups|debugger)\.beginProbe,\2\.endProbe,?)+$/);
assert.deepEqual([bothNook.tied, Object.keys(bothDebugger.sessions)], [{ 7: 'item-7', 9: 'item-9' }, ['item-8']]);

// The side panel. Nook hosts the panel page as it hosts the offscreen document, as a tab in no window, and names each
// open panel. To the extension it is a panel, not a tab (measured on stock 1.7.0: the Claude panel starts only when
// tabs.getCurrent() answers undefined, or runtime.getContexts lists it as a SIDE_PANEL with tabId -1).
const panelUrl = tabId => `webkit-extension://abc/sidepanel.html?tabId=${tabId}`;
// The panel's tab as WebKit gives it, measured in the real app.
const panelTab = `{ id: 138, windowId: -1, active: false, url: '${panelUrl(14)}' }`;
// getCurrentUndefinedForWindowlessTab: the panel page and the offscreen document read no current tab, in either form and
// under either name of the namespace, and Nook is asked nothing about the tab WebKit gave.
for (const permissions of [['tabGroups', 'sidePanel'], ['tabGroups', 'offscreen'], ['tabs', 'sidePanel']]) {
    const panelNook = groupsNook();
    const panelPage = grouping(panelNook, { permissions, before: `tabs.getCurrent = function () { return reply(arguments, Promise.resolve(${panelTab})); };
      globalThis.browser = Object.assign({}, chrome, { tabs: Object.assign({}, chrome.tabs) });` });
    assert.equal(await panelPage.run('chrome.tabs.getCurrent()'), undefined, permissions.join());
    assert.equal(await panelPage.run('new Promise(done => chrome.tabs.getCurrent(t => done(String(t) + " " + chrome.runtime.lastError)))'), 'undefined undefined');
    assert.equal(await panelPage.run('browser.tabs.getCurrent()'), undefined);
    assert.equal(await panelPage.run('new Promise(done => browser.tabs.getCurrent(t => done(String(t))))'), 'undefined');
    assert.equal(JSON.stringify(panelNook.asked), '[]');
}
// getCurrentKeepsARealTab: a page of the extension in a tab, as an options page that closes itself by it, reads its tab
// with its group. A page that is no tab reads none, as before.
const optionsNook = groupsNook();
optionsNook.groupOf[7] = 3;
const optionsPage = grouping(optionsNook, { permissions: ['tabGroups', 'sidePanel', 'offscreen'], before: `globalThis.CURRENT_TAB = 7;` });
assert.equal(await optionsPage.run('chrome.tabs.getCurrent().then(t => t.id + ":" + t.windowId + ":" + t.groupId)'), '7:1:3');
assert.equal(await optionsPage.run('new Promise(done => chrome.tabs.getCurrent(t => done(t.id + ":" + t.groupId)))'), '7:3');
optionsPage.run('CURRENT_TAB = undefined');
assert.equal(await optionsPage.run('chrome.tabs.getCurrent()'), undefined);

// getContextsListsSidePanels: besides the offscreen document, each panel Nook names is a SIDE_PANEL context, in no tab and
// no window.
const openPanels = `[{ url: '${panelUrl(14)}', documentId: 'panel-1' }, { url: '${panelUrl(15)}', documentId: 'panel-2' }]`;
const sided = load('chrome', 'extension', { permissions: ['offscreen', 'sidePanel'] });
await sided.run(`chrome.offscreen.createDocument({ url: 'off.html', reasons: ['DOM_PARSER'], justification: 'x' })`);
sided.run(`nook.panels = ${openPanels}`);
const contextOf = (type, id, url) => ({ contextType: type, contextId: id, documentId: id, documentUrl: url, documentOrigin: 'webkit-extension://abc',
                                        frameId: 0, tabId: -1, windowId: -1, incognito: false });
assert.equal(JSON.stringify(await sided.run('chrome.runtime.getContexts({})')), JSON.stringify([contextOf('OFFSCREEN_DOCUMENT', 'doc-1', 'webkit-extension://abc/off.html'),
    contextOf('SIDE_PANEL', 'panel-1', panelUrl(14)), contextOf('SIDE_PANEL', 'panel-2', panelUrl(15))]));
// No panel open, in the callback form.
sided.run('nook.panels = []');
assert.equal(await sided.run(`new Promise(done => chrome.runtime.getContexts({ contextTypes: ['SIDE_PANEL'] }, cs => done(JSON.stringify(cs))))`), '[]');
// A call Nook fails is the caller's failure: a rejection, or runtime.lastError for the length of the callback.
sided.run('nook.panels = null');
await assert.rejects(sided.run('chrome.runtime.getContexts({})'), /^Error: sidePanel\.contexts is not available$/);
assert.equal(await sided.run(`new Promise(done => chrome.runtime.getContexts({}, cs => done(String(cs) + ' ' + (chrome.runtime.lastError && nook.raised))))`),
             'undefined sidePanel.contexts is not available');
assert.equal(sided.run('chrome.runtime.lastError'), undefined);
// getContextsFiltersByTypeAndUrl: the panel asks for its own address, the worker for every SIDE_PANEL, by Chrome's enum.
// Each key keeps the contexts it names, alone and together.
sided.run(`nook.panels = ${openPanels}`);
const contextIds = filter => sided.run(`chrome.runtime.getContexts(${filter}).then(cs => cs.map(c => c.contextId).join())`);
const filterCases = {
    [`{ documentUrls: ['${panelUrl(14)}'] }`]: 'panel-1',
    '{ contextTypes: [chrome.runtime.ContextType.SIDE_PANEL] }': 'panel-1,panel-2',
    "{ contextTypes: ['OFFSCREEN_DOCUMENT'] }": 'doc-1',
    "{ contextTypes: ['TAB', 'POPUP', 'BACKGROUND'] }": '',
    [`{ contextTypes: ['SIDE_PANEL'], documentUrls: ['webkit-extension://abc/off.html'] }`]: '',
    [`{ contextTypes: ['SIDE_PANEL', 'OFFSCREEN_DOCUMENT'], documentUrls: ['webkit-extension://abc/off.html', '${panelUrl(15)}'] }`]: 'doc-1,panel-2',
    [`{ documentUrls: ['${panelUrl(16)}'] }`]: '',
    "{ contextIds: ['panel-2'] }": 'panel-2',
    "{ documentIds: ['panel-1', 'doc-1'] }": 'doc-1,panel-1',
    "{ documentOrigins: ['webkit-extension://abc'] }": 'doc-1,panel-1,panel-2',
    "{ documentOrigins: ['https://claude.ai'] }": '',
    '{ frameIds: [0], tabIds: [-1], windowIds: [-1] }': 'doc-1,panel-1,panel-2',
    '{ frameIds: [1] }': '', '{ tabIds: [14] }': '', '{ windowIds: [1] }': '',
    '{ incognito: false }': 'doc-1,panel-1,panel-2', '{ incognito: true }': '',
    "{ contextIds: ['panel-1'], incognito: true }": '',
    '': 'doc-1,panel-1,panel-2',
};
const filterMisses = [];
for (const [filter, expected] of Object.entries(filterCases)) {
    const got = await contextIds(filter);
    if (got !== expected) filterMisses.push(`${filter || '(none)'} gave '${got}', not '${expected}'`);
}
assert.equal(filterMisses.length + ' misses: ' + filterMisses.join(' | '), '0 misses: ');
// getContextsAsksOnlyForWantedTypes: Nook is asked only for the kinds contextTypes keeps. The Claude worker asks for its
// panels on every toolbar click, at one round trip; an empty list, or one naming neither kind, asks nothing.
const askedFor = async filter => {
    const before = sided.run('nook.requests.length'), ids = await contextIds(filter);
    return sided.run(`nook.requests.slice(${before}).map(r => r.split(' ')[1]).join()`) + ' -> ' + ids;
};
assert.equal(await askedFor("{ contextTypes: ['SIDE_PANEL'] }"), 'sidePanel.contexts -> panel-1,panel-2');
assert.equal(await askedFor("{ contextTypes: ['OFFSCREEN_DOCUMENT'] }"), 'offscreen.document -> doc-1');
assert.equal(await askedFor("{ contextTypes: ['SIDE_PANEL', 'OFFSCREEN_DOCUMENT'] }"), 'offscreen.document,sidePanel.contexts -> doc-1,panel-1,panel-2');
assert.equal(await askedFor(`{ documentUrls: ['${panelUrl(14)}'] }`), 'offscreen.document,sidePanel.contexts -> panel-1');
assert.equal(await askedFor('{ contextTypes: [] }'), ' -> ');
assert.equal(await askedFor("{ contextTypes: ['TAB', 'POPUP'] }"), ' -> ');
// The offscreen document is found while the panels cannot be; a call that asks for them still fails.
sided.run('nook.panels = null');
assert.equal(await askedFor("{ contextTypes: ['OFFSCREEN_DOCUMENT'] }"), 'offscreen.document -> doc-1');
await assert.rejects(sided.run("chrome.runtime.getContexts({ contextTypes: ['SIDE_PANEL'] })"), /^Error: sidePanel\.contexts is not available$/);
// getContextsWithoutOffscreen: an extension with a side panel and no offscreen document lists its panels, and Nook is asked
// of no offscreen document. One with an offscreen document and no side panel is never asked of panels, and one with
// neither keeps the function a Chrome build gets, which finds nothing.
const panelOnly = load('chrome', 'extension', { permissions: ['sidePanel'] });
panelOnly.run(`nook.panels = ${openPanels}`);
assert.equal(await panelOnly.run(`chrome.runtime.getContexts({ documentUrls: [${JSON.stringify(panelUrl(14))}] }).then(cs => cs.map(c => c.contextType + ' ' + c.tabId).join())`),
             'SIDE_PANEL -1');
assert.equal(await panelOnly.run(`new Promise(done => chrome.runtime.getContexts({}, cs => done(cs.map(c => c.contextId).join())))`), 'panel-1,panel-2');
assert.equal(panelOnly.run(`nook.requests.filter(r => r.includes(' offscreen.')).length`), 0);
const offscreenOnly = load('chrome', 'extension', { permissions: ['offscreen'] });
await offscreenOnly.run(`chrome.offscreen.createDocument({ url: 'off.html', reasons: ['DOM_PARSER'], justification: 'x' })`);
offscreenOnly.run(`nook.panels = ${openPanels}`);
assert.equal(await offscreenOnly.run('chrome.runtime.getContexts({}).then(cs => cs.map(c => c.contextId).join())'), 'doc-1');
assert.equal(offscreenOnly.run(`nook.requests.filter(r => r.includes(' sidePanel.')).length`), 0);
const neither = load('chrome', 'extension');
neither.run(`nook.panels = ${openPanels}`);
assert.equal(JSON.stringify(await neither.run('chrome.runtime.getContexts({})')), '[]');
assert.equal(neither.run('nook.requests.length'), 0);

// sidePanelWithoutOffscreenStillHidesItsTab: with a side panel and no offscreen document the extension still hears nothing
// of a tab in no window, and the panel's messages and ports carry no sender.tab.
panelOnly.run(`globalThis.seen = [];
  chrome.tabs.onCreated.addListener(t => seen.push('created ' + t.id));
  chrome.tabs.onUpdated.addListener((id, change, t) => seen.push('updated ' + id));
  chrome.tabs.onRemoved.addListener((id, info) => seen.push('removed ' + id));
  chrome.runtime.onMessage.addListener((m, sender) => { seen.push(m + ' tab:' + (sender.tab ? sender.tab.id : 'none')); });
  chrome.runtime.onConnect.addListener(p => seen.push(p.name + ' tab:' + (p.sender.tab ? p.sender.tab.id : 'none')));`);
panelOnly.run(`chrome.tabs.onCreated.fire({ id: 1, windowId: 7 }); chrome.tabs.onCreated.fire(${panelTab});
  chrome.tabs.onUpdated.fire(1, {}, { id: 1, windowId: 7 }); chrome.tabs.onUpdated.fire(138, {}, ${panelTab});
  chrome.tabs.onRemoved.fire(1, { windowId: 7 }); chrome.tabs.onRemoved.fire(138, { windowId: -1 });
  chrome.runtime.onMessage.fire('page', { tab: { id: 1, windowId: 7 } }, () => {});
  chrome.runtime.onMessage.fire('panel', { url: '${panelUrl(14)}', tab: ${panelTab} }, () => {});
  chrome.runtime.onConnect.fire({ name: 'page', sender: { tab: { id: 1, windowId: 7 } } });
  chrome.runtime.onConnect.fire({ name: 'panel', sender: { url: '${panelUrl(14)}', tab: ${panelTab} } });`);
assert.equal(panelOnly.run('seen.join()'), 'created 1,updated 1,removed 1,page tab:1,panel tab:none,page tab:1,panel tab:none');
// In the worker the shim's own ports stay its own: the shown panel is a client, which no listener of the extension's hears.
// A port no listener of the extension's hears still closes.
const panelWorker = load('chrome', 'extension', { permissions: ['sidePanel'], globals: dom, before: `
  globalThis.registration = {};
  globalThis.clients = { matchAll: () => Promise.resolve([]), get: () => Promise.resolve(undefined) };` });
const fromPanel = name => portPair(name, { url: panelUrl(14), tab: { id: 138, windowId: -1 } })[1];
const unheard = fromPanel('own');
panelWorker.context.chrome.runtime.onConnect.fire(unheard);
assert.equal(unheard.closed, 1);
panelWorker.run(`globalThis.ports = []; chrome.runtime.onConnect.addListener(p => ports.push(p.name + ' tab:' + (p.sender.tab ? p.sender.tab.id : 'none')));`);
const heardPort = fromPanel('own'), shownPanel = fromPanel('nook.compat.worker.shown');
panelWorker.context.chrome.runtime.onConnect.fire(heardPort);
panelWorker.context.chrome.runtime.onConnect.fire(shownPanel);
assert.equal(panelWorker.run('ports.join()') + ' ' + heardPort.closed + ' ' + shownPanel.closed, 'own tab:none 0 0');
assert.equal(JSON.stringify((await panelWorker.run('clients.matchAll()')).map(c => c.url)), `["chrome-extension://abc/sidepanel.html?tabId=14"]`);

// alarms: WebKit's create answers nothing (measured), and here calls no callback.
const alarmed = load('chrome', 'extension', { before: `chrome.alarms = { made: [], create(name, info) {
  if (info && typeof info.when === 'string') throw invalid('alarms.create', "The 'alarmInfo' value is invalid, because 'when' is expected to be a number.");
  this.made.push(typeof name === 'string' ? name : ''); } };` });
// alarmsCreateReturnsPromise: Chrome answers a promise, which Claude 1.0.109's worker calls .catch on while it starts.
assert.equal(await alarmed.run(`chrome.alarms.create('a', { when: 1 }).catch(() => 'failed')`), undefined);
// alarmsCreateCallbackForm: a callback is called once the alarm is made, and the call answers nothing. Each alarm is made once.
assert.equal(await Promise.race([alarmed.run(`new Promise(done => { globalThis.answered = chrome.alarms.create('b', { periodInMinutes: 1 }, () => done('called')); })`),
                                 pause(50).then(() => 'never called')]), 'called');
assert.equal(alarmed.run('answered'), undefined);
assert.equal(alarmed.run('chrome.alarms.made.join()'), 'a,b');
// alarmsCreateSyncThrowRejects: WebKit throws on a bad alarm. Code written for the promise sees a rejection, and a callback
// sees runtime.lastError, as for any failure; nothing is made.
const badAlarm = "Invalid call to alarms.create(). The 'alarmInfo' value is invalid, because 'when' is expected to be a number.";
assert.equal(await alarmed.run(`chrome.alarms.create('c', { when: 'soon' }).then(() => 'made', e => e.message)`), badAlarm);
assert.equal(await alarmed.run(`new Promise(done => chrome.alarms.create('c', { when: 'soon' }, () => done(chrome.runtime.lastError && nook.raised)))`), badAlarm);
assert.equal(alarmed.run('chrome.alarms.made.join() + " " + chrome.runtime.lastError'), 'a,b undefined');

// The new-tab address. A Chrome build opens its placeholder tabs and windows at Chrome's (Claude 1.0.109), which Nook
// refuses as it refuses every chrome URL. WebKit gives a fresh copy of a tab on every read.
const newTabWebKit = `
  globalThis.opened = []; globalThis.TABS = []; let next = 20;
  // With HIDDEN set, WebKit leaves the address out, as for an extension that may not see it.
  const copy = t => { const c = t && Object.assign({}, t); if (c && globalThis.HIDDEN) delete c.url; return c; };
  const reply = (args, promise) => {
    const cb = typeof args[args.length - 1] === 'function' ? args[args.length - 1] : null;
    if (!cb) return promise;
    promise.then(v => cb(v), e => { chrome.runtime.lastError = { message: e.message }; cb(); delete chrome.runtime.lastError; });
  };
  const allow = url => { if (!/^(https?:|about:blank$)/.test(url)) throw new Error('Extensions cannot open chrome URLs'); opened.push(url); return url; };
  const made = (url, windowId) => { const tab = { id: next++, windowId, url: allow(url) }; TABS.push(tab); return copy(tab); };
  const tabs = chrome.tabs;
  tabs.get = function (id) { return reply(arguments, Promise.resolve(copy(TABS.find(t => t.id === id)))); };
  tabs.create = function (props) { return reply(arguments, new Promise(done => done(made(props.url, props.windowId || 1)))); };
  tabs.update = function (id, props) {
    const tab = TABS.find(t => t.id === (typeof id === 'object' ? CURRENT_TAB : id));
    return reply(arguments, new Promise(done => { tab.url = allow((typeof id === 'object' ? id : props).url); done(copy(tab)); }));
  };
  chrome.windows = { create: function (data) { return reply(arguments, new Promise(done => done({ id: 5, tabs: [].concat(data.url).map(u => made(u, 5)) }))); } };`;
const newTabs = load('chrome', 'extension', { before: newTabWebKit });
// newTabAddressOpensBlank: each new-tab address opens about:blank, which Nook lets an extension open, in tabs.create,
// tabs.update with and without a tab id, and windows.create with one address or a list.
newTabs.run(`globalThis.asked = { windowId: 1, url: 'chrome://newtab', active: false }`);
await newTabs.run(`Promise.all([chrome.tabs.create(asked), chrome.tabs.create({ url: 'chrome://newtab/' }), chrome.tabs.create({ url: 'chrome://new-tab-page/' }),
  chrome.tabs.create({ url: 'edge://newtab/' }), chrome.tabs.create({ url: 'brave://newtab/' })])`);
await newTabs.run(`chrome.tabs.update(20, { url: 'chrome://newtab' })`);
newTabs.run('globalThis.CURRENT_TAB = 21');
await newTabs.run(`new Promise(done => chrome.tabs.update({ url: 'chrome://newtab/' }, done))`);
await newTabs.run(`chrome.windows.create({ url: 'chrome://newtab', focused: true, type: 'normal' })`);
await newTabs.run(`chrome.windows.create({ url: ['chrome://newtab/', 'https://a.test/'] })`);
await newTabs.run(`chrome.tabs.create({ url: 'https://b.test/' })`);
assert.equal(newTabs.run('opened.join()'), 'about:blank,'.repeat(9) + 'https://a.test/,https://b.test/');
// The extension's properties stay as it gave them, and any other chrome URL is still Nook's to refuse.
assert.equal(newTabs.run('asked.url'), 'chrome://newtab');
assert.equal(await refusal(newTabs, `chrome.tabs.create({ url: 'chrome://settings/' })`), 'Extensions cannot open chrome URLs');
// An Edge build opens its new tabs so too; a Firefox build is left as it is, with WebKit's tab events.
const edgeTabs = load('edge', 'extension', { before: newTabWebKit });
await edgeTabs.run(`chrome.tabs.create({ url: 'edge://newtab/' })`);
assert.equal(edgeTabs.run('opened.join()'), 'about:blank');
const firefoxTabs = load('firefox', 'extension', { before: newTabWebKit });
assert.equal(await refusal(firefoxTabs, `chrome.tabs.create({ url: 'chrome://newtab' })`), 'Extensions cannot open chrome URLs');
assert.equal(firefoxTabs.run(`chrome.tabs.onCreated.addListener.toString().includes('listeners.push')`), true);

// newTabReadsBackUntilNavigated: a tab this context opened so reads at the new-tab address, in a call's answer and in an
// event, until it is seen at any other address or is removed. A tab it opened elsewhere reads as it is.
const reading = load('chrome', 'extension', { permissions: ['tabs'], before: newTabWebKit });
const read = (id, how = 'promise') => reading.run(how === 'promise' ? `chrome.tabs.get(${id}).then(t => t.url + ' ' + t.pendingUrl)`
                                                                     : `new Promise(done => chrome.tabs.get(${id}, t => done(t.url + ' ' + t.pendingUrl)))`);
const shimRemoved = () => reading.run('chrome.tabs.onRemoved.count() + " " + chrome.tabs.onRemoved.hasListeners()');
assert.equal(reading.run('chrome.tabs.onRemoved.count()'), 0);
const placeholder = await reading.run(`chrome.tabs.create({ windowId: 1, url: 'chrome://newtab', active: false })`);
assert.equal(placeholder.id + ' ' + placeholder.url + ' ' + placeholder.pendingUrl, '20 chrome://newtab/ chrome://newtab/');
assert.equal(await reading.run(`new Promise(done => chrome.windows.create({ url: ['chrome://newtab', 'https://a.test/'] }, w => done(w.tabs.map(t => t.url).join())))`),
             'chrome://newtab/,https://a.test/');
assert.equal(await reading.run(`new Promise(done => chrome.tabs.create({ url: 'about:blank' }, t => done(t.url + ' ' + t.pendingUrl)))`), 'about:blank undefined');
assert.equal(await read(20), 'chrome://newtab/ chrome://newtab/');
assert.equal(await read(21, 'callback'), 'chrome://newtab/ chrome://newtab/');
assert.equal(await read(22), 'https://a.test/ undefined');
assert.equal(await read(23), 'about:blank undefined');
// The shim listens for removed tabs while it holds one, and the extension is not told of it.
assert.equal(shimRemoved(), '1 false');
// WebKit hands every listener of one event the same tab.
reading.run(`globalThis.heard = [];
  chrome.tabs.onUpdated.addListener((id, change, t) => heard.push(id + ' ' + t.url));
  chrome.tabs.onUpdated.addListener((id, change, t) => heard.push('again ' + t.pendingUrl));`);
reading.run(`chrome.tabs.onUpdated.fire(20, { status: 'complete' }, { id: 20, windowId: 1, url: 'about:blank' })`);
assert.equal(reading.run('heard.join()'), '20 chrome://newtab/,again chrome://newtab/');
assert.equal(await read(20), 'chrome://newtab/ chrome://newtab/');
// Seen elsewhere in an event, tab 20 reads as it is from then on, also back at about:blank.
reading.run(`heard.length = 0; TABS[0].url = 'https://c.test/'; chrome.tabs.onUpdated.fire(20, { url: 'https://c.test/' }, { id: 20, windowId: 1, url: 'https://c.test/' })`);
assert.equal(reading.run('heard.join()'), '20 https://c.test/,again undefined');
reading.run(`TABS[0].url = 'about:blank'`);
assert.equal(await read(20), 'about:blank undefined');
// Seen elsewhere in a call's answer, tab 21 too.
reading.run(`TABS[1].url = 'https://d.test/'`);
assert.equal(await read(21), 'https://d.test/ undefined');
reading.run(`TABS[1].url = 'about:blank'`);
assert.equal(await read(21), 'about:blank undefined');
assert.equal(shimRemoved(), '0 false');
// A removed tab is forgotten.
const removed = (await reading.run(`chrome.tabs.create({ url: 'chrome://newtab' })`)).id;
assert.equal(shimRemoved(), '1 false');
reading.run(`chrome.tabs.onRemoved.fire(${removed}, { windowId: 1, isWindowClosing: false })`);
assert.equal(shimRemoved(), '0 false');
// The tabs this context opened so are one set, under either name of the namespace.
const twoRoots = load('chrome', 'extension', { permissions: ['tabs'], before: newTabWebKit + `globalThis.browser = Object.assign({}, chrome, { tabs: Object.assign({}, chrome.tabs) });` });
const viaBrowser = (await twoRoots.run(`browser.tabs.create({ url: 'chrome://newtab' })`)).id;
assert.equal(await twoRoots.run(`Promise.all([chrome.tabs.get(${viaBrowser}), browser.tabs.get(${viaBrowser})]).then(ts => ts.map(t => t.url).join())`),
             'chrome://newtab/,chrome://newtab/');
assert.equal(twoRoots.run('opened.join()'), 'about:blank');
// newTabReadBackNeedsAVisibleAddress: a tab whose address WebKit hides is given none, before or after the person takes it
// elsewhere; it is judged again once its address shows. Here `tabs` is optional and not granted yet.
const hiding = load('chrome', 'extension', { before: newTabWebKit + `globalThis.HIDDEN = true;
  chrome.runtime.getManifest = () => ({ name: 'N', version: '1.2', optional_permissions: ['tabs'] });` });
const hidingRead = id => hiding.run(`chrome.tabs.get(${id}).then(t => t.url + ' ' + t.pendingUrl)`);
assert.equal(await hiding.run(`chrome.tabs.create({ url: 'chrome://newtab' }).then(t => t.id + ' ' + t.url + ' ' + t.pendingUrl)`), '20 undefined undefined');
assert.equal(hiding.run('opened.join()'), 'about:blank');
hiding.run(`globalThis.heard = []; chrome.tabs.onUpdated.addListener((id, change, t) => heard.push(t.url + ' ' + t.pendingUrl));
  chrome.tabs.onUpdated.fire(20, { status: 'complete' }, { id: 20, windowId: 1 })`);
assert.equal(hiding.run('heard.join()'), 'undefined undefined');
// Granted, the tab shows about:blank and reads at the new-tab address.
hiding.run('HIDDEN = false');
assert.equal(await hidingRead(20), 'chrome://newtab/ chrome://newtab/');
// Hidden again while the person takes it to a page: nothing is invented, in a call's answer or in an event.
hiding.run(`HIDDEN = true; heard.length = 0; TABS[0].url = 'https://person.test/'; chrome.tabs.onUpdated.fire(20, { status: 'loading' }, { id: 20, windowId: 1 })`);
assert.equal(await hidingRead(20), 'undefined undefined');
assert.equal(hiding.run('heard.join()'), 'undefined undefined');
// Shown, the page is the person's from then on.
hiding.run('HIDDEN = false');
assert.equal(await hidingRead(20), 'https://person.test/ undefined');
hiding.run(`TABS[0].url = 'about:blank'`);
assert.equal(await hidingRead(20), 'about:blank undefined');
// An extension that declares no `tabs` never reads Chrome's address, as in Chrome, and the shim keeps no set for it;
// its new tabs still open at about:blank.
const tabless = load('chrome', 'extension', { before: newTabWebKit });
assert.equal(await tabless.run(`chrome.tabs.create({ url: 'chrome://newtab' }).then(t => t.url + ' ' + t.pendingUrl)`), 'about:blank undefined');
assert.equal(tabless.run('opened.join() + " " + chrome.tabs.onRemoved.count()'), 'about:blank 0');

// A page listed in externally_connectable messages the extension through Nook's bridge content script, which wraps what
// the page sent. WebKit delivers it on runtime.onMessage, from the content script (measured: Claude 1.0.109 on
// claude.ai/login, whose onMessageExternal listener never heard it; the page got undefined).
const claudeSender = `{ id: 'abc', url: 'https://claude.ai/login', frameId: 0, documentId: 'doc-9', tab: { id: 14, windowId: 1, url: 'https://claude.ai/login' } }`;
// WebKit's delivery: every listener is called, the first answer wins, a promise's value is an answer, and with no
// listener keeping the channel open the page is answered undefined. Resolves with the answer as JSON.
function fromPage(shim, message, sender = claudeSender) {
    return shim.run(`globalThis.replies = []; new Promise(done => {
      const reply = v => { replies.push(v); if (replies.length === 1) done(JSON.stringify(v)); };
      const kept = chrome.runtime.onMessage.fire({ __nookExternalMessage: 1, message: ${JSON.stringify(message)} }, ${sender}, reply);
      kept.forEach(r => r && typeof r.then === 'function' && r.then(reply));
      if (!kept.some(r => r === true || (r && typeof r.then === 'function')) && !replies.length) reply(undefined);
      setTimeout(() => done('still open'), 200);
    })`);
}
// The package as Nook patches it: the bridge is the content script entry that holds nook_bridge.js, on the patterns
// Nook accepted, beside the extension's own content scripts.
const bridgeOn = patterns => `{ const manifest = chrome.runtime.getManifest; chrome.runtime.getManifest = () => Object.assign(manifest(), { content_scripts: [
  { js: ['nook_compat.js', 'content.js'], matches: ['<all_urls>'] },
  { all_frames: true, js: ['nook_bridge.js'], matches: ${JSON.stringify(patterns)}, run_at: 'document_start' }] }); }`;
// A worker in which the shim rewires runtime.onMessage twice already: for its own question, and for the offscreen tab.
const backgroundWith = (extra = '', patterns = ['https://claude.ai/*', 'https://*.claude.com/*']) => load('chrome', 'extension', { permissions: ['offscreen'], globals: dom, before: `
  globalThis.registration = {};
  globalThis.clients = { matchAll: () => Promise.resolve([]), get: () => Promise.resolve(undefined) };` + bridgeOn(patterns) + extra });
// pageMessageReachesOnMessageExternal: the extension's onMessageExternal listeners get the page's message as the page
// sent it, with a web page's sender: no extension id, and the page's origin. Its onMessage listeners hear nothing.
const outside = backgroundWith();
assert.equal(outside.run('chrome.runtime.onMessage.hasListeners() + " " + chrome.runtime.onMessageExternal.hasListeners()'), 'false false');
outside.run(`globalThis.own = []; chrome.runtime.onMessage.addListener(m => { own.push(m); });
  globalThis.got = []; globalThis.atOnce = (m, sender, reply) => { got.push({ m, sender }); if (m && m.type === 'ping') reply({ success: true, exists: true }); };
  chrome.runtime.onMessageExternal.addListener(atOnce);`);
assert.equal(outside.run('chrome.runtime.onMessageExternal.hasListener(atOnce) + " " + chrome.runtime.onMessageExternal.hasListeners()'), 'true true');
assert.equal(await fromPage(outside, { type: 'ping' }), '{"success":true,"exists":true}');
assert.equal(outside.run('JSON.stringify(got[0].m)'), '{"type":"ping"}');
assert.equal(outside.run('JSON.stringify(got[0].sender)'),
             '{"tab":{"id":14,"windowId":1,"url":"https://claude.ai/login"},"frameId":0,"documentId":"doc-9","url":"https://claude.ai/login","origin":"https://claude.ai"}');
assert.equal(outside.run(`'id' in got[0].sender`), false);
assert.equal(outside.run('own.length + " " + replies.length'), '0 1');
// An origin WebKit gives is kept: a sandboxed frame's is opaque.
await fromPage(outside, { type: 'framed' }, `{ id: 'abc', url: 'https://claude.ai/sandboxed', origin: 'null', frameId: 3, tab: { id: 14 } }`);
assert.equal(outside.run('JSON.stringify(got[1].sender)'), '{"tab":{"id":14},"frameId":3,"url":"https://claude.ai/sandboxed","origin":"null"}');
// A string, a number, and an object shaped like Nook's wrapper each arrive as the page sent them.
await fromPage(outside, 'hello');
await fromPage(outside, 42);
await fromPage(outside, { __nookExternalMessage: 1, message: 'inner' });
assert.equal(outside.run('JSON.stringify(got.slice(2).map(g => g.m))'), '["hello",42,{"__nookExternalMessage":1,"message":"inner"}]');
// The worker's shim still answers its own question, and the extension's own messages still reach onMessage.
assert.equal(outside.run(`globalThis.answers = []; chrome.runtime.onMessage.fire({ __nookCompatPing: 1 }, {}, a => answers.push(a)); answers.join() + ' ' + own.length`), 'true 0');
outside.run(`chrome.runtime.onMessage.fire({ type: 'own' }, { id: 'abc', url: 'https://claude.ai/login' }, () => {})`);
assert.equal(outside.run('JSON.stringify(own) + " " + got.length'), '[{"type":"own"}] 5');
// pageMessageAsyncAnswer: a listener that returns true answers later, as Claude's does from an async function.
outside.run(`chrome.runtime.onMessageExternal.removeListener(atOnce);
  globalThis.later = (m, sender, reply) => {
    (async () => {
      await new Promise(done => setTimeout(done, 5));
      if (sender.origin === 'https://claude.ai' && m.type === 'oauth_redirect') reply({ success: true, tab: sender.tab.id });
    })();
    return true;
  };
  chrome.runtime.onMessageExternal.addListener(later);`);
assert.equal(await fromPage(outside, { type: 'oauth_redirect', code: 'c' }), '{"success":true,"tab":14}');
// pageMessagePromiseAnswer: a listener that returns a promise answers with its value.
outside.run(`chrome.runtime.onMessageExternal.removeListener(later);
  globalThis.promised = m => new Promise(done => setTimeout(() => done({ via: 'promise', type: m.type }), 5));
  chrome.runtime.onMessageExternal.addListener(promised);`);
assert.equal(await fromPage(outside, { type: 'p' }), '{"via":"promise","type":"p"}');
// pageMessageUnansweredResolvesUndefined: when no listener answers or keeps the answer open, the page gets undefined.
outside.run(`chrome.runtime.onMessageExternal.removeListener(promised);
  globalThis.silent = m => { got.push({ m }); };
  chrome.runtime.onMessageExternal.addListener(silent);`);
assert.equal(await fromPage(outside, { type: 'nobody' }), undefined);
assert.equal(outside.run('JSON.stringify(got[got.length - 1].m) + " " + own.length'), '{"type":"nobody"} 1');
// Of several listeners the first answer wins, and one that throws stops no other.
outside.run(`chrome.runtime.onMessageExternal.removeListener(silent);
  chrome.runtime.onMessageExternal.addListener(() => { throw new Error('broken listener'); });
  chrome.runtime.onMessageExternal.addListener((m, s, reply) => { setTimeout(() => reply('second'), 5); return true; });
  chrome.runtime.onMessageExternal.addListener((m, s, reply) => { reply('third'); });`);
assert.equal(await fromPage(outside, { type: 'many' }), '"third"');
await pause(20);
assert.equal(outside.run('replies.length + " " + own.length'), '1 1');
// pageMessageFallsBackToOnMessage: with no onMessageExternal listener the extension's onMessage listeners get what the
// bridge gave them before: an object stamped as the page's, with the version, and WebKit's sender; anything else as sent.
const inside = backgroundWith();
inside.run(`globalThis.own = []; chrome.runtime.onMessage.addListener((m, sender, reply) => {
  own.push({ m, sender });
  if (m === 'hi') return void reply('hello');
  setTimeout(() => reply({ heard: m.type }), 5);
  return true;
});`);
assert.equal(await fromPage(inside, { type: 'ping' }), '{"heard":"ping"}');
assert.equal(inside.run('JSON.stringify(own[0].m) + " " + own[0].sender.id'), '{"type":"ping","sender":"page","version":"1.2"} abc');
assert.equal(await fromPage(inside, 'hi'), '"hello"');
assert.equal(inside.run('JSON.stringify(own[1].m)'), '"hi"');
// The page cannot name the sender. A version it gives is kept, as before.
await fromPage(inside, { type: 'x', sender: 'content', version: '9' });
assert.equal(inside.run('JSON.stringify(own[2].m)'), '{"type":"x","sender":"page","version":"9"}');
// envelopeNeverReachesOwnListeners: Nook's wrapper is never what a listener of the extension's gets. The route follows
// the listeners as they come and go, also in a restarted worker whose listener comes late, under either name of the
// namespace, and in another page of the extension.
inside.run(`globalThis.got = []; globalThis.ext = (m, s, reply) => { got.push(m); reply('external'); };`);
await pause(5);
inside.run('chrome.runtime.onMessageExternal.addListener(ext)');
assert.equal(await fromPage(inside, { type: 'late' }), '"external"');
inside.run('chrome.runtime.onMessageExternal.removeListener(ext)');
assert.equal(await fromPage(inside, { type: 'gone' }), '{"heard":"gone"}');
assert.equal(inside.run('JSON.stringify(got) + " " + JSON.stringify(own.slice(3).map(o => o.m))'), '[{"type":"late"}] [{"type":"gone","sender":"page","version":"1.2"}]');
assert.equal(inside.run(`own.some(o => o.m && o.m.__nookExternalMessage === 1)`), false);
const twoNames = backgroundWith(`globalThis.browser = Object.assign({}, chrome, { runtime: Object.assign({}, chrome.runtime) });`);
twoNames.run(`globalThis.calls = 0; browser.runtime.onMessageExternal.addListener((m, s, reply) => { calls++; reply(m.type); });
  globalThis.own = []; browser.runtime.onMessage.addListener(m => { own.push(m); });`);
assert.equal(await fromPage(twoNames, { type: 'both' }), '"both"');
assert.equal(twoNames.run('calls + " " + own.length + " " + chrome.runtime.onMessageExternal.hasListeners()'), '1 0 true');
const extensionPage = load('chrome', 'extension', { before: bridgeOn(['https://claude.ai/*']) });
extensionPage.run(`globalThis.own = []; chrome.runtime.onMessage.addListener(m => { own.push(m); });`);
assert.equal(await fromPage(extensionPage, { type: 'seen' }), undefined);
assert.equal(extensionPage.run('JSON.stringify(own)'), '[{"type":"seen","sender":"page","version":"1.2"}]');
// The shim listens to WebKit's onMessage for the page only while the context has an onMessageExternal listener, so a
// page that listens for nothing stays a page WebKit sends nothing to.
assert.equal(extensionPage.run(`globalThis.ext = () => {}; const before = chrome.runtime.onMessage.count();
  chrome.runtime.onMessageExternal.addListener(ext); const during = chrome.runtime.onMessage.count();
  chrome.runtime.onMessageExternal.removeListener(ext); before + ' ' + during + ' ' + chrome.runtime.onMessage.count()`), '1 2 1');
// envelopeFromUnlistedSenderIsNotExternal: any content script of the extension can send an object shaped like the
// bridge's wrapper, and many forward what a page posts. A message is a page's only from an address the bridge runs on;
// from anywhere else it is the content script's own, and the onMessage listeners hear it as it was sent, as in Chrome.
const forwarded = backgroundWith();
forwarded.run(`globalThis.own = []; chrome.runtime.onMessage.addListener(m => { own.push(m); });
  globalThis.got = []; chrome.runtime.onMessageExternal.addListener((m, s, reply) => { got.push(m); reply('external'); });`);
const contentAt = (url, tabUrl = url) => `{ id: 'abc', url: '${url}', frameId: 0, tab: { id: 5, url: '${tabUrl}' } }`;
assert.equal(await fromPage(forwarded, { type: 'token', value: 't' }, contentAt('https://evil.test/')), undefined);
assert.equal(forwarded.run('got.length + " " + JSON.stringify(own)'), '0 [{"__nookExternalMessage":1,"message":{"type":"token","value":"t"}}]');
// The same with no onMessageExternal listener: not stamped as the page's either.
const forwardedAlone = backgroundWith();
forwardedAlone.run(`globalThis.own = []; chrome.runtime.onMessage.addListener(m => { own.push(m); });`);
await fromPage(forwardedAlone, { type: 'x' }, contentAt('https://evil.test/'));
assert.equal(forwardedAlone.run('JSON.stringify(own)'), '[{"__nookExternalMessage":1,"message":{"type":"x"}}]');
// envelopeFromListedFrameIsExternal: the frame's own address decides, not the tab's. A listed frame in an unlisted tab is
// a page; an unlisted frame in a listed tab is not.
forwarded.run('own.length = 0');
assert.equal(await fromPage(forwarded, { type: 'framed' }, contentAt('https://claude.ai/embed', 'https://news.test/')), '"external"');
assert.equal(forwarded.run('JSON.stringify(got) + " " + own.length'), '[{"type":"framed"}] 0');
assert.equal(await fromPage(forwarded, { type: 'ad' }, contentAt('https://ads.test/frame', 'https://claude.ai/login')), undefined);
assert.equal(forwarded.run('got.length + " " + JSON.stringify(own)'), '1 [{"__nookExternalMessage":1,"message":{"type":"ad"}}]');
// matchPatternCases: Chrome's match patterns, by scheme, host with or without a leading `*.`, port, and path with query
// as a glob. A pattern the shim cannot read matches nothing.
const patternCases = {
    'https://claude.ai/*': { 'https://claude.ai/login': true, 'https://claude.ai': true, 'https://claude.ai/a?b=1#c': true, 'https://claude.ai:8443/x': true,
                             'http://claude.ai/login': false, 'https://www.claude.ai/': false, 'https://claude.ai.evil.test/': false, 'https://evilclaude.ai/': false },
    'https://*.claude.com/*': { 'https://claude.com/x': true, 'https://a.claude.com/x': true, 'https://a.b.claude.com/': true,
                                'https://aclaude.com/': false, 'https://claude.com.evil.test/': false, 'http://a.claude.com/': false },
    '*://claude.ai/path*': { 'http://claude.ai/path': true, 'https://claude.ai/pathway?q=1': true, 'https://claude.ai/other': false, 'ws://claude.ai/path': false },
    'https://claude.ai/exact': { 'https://claude.ai/exact': true, 'https://claude.ai/exact?x=1': false, 'https://claude.ai/exactly': false },
    'https://claude.ai/a.c': { 'https://claude.ai/a.c': true, 'https://claude.ai/abc': false },
    'https://*/*': { 'https://any.test/x': true, 'http://any.test/x': false },
    'https://CLAUDE.ai/*': { 'https://claude.ai/': true },
    'http://localhost:3000/*': { 'http://localhost:3000/a': true, 'http://localhost:4000/a': false, 'http://localhost/a': false },
    'http://localhost:*/*': { 'http://localhost:9/': true, 'http://localhost/': true },
    'https://claude.ai:443/*': { 'https://claude.ai/': true, 'https://claude.ai:8443/': false },
    'http://[::1]/*': { 'http://[::1]:8080/x': true, 'http://127.0.0.1/': false },
    'file:///home/*': { 'file:///home/a': true, 'file:///etc/a': false },
    '<all_urls>': { 'https://any.test/': true, 'http://a.test:81/b': true, 'webkit-extension://abc/page.html': false, 'about:blank': false },
    'claude.ai': { 'https://claude.ai/': false },
    'https://claude.ai': { 'https://claude.ai/': false },
    'https://*claude.ai/*': { 'https://xclaude.ai/': false, 'https://claude.ai/': false },
    'https://claude.*/*': { 'https://claude.ai/': false },
    'chrome://newtab/*': { 'chrome://newtab/': false },
    '': { 'https://claude.ai/': false },
};
const patternMisses = [];
for (const [pattern, urls] of Object.entries(patternCases)) {
    const shim = backgroundWith('', [pattern]);
    shim.run(`globalThis.got = 0; chrome.runtime.onMessageExternal.addListener(() => { got++; });`);
    for (const [url, external] of Object.entries(urls)) {
        const before = shim.run('got');
        await fromPage(shim, 'm', contentAt(url));
        if ((shim.run('got') > before) !== external) patternMisses.push(`${pattern} ${external ? 'misses' : 'matches'} ${url}`);
    }
}
assert.equal(patternMisses.length + " misses: " + patternMisses.join(" | "), "0 misses: ");
// The bridge's patterns only: the extension's other content scripts, here on <all_urls>, add no address.
const bridgeless = load('chrome', 'extension', { before: `{ const manifest = chrome.runtime.getManifest;
  chrome.runtime.getManifest = () => Object.assign(manifest(), { content_scripts: [{ js: ['content.js'], matches: ['<all_urls>'] }] }); }` });
bridgeless.run(`globalThis.got = 0; chrome.runtime.onMessageExternal.addListener(() => { got++; });`);
await fromPage(bridgeless, 'm');
assert.equal(bridgeless.run('got'), 0);

// The service worker's WebSocket. WebKit's own, here a stand-in, freezes the extension when a worker constructs one;
// the shim's goes through one native port per socket, and each check plays Nook on the other end of that port.
const socketGlobals = { EventTarget, Event, MessageEvent, CloseEvent, DOMException, Blob, TextEncoder, btoa, atob };
const workerScope = `globalThis.registration = {}; globalThis.clients = { matchAll: () => Promise.resolve([]), get: () => Promise.resolve(undefined) };`;
function socketShim({ csp, scope = workerScope, kind = 'extension', extra = '' } = {}) {
    return load('chrome', kind, { globals: socketGlobals, before: `${scope}
  globalThis.WebSocket = function WebSocket() { throw new Error('WebKit froze'); };
  globalThis.WebKitWebSocket = globalThis.WebSocket;
  if (chrome.runtime.getManifest) { const manifest = chrome.runtime.getManifest;
    chrome.runtime.getManifest = () => Object.assign(manifest(), ${csp === undefined ? '{}' : `{ content_security_policy: { extension_pages: ${JSON.stringify(csp)} } }`}); }
  // Nook's end of each port: what the worker posted, and how Nook answers or goes.
  globalThis.sockets = [];
  if (chrome.runtime.connectNative) chrome.runtime.connectNative = application => {
    const heard = [], gone = [];
    const port = { application, posted: [], disconnected: false,
      onMessage: { addListener: f => heard.push(f) }, onDisconnect: { addListener: f => gone.push(f) },
      postMessage(m) { if (this.disconnected) throw new Error('Attempting to use a disconnected port object'); this.posted.push(JSON.parse(JSON.stringify(m))); },
      disconnect() { this.disconnected = true; },
      deliver(m) { heard.forEach(f => f(m)); },
      drop() { this.disconnected = true; gone.forEach(f => f(port)); } };
    sockets.push(port);
    return port;
  };
  // Each event as the extension's listener sees it, with readyState at that moment.
  globalThis.seen = [];
  globalThis.watch = ws => { ['open', 'message', 'error', 'close'].forEach(t => ws.addEventListener(t, e => seen.push(t + ' ' + ws.readyState +
    (t === 'message' ? ' ' + (typeof e.data === 'string' ? e.data : Object.prototype.toString.call(e.data)) + ' ' + e.origin : '') +
    (t === 'close' ? ' ' + e.code + ' ' + JSON.stringify(e.reason) + ' ' + e.wasClean : '')))); return ws; };${extra}` });
}
const tick = () => new Promise(done => setTimeout(done, 0));
const thrown = (shim, code) => shim.run(`(() => { try { ${code}; return 'no error'; } catch (e) { return e.name + ': ' + e.message; } })()`);

// workerSocketReplacesWebSocket: in an extension's service worker WebSocket is the shim's. A page of the extension and a
// content script keep WebKit's own.
const socketWorker = socketShim();
assert.equal(socketWorker.run('WebSocket === WebKitWebSocket'), false);
assert.equal(socketWorker.run('[typeof WebSocket, WebSocket.name, WebSocket.length].join()'), 'function,WebSocket,1');
assert.equal(socketWorker.run(`(() => { const ws = new WebSocket('wss://x.test/'); return [ws instanceof WebSocket, ws instanceof EventTarget, Object.prototype.toString.call(ws)].join(); })()`),
             'true,true,[object WebSocket]');
assert.equal(socketWorker.run(`Object.getOwnPropertyDescriptor(globalThis, 'WebSocket').enumerable`), false);
for (const other of [socketShim({ scope: '' }), socketShim({ kind: 'content' })]) {
    assert.equal(other.run('WebSocket === WebKitWebSocket'), true);
}

// socketConstructorReturnsAtOnce: one port per socket, opened by the constructor, whose first message asks Nook for the
// connection; http(s) becomes ws(s). Nothing fires before Nook answers.
{
    const shim = socketShim();
    shim.run(`globalThis.ws = watch(new WebSocket('https://x.test/a?b=1', 'chat')); globalThis.ws2 = new WebSocket('ws://localhost:9/', ['a', 'b']);`);
    await tick();
    assert.equal(shim.run('[ws.readyState, ws.url, ws.protocol, ws.extensions, ws.bufferedAmount, ws.binaryType, seen.length].join()'),
                 '0,wss://x.test/a?b=1,,,0,blob,0');
    assert.equal(shim.run('JSON.stringify(sockets.map(p => [p.application, p.posted]))'),
                 '[["com.gstudios.nook.compat",[{"socket":{"url":"wss://x.test/a?b=1","protocols":["chat"]}}]],' +
                 '["com.gstudios.nook.compat",[{"socket":{"url":"ws://localhost:9/","protocols":["a","b"]}}]]]');
}

// socketOpenMessageClose: the order of events and readyState at each. A close the worker asks for goes to Nook, and the
// close event waits for Nook's answer, clean, with no error. So does a close from the server, with a code of its range.
{
    const shim = socketShim();
    shim.run(`globalThis.ws = watch(new WebSocket('wss://x.test:8443/p', ['chat', 'superchat']));`);
    shim.run(`sockets[0].deliver({ opened: { protocol: 'superchat' } }); sockets[0].deliver({ text: 'hi' });`);
    assert.equal(shim.run('ws.protocol + " " + ws.readyState'), 'superchat 1');
    shim.run(`ws.close(1000, 'bye')`);
    assert.equal(shim.run('ws.readyState'), 2);
    // Messages that arrive while closing are not delivered, as in a browser.
    shim.run(`sockets[0].deliver({ text: 'late' })`);
    await tick();
    assert.equal(shim.run('JSON.stringify(sockets[0].posted.slice(1))'), '[{"close":{"code":1000,"reason":"bye"}}]');
    shim.run(`sockets[0].deliver({ closed: { code: 1000, reason: 'bye', wasClean: true } }); sockets[0].drop();`);
    assert.equal(shim.run('seen.join(" | ")'), 'open 1 | message 1 hi wss://x.test:8443 | close 3 1000 "bye" true');
    shim.run(`ws.close(); seen.length = 0; globalThis.ws = watch(new WebSocket('wss://x.test/'));
      sockets[1].deliver({ opened: { protocol: '' } }); sockets[1].deliver({ closed: { code: 4001, reason: 'server', wasClean: true } });`);
    assert.equal(shim.run('seen.join(" | ") + " " + sockets[1].posted.length'), 'open 1 | close 3 4001 "server" true 1');
    // close() without a code sends none.
    shim.run(`globalThis.ws = new WebSocket('wss://x.test/'); sockets[2].deliver({ opened: { protocol: '' } }); ws.close();`);
    await tick();
    assert.equal(shim.run('JSON.stringify(sockets[2].posted[1])'), '{"close":{}}');
}

// socketSendsStringAndBinaryInOrder: a string, an ArrayBuffer, typed arrays and a DataView (their own bytes only), and a
// Blob, which is read before it can leave, interleaved; each leaves in the order it was sent.
{
    const shim = socketShim();
    shim.run(`globalThis.ws = new WebSocket('wss://x.test/'); sockets[0].deliver({ opened: { protocol: '' } });
      const four = new Uint8Array([0, 1, 2, 3]);
      ws.send('one'); ws.send(new Uint8Array([1, 2, 3]).buffer); ws.send(new Blob(['blob'])); ws.send('after the blob');
      ws.send(four.subarray(1, 3)); ws.send(new DataView(four.buffer, 2, 2)); ws.send(new Uint16Array([0x0201])); ws.send(42);
      ws.close(3999, 'end');
      four[1] = 9;`);
    for (let i = 0; i < 5 && shim.run('sockets[0].posted.length') < 10; i++) await tick();
    assert.equal(shim.run('JSON.stringify(sockets[0].posted.slice(1))'),
                 '[{"text":"one"},{"data":"AQID"},{"data":"YmxvYg=="},{"text":"after the blob"},{"data":"AQI="},{"data":"AgM="},' +
                 '{"data":"AQI="},{"text":"42"},{"close":{"code":3999,"reason":"end"}}]');
}

// socketBinaryTypes: a binary message is a Blob by default and an ArrayBuffer when asked; a value of neither kind is ignored.
{
    const shim = socketShim();
    shim.run(`globalThis.got = []; globalThis.ws = new WebSocket('wss://x.test/'); ws.onmessage = e => got.push(e.data);
      sockets[0].deliver({ opened: { protocol: '' } }); sockets[0].deliver({ data: 'AQID' });
      ws.binaryType = 'arraybuffer'; sockets[0].deliver({ data: 'BAU=' }); ws.binaryType = 'nonsense'; sockets[0].deliver({ text: 't' });`);
    assert.equal(shim.run('ws.binaryType + " " + got.map(d => Object.prototype.toString.call(d)).join()'),
                 'arraybuffer [object Blob],[object ArrayBuffer],[object String]');
    assert.equal(JSON.stringify([...new Uint8Array(await shim.run('got[0].arrayBuffer()'))]), '[1,2,3]');
    assert.equal(shim.run('[...new Uint8Array(got[1])].join()'), '4,5');
}

// socketErrors: the platform's errors, by name, with WebKit's text.
{
    const shim = socketShim();
    const cases = {
        "new WebSocket('ftp://x.test/')": 'SyntaxError: The string did not match the expected pattern.',
        "new WebSocket('http://[')": 'SyntaxError: The string did not match the expected pattern.',
        "new WebSocket('relative')": 'SyntaxError: The string did not match the expected pattern.',
        "new WebSocket('wss://x.test/#frag')": 'SyntaxError: The string did not match the expected pattern.',
        "new WebSocket('wss://x.test/#')": 'SyntaxError: The string did not match the expected pattern.',
        "new WebSocket('wss://x.test/', ['a', 'a'])": 'SyntaxError: The string did not match the expected pattern.',
        "new WebSocket('wss://x.test/', 'two words')": 'SyntaxError: The string did not match the expected pattern.',
        "new WebSocket('wss://x.test/', ['a,b'])": 'SyntaxError: The string did not match the expected pattern.',
        "new WebSocket('wss://x.test/', [''])": 'SyntaxError: The string did not match the expected pattern.',
        "new WebSocket('ws://192.0.2.1/')": 'SecurityError: The operation is insecure.',
        "new WebSocket('wss://x.test/').send('early')": 'InvalidStateError: The object is in an invalid state.',
        "new WebSocket('wss://x.test/').close(1001)": 'InvalidAccessError: The object does not support the operation or argument.',
        "new WebSocket('wss://x.test/').close(2999)": 'InvalidAccessError: The object does not support the operation or argument.',
        "new WebSocket('wss://x.test/').close(5000)": 'InvalidAccessError: The object does not support the operation or argument.',
        "new WebSocket('wss://x.test/').close(70000)": 'InvalidAccessError: The object does not support the operation or argument.',
        "new WebSocket('wss://x.test/').close(1000, 'x'.repeat(124))": 'SyntaxError: The string did not match the expected pattern.',
        "new WebSocket('wss://x.test/').close(1000, 'é'.repeat(62))": 'SyntaxError: The string did not match the expected pattern.',
        "new WebSocket('wss://x.test/').close(1000, 'é'.repeat(61))": 'no error',
        "new WebSocket('wss://x.test/').close(4999.4)": 'no error',
        "WebSocket('wss://x.test/')": 'TypeError',
        'new WebSocket()': 'TypeError',
        "WebSocket.prototype.readyState": 'TypeError',
    };
    const wrong = Object.entries(cases).map(([code, expected]) => [code, thrown(shim, code)])
        .filter(([code, got]) => cases[code] === 'TypeError' ? !got.startsWith('TypeError') : got !== cases[code]);
    assert.equal(wrong.map(([code, got]) => `${code} -> ${got}`).join(' | '), '');
    assert.equal(shim.run('[DOMException, SyntaxError].length'), 2);
    assert.equal(thrown(shim, `(() => { try { new WebSocket('ftp://x.test/'); } catch (e) { if (e instanceof DOMException && e.code === 12) throw e; } })()`),
                 'SyntaxError: The string did not match the expected pattern.');
    // A refused address makes no port.
    assert.equal(shim.run('sockets.filter(p => p.posted[0].socket.url.indexOf("192.0.2.1") >= 0).length'), 0);
    // Sending once closed is no error, and goes nowhere.
    shim.run(`globalThis.ws = new WebSocket('wss://x.test/done'); const p = sockets[sockets.length - 1]; p.deliver({ opened: { protocol: '' } });
      p.deliver({ closed: { code: 1000, reason: '', wasClean: true } }); p.drop();`);
    assert.equal(thrown(shim, `ws.send('after'); ws.close(1000)`), 'no error');
    assert.equal(shim.run('sockets[sockets.length - 1].posted.length'), 1);
}

// socketPolicy: where a worker may connect. wss: anywhere and ws: to this machine only, and in both cases only where the
// extension's own policy allows: connect-src, else default-src, matched as CSP3 does for the http(s) address a WebSocket
// handshake fetches. No such directive allows everything. A source form the shim does not know matches nothing.
{
    const policyCases = {
        "connect-src 'self' wss://bridge.test": { 'wss://bridge.test/a': true, 'wss://bridge.test:8443/': false, 'wss://other.test/': false, 'ws://localhost/': false },
        'connect-src wss://*.claude.test': { 'wss://a.claude.test/': true, 'wss://a.b.claude.test/x': true, 'wss://claude.test/': false, 'wss://evilclaude.test/': false },
        'connect-src ws://localhost:8080 ws://127.0.0.1:*': { 'ws://localhost:8080/': true, 'ws://localhost:8081/': false, 'ws://localhost/': false,
                                                             'ws://127.0.0.1:1234/': true, 'wss://localhost:8080/': true },
        'connect-src http://127.0.0.1:47911 https://api.test': { 'ws://127.0.0.1:47911/': true, 'wss://api.test/': true, 'ws://127.0.0.1:47912/': false },
        'connect-src wss:': { 'wss://any.test/': true, 'ws://localhost/': false },
        'connect-src ws:': { 'wss://any.test/': true, 'ws://localhost/': true },
        'connect-src https:': { 'wss://any.test/': true, 'ws://localhost/': false },
        'connect-src *': { 'wss://any.test/': true, 'ws://[::1]:9/': true, 'ws://127.0.0.1/': true, 'ws://192.0.2.1/': false },
        "connect-src 'none'": { 'wss://any.test/': false },
        "connect-src 'self'": { 'wss://abc/': false },
        'connect-src WSS://Upper.Test': { 'wss://upper.test/': true },
        // CSP3's path part: a prefix when it ends in '/', else the whole path; each piece percent-decoded; case kept.
        'connect-src wss://path.test/only/': { 'wss://path.test/only/x': true, 'wss://path.test/only/': true, 'wss://path.test/only': false,
                                               'wss://path.test/other/x': false, 'wss://path.test/only/x?q=1': true },
        'connect-src wss://path.test/': { 'wss://path.test/': true, 'wss://path.test/a/b': true },
        'connect-src wss://path.test/exact': { 'wss://path.test/exact': true, 'wss://path.test/exact/': false, 'wss://path.test/exactly': false,
                                               'wss://path.test/Exact': false, 'wss://path.test/exact?x=1': true },
        'connect-src wss://path.test/a%20b/': { 'wss://path.test/a b/c': true, 'wss://path.test/a%20b/c': true },
        'connect-src wss://*.claude.test:8443/chrome/': { 'wss://bridge.claude.test:8443/chrome/acc': true, 'wss://bridge.claude.test/chrome/acc': false },
        "connect-src 'nonce-abc' 'sha256-abc' 'unsafe-inline' wss://ok.test": { 'wss://ok.test/': true, 'wss://other.test/': false },
        'connect-src bridge.test': { 'wss://bridge.test/': false },
        "default-src 'self' wss://d.test": { 'wss://d.test/': true, 'wss://e.test/': false },
        'default-src *; connect-src wss://c.test': { 'wss://c.test/': true, 'wss://d.test/': false },
        'connect-src wss://first.test; connect-src wss://second.test': { 'wss://first.test/': true, 'wss://second.test/': false },
        "script-src 'self'; object-src 'self'": { 'wss://any.test/': true, 'ws://localhost/': true, 'ws://192.0.2.1/': false },
        '': { 'wss://any.test/': true },
    };
    const misses = [];
    for (const [csp, urls] of Object.entries(policyCases)) {
        const shim = socketShim({ csp });
        for (const [url, allowed] of Object.entries(urls)) {
            const got = thrown(shim, `new WebSocket(${JSON.stringify(url)})`);
            if ((got === 'no error') !== allowed) misses.push(`${csp} ${allowed ? 'refuses' : 'allows'} ${url} (${got})`);
            if (!allowed && got !== 'no error' && got !== 'SecurityError: The operation is insecure.') misses.push(`${csp} ${url}: ${got}`);
        }
    }
    assert.equal(misses.length + ' misses: ' + misses.join(' | '), '0 misses: ');
    // A manifest without a policy, and the three names of this machine.
    const open = socketShim();
    for (const url of ['wss://any.test/', 'ws://localhost:1/', 'ws://127.0.0.1/', 'ws://[::1]/']) assert.equal(thrown(open, `new WebSocket('${url}')`), 'no error', url);
    for (const url of ['ws://192.0.2.1/', 'ws://example.test/', 'ws://localhost.example.test/']) assert.equal(thrown(open, `new WebSocket('${url}')`), 'SecurityError: The operation is insecure.', url);
}

// socketWithoutChannelFails: a store build's worker without Nook's channel still gets the shim's WebSocket, never
// WebKit's, which would freeze it; each socket fails as a dropped connection, after the constructor returned.
{
    const unbridged = socketShim({ extra: ` delete chrome.runtime.sendNativeMessage; delete chrome.runtime.connectNative;` });
    assert.equal(unbridged.run('WebSocket === WebKitWebSocket'), false);
    unbridged.run(`globalThis.ws = watch(new WebSocket('wss://x.test/'));`);
    assert.equal(unbridged.run('ws.readyState + " " + seen.length + " " + sockets.length'), '0 0 0');
    await tick();
    assert.equal(unbridged.run('seen.join(" | ")'), 'error 3 | close 3 1006 "" false');
    assert.equal(thrown(unbridged, `new WebSocket('ws://192.0.2.1/')`), 'SecurityError: The operation is insecure.');
}

// socketDropFiresErrorThenClose: a connection that fails or drops fires error, then close with 1006, as in a browser;
// so does a port that goes without a word, and a close before the socket opened.
{
    const shim = socketShim();
    shim.run(`watch(new WebSocket('wss://x.test/')); sockets[0].deliver({ opened: { protocol: '' } });
      sockets[0].deliver({ closed: { code: 1006, reason: '', wasClean: false } }); sockets[0].drop();`);
    assert.equal(shim.run('seen.splice(0).join(" | ")'), 'open 1 | error 3 | close 3 1006 "" false');
    shim.run(`globalThis.ws = watch(new WebSocket('wss://x.test/')); sockets[1].deliver({ opened: { protocol: '' } }); sockets[1].drop();`);
    assert.equal(shim.run('seen.splice(0).join(" | ") + " " + ws.readyState'), 'open 1 | error 3 | close 3 1006 "" false 3');
    shim.run(`watch(new WebSocket('wss://x.test/')); sockets[2].drop();`);
    assert.equal(shim.run('seen.splice(0).join(" | ")'), 'error 3 | close 3 1006 "" false');
    shim.run(`globalThis.ws = watch(new WebSocket('wss://x.test/')); ws.close();`);
    assert.equal(shim.run('ws.readyState + " " + seen.length'), '2 0');
    await tick();
    assert.equal(shim.run('JSON.stringify(sockets[3].posted[1])'), '{"close":{}}');
    shim.run(`sockets[3].deliver({ closed: { code: 1006, reason: '', wasClean: false } }); sockets[3].drop();`);
    assert.equal(shim.run('seen.splice(0).join(" | ")'), 'error 3 | close 3 1006 "" false');
    // A port Nook refuses to make fails the socket after the constructor returned.
    const portless = socketShim({ extra: ` chrome.runtime.connectNative = () => { throw new Error('refused'); };` });
    portless.run(`globalThis.ws = watch(new WebSocket('wss://x.test/'));`);
    assert.equal(portless.run('ws.readyState + " " + seen.length'), '0 0');
    await tick();
    assert.equal(portless.run('seen.join(" | ")'), 'error 3 | close 3 1006 "" false');
}

// socketBufferedAmount: what was sent and has not left yet, in bytes; Nook says what left. After closing a send counts and
// goes nowhere, as in a browser.
{
    const shim = socketShim();
    shim.run(`globalThis.ws = new WebSocket('wss://x.test/'); sockets[0].deliver({ opened: { protocol: '' } });
      ws.send('héllo'); ws.send(new ArrayBuffer(10)); ws.send(new Blob(['abc']));`);
    assert.equal(shim.run('ws.bufferedAmount'), 19);
    shim.run(`sockets[0].deliver({ sent: 6 }); sockets[0].deliver({ sent: 10 });`);
    assert.equal(shim.run('ws.bufferedAmount'), 3);
    await tick(); await tick();
    shim.run(`sockets[0].deliver({ sent: 3 }); ws.close();`);
    assert.equal(shim.run('ws.bufferedAmount'), 0);
    shim.run(`ws.send('xy')`);
    assert.equal(shim.run('ws.bufferedAmount + " " + sockets[0].posted.length'), '2 5');
}

// socketHandlersAndListeners: on<event> and addEventListener both, in the order they were set; a handler set again keeps
// its place, and null removes it. The constants are on the class and on each socket.
{
    const shim = socketShim();
    shim.run(`globalThis.order = []; globalThis.ws = new WebSocket('wss://x.test/');
      ws.onopen = () => order.push('onopen'); ws.addEventListener('open', () => order.push('listener'));
      ws.onmessage = () => order.push('first'); ws.addEventListener('message', e => order.push('listener ' + e.data)); ws.onmessage = e => order.push('onmessage ' + e.data);
      ws.onerror = () => order.push('onerror'); ws.onclose = e => order.push('onclose ' + e.code);
      ws.onerror = 'not a function';
      sockets[0].deliver({ opened: { protocol: '' } }); sockets[0].deliver({ text: 'm' });
      ws.onmessage = null; sockets[0].deliver({ text: 'n' });
      sockets[0].deliver({ closed: { code: 1006, reason: '', wasClean: false } });`);
    assert.equal(shim.run('order.join(" | ")'), 'onopen | listener | onmessage m | listener m | listener n | onclose 1006');
    assert.equal(shim.run('[typeof ws.onopen, ws.onmessage, ws.onerror].join()'), 'function,,');
    assert.equal(shim.run('[WebSocket.CONNECTING, WebSocket.OPEN, WebSocket.CLOSING, WebSocket.CLOSED, ws.CONNECTING, ws.OPEN, ws.CLOSING, ws.CLOSED].join()'),
                 '0,1,2,3,0,1,2,3');
    assert.equal(thrown(shim, `(function () { 'use strict'; WebSocket.OPEN = 9; })()`).startsWith('TypeError'), true);
    assert.equal(shim.run(`['url', 'readyState', 'protocol', 'extensions', 'bufferedAmount', 'binaryType', 'onopen', 'send', 'close'].every(k => k in WebSocket.prototype && !Object.prototype.hasOwnProperty.call(ws, k))`), true);
}
// chrome.downloads, the part an export needs. The check plays Nook: it keeps each request and the extension's downloads,
// and writes nothing. `madeElsewhere` is a blob another page of the extension made, which Nook reads where it was made.
function downloadsNook() {
    return {
        items: [], asked: [], madeElsewhere: false,
        call(method, [first]) {
            this.asked.push({ method, first });
            if (method === 'search') return { result: this.items.filter(i => Object.keys(first || {}).every(k => i[k] === first[k])) };
            if (method !== 'download') return { error: 'downloads.' + method + ' is not available' };
            if (typeof first.filename === 'string' && first.filename.split('/').includes('..')) return { error: 'Invalid filename' };
            if (/^https?:/i.test(first.url)) return { error: 'downloads.download is not available for http(s) addresses' };
            const unread = /^blob:/.test(first.url) && first.data === undefined && !this.madeElsewhere;
            if (!/^(blob|data|https?):/.test(first.url) || unread) return { error: 'Invalid URL' };
            const id = this.items.length + 1;
            this.items.push({ id, url: first.url, filename: '/Users/me/Downloads/' + (first.filename || 'download'), state: 'complete' });
            return { result: id };
        },
    };
}
// A page of the extension, with URL.createObjectURL of its own. Its fetch fails as Claude 1.0.109's CSP makes it fail for a
// blob: or data: URL in Nook (measured), and downloads must not need it.
const downloading = (nook, { permissions = ['downloads'], before = '' } = {}) => load('chrome', 'extension', {
    permissions, globals: { NOOK_DOWNLOADS: nook, Blob, btoa }, before: `
  globalThis.fetched = [];
  globalThis.fetch = url => { fetched.push(url); return Promise.reject(new TypeError('Load failed')); };
  globalThis.URL = class extends URL {};
  let made = 0;
  URL.createObjectURL = () => 'blob:webkit-extension://abc/' + (++made);
  URL.revokeObjectURL = () => {};
  globalThis.ownCreate = URL.createObjectURL;
  ${before}` });
const downloadsAsked = nook => nook.asked.filter(a => a.method === 'download').map(a => a.first);

// downloadsHiddenWithoutPermission: no namespace for an extension that does not declare `downloads`, and Nook is never asked.
const undeclaredNook = downloadsNook();
const undeclared = downloading(undeclaredNook, { permissions: ['tabs'] });
assert.equal(undeclared.run('typeof chrome.downloads'), 'undefined');
assert.equal(undeclaredNook.asked.length, 0);

// The namespace: download, search and onChanged reach Nook. Every other member is the generic stub, which asks nobody.
const downloadNook = downloadsNook();
const dl = downloading(downloadNook);
assert.equal(dl.run(`[typeof chrome.downloads.download, typeof chrome.downloads.search, typeof chrome.downloads.onChanged.addListener,
  chrome.downloads.State.COMPLETE, chrome.downloads.InterruptReason.NETWORK_FAILED].join()`), 'function,function,function,complete,NETWORK_FAILED');
const downloadRequests = dl.run('nook.requests.length');
assert.equal(await dl.run('chrome.downloads.pause(1)'), undefined);
assert.equal(await dl.run('new Promise(done => chrome.downloads.cancel(1, () => done("called")))'), 'called');
dl.run('chrome.downloads.onCreated.addListener(() => {}); chrome.downloads.onDeterminingFilename.addListener(() => {})');
await pause(5);
assert.equal(dl.run('nook.requests.length') + ' ' + dl.run('nook.ports.length'), downloadRequests + ' 0');

// downloadReadsBlobInContext: a blob this page made is read from the Blob the shim kept for its URL, with no fetch, and its
// bytes and type cross once, as base64. The shim keeps it, under __nookCompat.blobs, until the URL is revoked.
dl.run(`globalThis.here = URL.createObjectURL(new Blob([new Uint8Array([71, 73, 70, 56, 57, 97, 0, 255])], { type: 'image/gif' }))`);
assert.equal(dl.run('__nookCompat.blobs[here] instanceof Blob'), true);
assert.equal(await dl.run(`chrome.downloads.download({ url: here, filename: 'here.gif', saveAs: false })`), 1);
let downloadSent = downloadsAsked(downloadNook).at(-1);
assert.deepEqual([downloadSent.url, downloadSent.filename, downloadSent.saveAs, downloadSent.mime], [dl.run('here'), 'here.gif', false, 'image/gif']);
assert.equal(downloadSent.data, Buffer.from([71, 73, 70, 56, 57, 97, 0, 255]).toString('base64'));
dl.run('URL.revokeObjectURL(here)');
assert.equal(dl.run('here in __nookCompat.blobs') + ' ' + dl.run('URL.createObjectURL({ source: "media" }) in __nookCompat.blobs'), 'false false');
// A data: URL goes as it is: Nook decodes it. An http(s) URL goes as it is, and Nook's refusal reaches the caller.
assert.equal(await dl.run(`chrome.downloads.download({ url: 'data:image/gif;base64,R0lGODlh', filename: 'data.gif' })`), 2);
downloadSent = downloadsAsked(downloadNook).at(-1);
assert.deepEqual([downloadSent.url, downloadSent.data, downloadSent.mime], ['data:image/gif;base64,R0lGODlh', undefined, undefined]);
assert.equal(await refusal(dl, `chrome.downloads.download({ url: 'https://example.com/a.gif' })`), 'downloads.download is not available for http(s) addresses');
assert.deepEqual([downloadsAsked(downloadNook).at(-1).url, downloadsAsked(downloadNook).at(-1).data], ['https://example.com/a.gif', undefined]);
assert.equal(dl.run('fetched.length'), 0);

// downloadHandsNookUnreadBlob: a blob: URL another page made goes to Nook as it is, to be read in the page that
// made it. One nobody can read, and a URL of a kind Nook does not take, are Chrome's `Invalid URL`.
downloadNook.madeElsewhere = true;
assert.equal(await dl.run(`chrome.downloads.download({ url: 'blob:webkit-extension://abc/offscreen-made', filename: 'r.gif' })`), 3);
downloadSent = downloadsAsked(downloadNook).at(-1);
assert.deepEqual([downloadSent.url, downloadSent.data, downloadSent.mime], ['blob:webkit-extension://abc/offscreen-made', undefined, undefined]);
downloadNook.madeElsewhere = false;
assert.equal(await refusal(dl, `chrome.downloads.download({ url: 'blob:webkit-extension://abc/revoked', filename: 'r.gif' })`), 'Invalid URL');
assert.equal(await refusal(dl, `chrome.downloads.download({ url: 'file:///etc/passwd' })`), 'Invalid URL');
assert.equal(await refusal(dl, `chrome.downloads.download({})`), 'Invalid URL');
assert.equal(downloadsAsked(downloadNook).at(-1).url, '');

// A name with folders goes to Nook as asked; Nook makes them inside the Downloads folder and refuses one that leaves it.
assert.equal(await dl.run(`chrome.downloads.download({ url: 'data:,x', filename: 'exports/2026/x.txt' })`), 4);
assert.equal(downloadsAsked(downloadNook).at(-1).filename, 'exports/2026/x.txt');
assert.equal(await refusal(dl, `chrome.downloads.download({ url: 'data:,x', filename: '../x.txt' })`), 'Invalid filename');

// callbackForms: download and search answer a callback, and a refusal sets runtime.lastError for the length of the callback.
const downloadCalled = code => dl.run(`new Promise(done => ${code})`);
assert.equal(await downloadCalled(`chrome.downloads.download({ url: 'data:,y', filename: 'y.txt' }, id => done(id))`), 5);
assert.equal(await downloadCalled(`chrome.downloads.download({ url: 'ftp://x/y' }, id => done(String(id) + ' ' + (chrome.runtime.lastError && nook.raised)))`),
             'undefined Invalid URL');
assert.equal(await downloadCalled(`chrome.downloads.search({ id: 1 }, items => done(items.map(i => i.id).join()))`), '1');
assert.equal(dl.run('chrome.runtime.lastError'), undefined);

// realCallerSequence: Claude 1.0.109's export, as measured. Its offscreen document made the URL; the worker downloads it,
// listens for the end and asks search at once. Nook answered once the file was written, so search already says complete.
downloadNook.madeElsewhere = true;
assert.equal(await dl.run(`(async () => {
  const id = await chrome.downloads.download({ url: 'blob:webkit-extension://abc/recording', filename: 'recording-1764240000000.gif', saveAs: false });
  if (typeof id !== 'number') return 'not a number: ' + id;
  return new Promise(resolve => {
    const listener = delta => {
      if (delta.id === id && delta.state && (delta.state.current === 'complete' || delta.state.current === 'interrupted')) {
        chrome.downloads.onChanged.removeListener(listener);
        resolve('heard ' + delta.state.current);
      }
    };
    chrome.downloads.onChanged.addListener(listener);
    chrome.downloads.search({ id }).then(([item]) => {
      if (item && item.state !== 'in_progress') { chrome.downloads.onChanged.removeListener(listener); resolve('searched ' + item.state); }
    });
  });
})()`), 'searched complete');
downloadNook.madeElsewhere = false;

// onChangedReachesListeners: the first listener tells Nook this context listens, and Nook's event reaches each listener.
dl.run(`globalThis.changes = []; chrome.downloads.onChanged.addListener(d => changes.push(JSON.stringify(d)))`);
await pause(5);
assert.ok(dl.run('nook.ports.at(-1).posted.at(-1).subscribe.includes("downloads.onChanged")'));
dl.run(`nook.post({ event: 'downloads.onChanged', args: [{ id: 9, state: { previous: 'in_progress', current: 'complete' } }] })`);
assert.equal(dl.run('changes.join()'), '{"id":9,"state":{"previous":"in_progress","current":"complete"}}');

// bothRoots: `browser` has the namespace too, and reaches the same Nook.
const twoRootsNook = downloadsNook();
const twoRootDownloads = downloading(twoRootsNook, { before: 'globalThis.browser = Object.assign({}, chrome);' });
assert.equal(await twoRootDownloads.run(`browser.downloads.download({ url: 'data:,z', filename: 'z.txt' })`), 1);
assert.equal(await twoRootDownloads.run('chrome.downloads.search({}).then(items => items.length)'), 1);
assert.equal(await twoRootDownloads.run('browser.downloads.pause(1)'), undefined);
assert.equal(downloadsAsked(twoRootsNook).length, 1);

// blobStoreOnlyWhereNeeded: the wrap of URL.createObjectURL is there only for an extension that declares `downloads`, and
// never in a content script.
assert.equal(undeclared.run('URL.createObjectURL === ownCreate') + ' ' + dl.run('URL.createObjectURL === ownCreate'), 'true false');
const contentDownloads = load('chrome', 'content', { globals: { Blob }, before: `
  chrome.runtime.getManifest = () => ({ name: 'N', version: '1.2', permissions: ['downloads'] });
  globalThis.URL = class extends URL {};
  URL.createObjectURL = () => 'blob:https://site.test/1';
  globalThis.ownCreate = URL.createObjectURL;` });
assert.equal(contentDownloads.run('URL.createObjectURL === ownCreate'), true);

// A download's end, as Nook tells it: right after its answer, to the ports that subscribed to it only. The shim's timers
// are counted: none may stay armed once nothing is held.
function heldDownloads() {
    const nook = downloadsNook(), live = new Set();
    const timers = {
        setTimeout: (f, ms) => { const t = setTimeout(() => { live.delete(t); f(); }, ms); live.add(t); return t; },
        clearTimeout: t => { live.delete(t); clearTimeout(t); },
    };
    const shim = load('chrome', 'extension', { permissions: ['downloads'], globals: { NOOK_DOWNLOADS: nook, Blob, btoa, ...timers }, before: `
      globalThis.order = [];
      const connect = chrome.runtime.connectNative, sendNative = chrome.runtime.sendNativeMessage;
      chrome.runtime.connectNative = application => {
        const port = connect(application), post = port.postMessage;
        port.postMessage = function (m) { order.push('subscribe ' + (m.subscribe || []).join('+')); return post.call(this, m); };
        return port;
      };
      globalThis.emitChange = m => nook.ports.filter(p => ((p.posted.at(-1) || {}).subscribe || []).includes(m.event)).forEach(p => p.deliver(m));
      chrome.runtime.sendNativeMessage = function (application, request, callback) {
        if (callback || request.api !== 'downloads') return sendNative.apply(this, arguments);
        order.push('request ' + request.method);
        return sendNative.call(this, application, request).then(reply => {
          if (request.method === 'download' && typeof reply.result === 'number') {
            emitChange({ event: 'downloads.onChanged', args: [{ id: reply.result, state: { previous: 'in_progress', current: 'complete' } }] });
          }
          return reply;
        });
      };` });
    return { shim, live };
}
// The announced set: what this context last told Nook it listens for.
const announced = held => held.shim.run('order.filter(o => o.startsWith("subscribe")).at(-1)');
const recorder = name => `globalThis.${name} = []; chrome.downloads.onChanged.addListener(function listener(d) { ${name}.push(d.id + ' ' + d.state.current); })`;
// heldChangeListenerBefore: a listener added before download() hears the end once, as it comes.
const heldBefore = heldDownloads();
heldBefore.shim.run(recorder('heard'));
assert.equal(await heldBefore.shim.run(`chrome.downloads.download({ url: 'data:,a', filename: 'a.txt' })`), 1);
await pause(20);
assert.equal(heldBefore.shim.run('heard.join()'), '1 complete');
// heldChangeListenerInThen: the shim subscribed before the request went out, and a listener added in the answer's then
// hears the end once.
const heldThen = heldDownloads();
assert.equal(await heldThen.shim.run(`chrome.downloads.download({ url: 'data:,b', filename: 'b.txt' }).then(id => new Promise(done => {
  ${recorder('heard')};
  setTimeout(() => done(heard.join()), 30);
}))`), '1 complete');
assert.equal(heldThen.shim.run('order.slice(0, 2).join()'), 'subscribe downloads.onChanged,request download');
// heldChangeRealCaller: Claude 1.0.109's listener, which removes itself on the end, added in the answer's then.
const heldOnce = heldDownloads();
assert.equal(await heldOnce.shim.run(`chrome.downloads.download({ url: 'data:,o', filename: 'o.txt' }).then(id => new Promise(done => {
  const t = d => { if (d.id === id && d.state.current === 'complete') { chrome.downloads.onChanged.removeListener(t); done('ended ' + id); } };
  chrome.downloads.onChanged.addListener(t);
  setTimeout(() => done('waited'), 500);
}))`), 'ended 1');
// heldChangeEveryLateListener: two downloads started together, each listening in its own then, each hear their own end,
// and each other's, which they ignore by id.
const heldPair = heldDownloads();
assert.equal(String(await heldPair.shim.run(`globalThis.pair = { a: [], b: [] };
  Promise.all(['a', 'b'].map(k => chrome.downloads.download({ url: 'data:,' + k, filename: k + '.txt' }).then(id => new Promise(done => {
    chrome.downloads.onChanged.addListener(d => { pair[k].push(d.id); if (d.id === id && d.state.current === 'complete') done(k + ' ' + id); });
    setTimeout(() => done(k + ' waited'), 500);
  }))))`)), 'a 1,b 2');
assert.equal(heldPair.shim.run('pair.a.sort().join() + " " + pair.b.sort().join()'), '1,2 1,2');
// heldChangeHeardIsHeldToo: the race of two downloads started together, staged: the second's end comes while only the
// first one's listener is there, and the second's listener, added just after, still gets it.
const heldRace = heldDownloads();
heldRace.shim.run(`globalThis.race = { a: [], b: [] }; chrome.downloads.onChanged.addListener(d => race.a.push(d.id));`);
await pause(5);
heldRace.shim.run(`emitChange({ event: 'downloads.onChanged', args: [{ id: 5, state: { previous: 'in_progress', current: 'complete' } }] })`);
heldRace.shim.run(`chrome.downloads.onChanged.addListener(d => race.b.push(d.id));`);
await pause(20);
assert.equal(heldRace.shim.run('race.a.join() + " " + race.b.join()'), '5 5');
// heldChangeSurvivesListener: with two ends held, a listener that removes itself on its first change, and one that throws,
// cost a later listener none of them; each gets each change once.
const heldSelf = heldDownloads();
await heldSelf.shim.run(`globalThis.got = { first: [], second: [], third: [] };
  Promise.all([chrome.downloads.download({ url: 'data:,x', filename: 'x.txt' }), chrome.downloads.download({ url: 'data:,y', filename: 'y.txt' })])`);
heldSelf.shim.run(`chrome.downloads.onChanged.addListener(function once(d) { got.first.push(d.id); chrome.downloads.onChanged.removeListener(once); });
  chrome.downloads.onChanged.addListener(d => { got.second.push(d.id); throw new Error('a listener fails'); });`);
await pause(20);
heldSelf.shim.run(`chrome.downloads.onChanged.addListener(d => got.third.push(d.id));`);
await pause(20);
assert.equal(heldSelf.shim.run('JSON.stringify(got)'), '{"first":[1],"second":[1,2],"third":[1,2]}');
assert.equal(heldSelf.live.size, 2);
// heldChangeRemovedBeforeHandover: a listener removed before its held change was handed to it, and added again within
// the hold, hears that change, once.
const heldBack = heldDownloads();
assert.equal(await heldBack.shim.run(`chrome.downloads.download({ url: 'data:,r', filename: 'r.txt' })`), 1);
heldBack.shim.run(`globalThis.back = []; globalThis.f = d => back.push(d.id);
  chrome.downloads.onChanged.addListener(f); chrome.downloads.onChanged.removeListener(f);`);
await pause(20);
heldBack.shim.run(`chrome.downloads.onChanged.addListener(f); chrome.downloads.onChanged.removeListener(f); chrome.downloads.onChanged.addListener(f);`);
await pause(20);
assert.equal(heldBack.shim.run('back.join()'), '1');
// heldChangeOwnTimer: each change is held 2 s of its own, counted from when it came.
const heldStagger = heldDownloads();
assert.equal(await heldStagger.shim.run(`chrome.downloads.download({ url: 'data:,s', filename: 's.txt' })`), 1);
// A listener of the extension's own comes and goes: the shim stays subscribed while the end is held.
heldStagger.shim.run(`globalThis.brief = d => {}; chrome.downloads.onChanged.addListener(brief); chrome.downloads.onChanged.removeListener(brief);`);
await pause(1500);
heldStagger.shim.run(`emitChange({ event: 'downloads.onChanged', args: [{ id: 9, state: { previous: 'in_progress', current: 'interrupted' } }] })`);
assert.equal(heldStagger.live.size, 2);
// heldChangeDropped: a download nobody listened for.
const heldLate = heldDownloads();
assert.equal(await heldLate.shim.run(`chrome.downloads.download({ url: 'data:,c', filename: 'c.txt' })`), 1);
await pause(800);
heldStagger.shim.run(recorder('late'));
await pause(20);
assert.equal(heldStagger.shim.run('late.join()'), '9 interrupted');
await pause(1500);
// Nothing is held any more, and no timer is left. A context with a listener of the extension's own stays subscribed; one
// whose end was handed over or dropped, and whose listeners went, no longer is, so Nook wakes no worker for it.
for (const [name, held] of Object.entries({ heldBefore, heldThen, heldOnce, heldPair, heldRace, heldSelf, heldBack, heldStagger, heldLate })) {
    assert.equal(held.live.size, 0, name + ' left a timer armed');
}
assert.deepEqual([heldBefore, heldThen, heldPair, heldRace, heldSelf, heldStagger].map(announced), Array(6).fill('subscribe downloads.onChanged'));
assert.deepEqual([heldOnce, heldLate].map(announced), ['subscribe ', 'subscribe ']);
heldLate.shim.run(recorder('heard'));
await pause(20);
assert.equal(heldLate.shim.run('heard.length'), 0);
assert.equal(announced(heldLate), 'subscribe downloads.onChanged');

// downloadTrimsURL: white space around the address is no part of it, as the URL standard reads it.
assert.equal(await dl.run(`(globalThis.padded = URL.createObjectURL(new Blob(['pad'], { type: 'text/plain' }))) && chrome.downloads.download({ url: ' \\n' + padded + '\\t ' }).then(id => typeof id)`), 'number');
assert.deepEqual([downloadsAsked(downloadNook).at(-1).url, downloadsAsked(downloadNook).at(-1).mime], [dl.run('padded'), 'text/plain']);

// largeDownload: a GIF of tens of megabytes is read here and crosses whole.
const bigNook = downloadsNook();
const bigDownload = downloading(bigNook);
bigDownload.run(`globalThis.bigBytes = new Uint8Array(30 << 20);
  for (let i = 0; i < bigBytes.length; i += 4093) bigBytes[i] = i & 255;
  globalThis.big = URL.createObjectURL(new Blob([bigBytes], { type: 'image/gif' }));`);
assert.equal(await bigDownload.run(`chrome.downloads.download({ url: big, filename: 'big.gif' })`), 1);
assert.ok(downloadsAsked(bigNook)[0].data === Buffer.from(bigDownload.run('bigBytes.buffer')).toString('base64'), 'the large download crossed changed');

// A side panel's frame of one of the extension's own sites, which Nook shows in a view of its own laid over the frame.
// The page keeps the frame's first, empty document, whose window is the page's to reach; the shim relays through
// Nook's handler, which only a side panel of a store build has. A stand-in for that page: one frame, and observers the
// check can fire.
function framePage({ handler = true, kind = 'extension', top = true, frozen = false } = {}) {
    const posted = [], warned = [], resizers = [];
    const page = load('chrome', kind, { permissions: ['sidePanel'], globals: { ...dom, Event, CustomEvent, RECORD: m => posted.push(JSON.parse(JSON.stringify(m))), WARNED: warned, RESIZERS: resizers,
                                                                                HANDLER: handler, TOP: top, FROZEN: frozen }, before: `
      globalThis.MessageEvent = class MessageEvent extends Event {
        constructor(type, init) { super(type); Object.assign(this, { data: init.data, origin: init.origin, source: init.source, ports: init.ports || [] }); }
      };
      const target = new EventTarget();
      globalThis.addEventListener = (type, f, o) => target.addEventListener(type, f, o);
      globalThis.removeEventListener = (type, f, o) => target.removeEventListener(type, f, o);
      globalThis.dispatchEvent = e => target.dispatchEvent(e);
      globalThis.top = TOP ? globalThis : {};
      console.warn = (...args) => WARNED.push(args.join(' '));
      globalThis.ResizeObserver = class { constructor(f) { this.f = f; RESIZERS.push(f); } observe() {} disconnect() { RESIZERS.splice(RESIZERS.indexOf(this.f), 1); } };
      globalThis.ownPost = function postMessage() { ownPost.calls = (ownPost.calls || 0) + 1; };
      globalThis.frameWindow = {};
      Object.defineProperty(frameWindow, 'postMessage', { value: ownPost, writable: !FROZEN, configurable: true });
      globalThis.frame = { src: 'https://site.test/chat?x=1', contentWindow: frameWindow, isConnected: true, clientLeft: 0, clientTop: 0,
        clientWidth: 300, clientHeight: 500, rect: { left: 10, top: 40 }, style: { paddingLeft: '0px', paddingRight: '0px', paddingTop: '0px', paddingBottom: '0px', visibility: 'visible' },
        attributes: { allow: 'clipboard-write; microphone', sandbox: 'allow-scripts allow-same-origin', name: 'opened=1' },
        getAttribute(k) { return k in this.attributes ? this.attributes[k] : null; }, getBoundingClientRect() { return this.rect; } };
      globalThis.document = Object.assign(new EventTarget(), { documentElement: {}, getElementsByTagName: t => t === 'iframe' ? [frame] : [] });
      globalThis.getComputedStyle = el => el.style;
      if (HANDLER) globalThis.webkit = { messageHandlers: { nookFrameHost: { postMessage(m) { RECORD(m); } } } };` });
    return Object.assign(page, { posted, warned, resizers,
        // Nook dispatches its requests on the page's window and reads what a listener answered.
        nook(d) { page.context.D = d; return page.run(`dispatchEvent(new CustomEvent('nook-frame', { detail: D })); D.answer`); } });
}
const SITE = 'https://site.test/chat?x=1';
const ops = (page, op) => page.posted.filter(m => m.op === op);

// hostedFrameOnlyInSidePanelPage: no handler (any other page of the extension), a content script and a frame of the panel
// host nothing, and leave the frame's window alone; an address no frame of the page has is not hosted either.
for (const elsewhere of [framePage({ handler: false }), framePage({ kind: 'content' }), framePage({ top: false })]) {
    assert.equal(elsewhere.nook({ op: 'host', token: 't', url: SITE }), undefined);
    assert.equal(elsewhere.run('frameWindow.postMessage === ownPost'), true);
}
const panelPage = framePage();
assert.equal(panelPage.nook({ op: 'host', token: 't0', url: 'https://site.test/other' }), null);
// A frame whose window the page cannot change (a sandbox without allow-same-origin) stays as it is.
assert.equal(framePage({ frozen: true }).nook({ op: 'host', token: 't', url: SITE }), null);
// The panel's frame: Nook learns its box and the attributes the wrapper carries over.
assert.deepEqual({ ...panelPage.nook({ op: 'host', token: 't1', url: SITE + '#top' }) }, { allow: 'clipboard-write; microphone',
    sandbox: 'allow-scripts allow-same-origin', name: 'opened=1', state: 'shown', x: 10, y: 40, width: 300, height: 500 });
assert.equal(panelPage.run('frameWindow.postMessage === ownPost'), false);
// Its own empty document shows nothing under Nook's view.
assert.equal(panelPage.run('frame.style.opacity'), '0');

// hostedFramePostsThroughNook: the extension's postMessage to the frame goes to Nook, for `*` or the site's origin only,
// with its ports, which then carry both ways; the frame's own postMessage is never called.
panelPage.run(`globalThis.pipe = new MessageChannel(); globalThis.heard = []; pipe.port1.onmessage = e => heard.push(e.data);
  frameWindow.postMessage({ type: 'PARENT_CAPABILITIES', tools: [1] }, 'https://site.test', [pipe.port2]);
  frameWindow.postMessage({ type: 'ANY' }, '*');
  frameWindow.postMessage({ type: 'BY_OPTIONS' }, { targetOrigin: 'https://site.test/somewhere' });
  frameWindow.postMessage({ type: 'ELSEWHERE' }, 'https://other.test');
  frameWindow.postMessage({ type: 'OWN_ORIGIN' }, '/');
  frameWindow.postMessage({ type: 'NO_ORIGIN' });`);
assert.deepEqual(ops(panelPage, 'post'), [
    { op: 'post', token: 't1', data: '{"type":"PARENT_CAPABILITIES","tools":[1]}', targetOrigin: 'https://site.test', ports: ['p0'] },
    { op: 'post', token: 't1', data: '{"type":"ANY"}', targetOrigin: '*', ports: [] },
    { op: 'post', token: 't1', data: '{"type":"BY_OPTIONS"}', targetOrigin: 'https://site.test/somewhere', ports: [] }]);
assert.equal(panelPage.run('ownPost.calls'), undefined);
panelPage.run(`pipe.port1.postMessage({ type: 'PARENT_EVENT', eventName: 'CURRENT_TAB' })`);
await pause(20);
assert.deepEqual(ops(panelPage, 'port'), [{ op: 'port', token: 't1', key: 'p0', data: '{"type":"PARENT_EVENT","eventName":"CURRENT_TAB"}' }]);
panelPage.nook({ op: 'port', token: 't1', key: 'p0', data: '{"type":"TOOL_CALL","requestId":"r1"}' });
panelPage.nook({ op: 'port', token: 'stale', key: 'p0', data: '{"type":"FORGED"}' });
await pause(20);
assert.deepEqual(panelPage.run('JSON.stringify(heard)'), '[{"type":"TOOL_CALL","requestId":"r1"}]');

// hostedFrameMessageArrivesWithOriginAndSource: what the site posted to its parent is a message on the page's window from
// the frame's window, with the site's real origin; its ports carry back through Nook. A stale token delivers nothing.
panelPage.run(`globalThis.got = []; addEventListener('message', e => { got.push([e.data.type, e.origin, e.source === frameWindow, e.ports.length].join(' ')); globalThis.childPort = e.ports[0]; });`);
panelPage.nook({ op: 'message', token: 't1', data: '{"type":"CLAUDE_AI_READY","supports_tool_result_notices":true}', origin: 'https://site.test', ports: ['f0'] });
panelPage.nook({ op: 'message', token: 'stale', data: '{"type":"FORGED"}', origin: 'https://site.test', ports: [] });
assert.equal(panelPage.run('got.join()'), 'CLAUDE_AI_READY https://site.test true 1');
panelPage.run(`childPort.postMessage({ type: 'PERMISSION_RESPONSE', allowed: true })`);
await pause(20);
assert.deepEqual(ops(panelPage, 'port').at(-1), { op: 'port', token: 't1', key: 'f0', data: '{"type":"PERMISSION_RESPONSE","allowed":true}' });

// hostedFrameUnserializableIsDropped: a message JSON cannot carry is dropped with one warning that names its type, and
// nothing throws into the extension's code; the next message crosses.
const postsBefore = ops(panelPage, 'post').length;
assert.equal(panelPage.run(`const cycle = { type: 'CYCLE' }; cycle.self = cycle; frameWindow.postMessage(cycle, '*'); frameWindow.postMessage(10n, '*'); 'no throw'`), 'no throw');
assert.deepEqual(panelPage.warned, ['Nook: a message to the hosted frame cannot cross as JSON and was dropped: CYCLE',
                                    'Nook: a message to the hosted frame cannot cross as JSON and was dropped: bigint']);
panelPage.run(`frameWindow.postMessage({ type: 'AFTER' }, '*')`);
assert.deepEqual(ops(panelPage, 'post').slice(postsBefore).map(m => m.data), ['{"type":"AFTER"}']);
// The same on a port.
panelPage.run(`{ const cycle = { type: 'PORT_CYCLE' }; cycle.self = cycle; pipe.port1.postMessage(cycle); }`);
await pause(20);
assert.equal(panelPage.warned.at(-1), 'Nook: a message to the hosted frame cannot cross as JSON and was dropped: PORT_CYCLE');

// Nook could not show the frame after all: the page has its frame back, and a host request binds it again.
const takenBack = framePage();
takenBack.nook({ op: 'host', token: 'u1', url: SITE });
takenBack.nook({ op: 'unhost', token: 'stale' });
assert.equal(takenBack.run('frameWindow.postMessage === ownPost'), false);
takenBack.nook({ op: 'unhost', token: 'u1' });
assert.equal(takenBack.run('frameWindow.postMessage === ownPost && frame.style.opacity === undefined'), true);
assert.equal(takenBack.nook({ op: 'host', token: 'u2', url: SITE }).state, 'shown');

// hostedFrameReportsBox: a change that may move the frame is measured once, in the next turn, and reported only when the
// box or its state changed: shown, hidden when it takes no room, gone once it left the page, after which the frame's
// window has its own postMessage back and nothing more is reported.
const boxes = () => ops(panelPage, 'box').map(m => [m.state, m.x, m.y, m.width, m.height].join(' '));
const resized = () => panelPage.resizers.slice().forEach(f => f([]));
resized();
await pause(10);
assert.deepEqual(boxes(), []);
panelPage.run(`frame.rect = { left: 10, top: 64 }; frame.clientHeight = 476;`);
resized(); resized();
await pause(10);
assert.deepEqual(boxes(), ['shown 10 64 300 476']);
panelPage.run(`frame.clientWidth = 0; dispatchEvent(new Event('resize'))`);
await pause(10);
panelPage.run(`frame.clientWidth = 280; frame.style.paddingLeft = '4px'; frame.style.paddingTop = '2px'; dispatchEvent(new Event('resize'))`);
await pause(10);
assert.deepEqual(boxes(), ['shown 10 64 300 476', 'hidden 10 64 0 476', 'shown 14 66 276 474']);
await pause(30);
assert.equal(boxes().length, 3);
panelPage.run(`frame.isConnected = false; dispatchEvent(new Event('resize'))`);
await pause(10);
assert.deepEqual(boxes().at(-1), 'gone 0 0 0 0');
assert.equal(panelPage.run('frameWindow.postMessage === ownPost && frame.style.opacity === undefined'), true);
panelPage.run(`frame.isConnected = true; dispatchEvent(new Event('resize'))`);
resized();
await pause(10);
assert.equal(boxes().length, 4);

// runtime.onInstalled: WebKit says "install" for every load after its controller's first five seconds, an enable among them
// (measured). Such an event waits for what Nook says the load was.
async function lifecycle(kind, details, { listen = 'both', setTimeout: timer, previousVersion } = {}) {
  const answer = kind === undefined || kind === 'never' ? kind : Object.assign({ kind }, previousVersion ? { previousVersion } : {});
  const page = load('chrome', 'extension', {
    before: 'chrome.runtime.onInstalled = liveEvent(); chrome.runtime.onStartup = liveEvent();' + (answer === undefined ? '' : `nook.load = ${JSON.stringify(answer)};`),
    globals: timer ? { setTimeout: timer } : {} });
  page.run(`globalThis.heard = []`);
  if (listen !== 'startup') page.run(`chrome.runtime.onInstalled.addListener(d => heard.push('installed ' + d.reason + ' ' + (d.previousVersion || '-')))`);
  if (listen !== 'installed') page.run(`chrome.runtime.onStartup.addListener(() => heard.push('startup'))`);
  page.run(details ? `chrome.runtime.onInstalled.fire(${JSON.stringify(details)})` : `chrome.runtime.onStartup.fire()`);
  await pause(10);
  return { heard: page.run('heard.join()'), asked: page.run(`nook.requests.filter(r => r.endsWith(' nook.load')).length`), run: page.run };
}
const installEvent = { reason: 'install' };
let life = await lifecycle('install', installEvent);
assert.deepEqual([life.heard, life.asked], ['installed install -', 1]);
// An update to the same version, which WebKit cannot tell from an install, is the update Chrome reports, from the version
// that ran before; the manifest's when Nook does not say.
assert.equal((await lifecycle('update', installEvent, { previousVersion: '1.1' })).heard, 'installed update 1.1');
assert.equal((await lifecycle('update', installEvent)).heard, 'installed update 1.2');
// Enabled again: nothing, as in Chrome.
assert.equal((await lifecycle('enable', installEvent)).heard, '');
// A set that started late: onStartup once, which WebKit never fires then, and no onInstalled.
assert.equal((await lifecycle('launch', installEvent)).heard, 'startup');
assert.equal((await lifecycle('launch', installEvent, { listen: 'startup' })).heard, 'startup');
assert.equal((await lifecycle('launch', installEvent, { listen: 'installed' })).heard, '');
// A set that started early: WebKit's own onStartup goes through, and nothing is asked.
life = await lifecycle('launch', null);
assert.deepEqual([life.heard, life.asked], ['startup', 0]);
// A version change is an update whatever the load was, and goes at once.
life = await lifecycle('enable', { reason: 'update', previousVersion: '1.0' });
assert.deepEqual([life.heard, life.asked], ['installed update 1.0', 0]);
// Nook does not know the load, or fails the question: the event goes as WebKit gave it.
assert.equal((await lifecycle(undefined, installEvent)).heard, 'installed install -');
// A Nook that never answers: after ten seconds, as WebKit gave it.
const tenSeconds = [];
life = await lifecycle('never', installEvent, { setTimeout: (f, ms) => (ms >= 1000 ? tenSeconds.push([f, ms]) : setTimeout(f, ms)) });
assert.equal(life.heard, '');
assert.deepEqual(tenSeconds.map(t => t[1]), [10000]);
tenSeconds.forEach(t => t[0]());
await pause(10);
assert.equal(life.run('heard.join()'), 'installed install -');
// The shim's own listener is not the extension's; a listener removed before the answer is not called; one question for all.
life = await lifecycle('install', null, { listen: 'startup' });
assert.equal(life.run('chrome.runtime.onInstalled.hasListeners()'), false);
life.run(`const a = d => heard.push('a'), b = d => heard.push('b'); chrome.runtime.onInstalled.addListener(a); chrome.runtime.onInstalled.addListener(b);
  chrome.runtime.onInstalled.fire({ reason: 'install' }); chrome.runtime.onInstalled.removeListener(a); chrome.runtime.onInstalled.fire({ reason: 'install' })`);
await pause(10);
assert.equal(life.run('heard.join()'), 'startup,b,b');
assert.equal(life.run(`nook.requests.filter(r => r.endsWith(' nook.load')).length`), 1);

console.log('extension compat shim: all checks passed');
// The relay's message ports stay open, and would keep the process alive.
process.exit(0);
