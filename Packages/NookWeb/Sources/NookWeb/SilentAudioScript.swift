// Licensed under GPL-3.0. See LICENSE.
//
//  SilentAudioScript.swift
//  Nook
//
//  A running AudioContext keeps the output device open while it renders silence. In a hidden
//  tab this script suspends a context that has nothing to play and wakes it when a sound starts.
//

import WebKit

enum SilentAudioScript {
    /// How long a hidden page's context sits with nothing to play before it is suspended.
    static let grace = 30_000

    static var userScript: WKUserScript {
        WKUserScript(source: source(grace: grace), injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
    }

    /// `grace` is in milliseconds.
    static func source(grace: Int) -> String {
        """
        // Nook Silent Audio
        (() => {
            const Ctx = window.AudioContext;
            if (!Ctx || window.__nookSilentAudioLoaded) return;
            Object.defineProperty(window, '__nookSilentAudioLoaded', { value: true });
            const info = new WeakMap(), refs = new Set();
            const suspend = Ctx.prototype.suspend, resume = Ctx.prototype.resume;

            // Nothing in the context can make a sound: no source is playing and every source
            // is one whose start this script sees.
            const idle = (ctx, i) => ctx.state === 'running' && !i.keep && !i.left && !i.playing
                && i.media.every(el => el.paused || el.ended);

            const settle = ctx => {
                const i = info.get(ctx);
                clearTimeout(i.timer);
                if (!document.hidden || !idle(ctx, i)) return;
                i.timer = setTimeout(() => {
                    if (!document.hidden || !idle(ctx, i)) return;
                    // The page woke a context this script suspended and played nothing: leave
                    // it alone until the tab is shown, or the two would take turns forever.
                    if (i.asked) { i.asked = false; i.left = true; return; }
                    i.ours = true;
                    suspend.call(ctx).catch(() => {});
                }, \(grace));
            };

            const track = ctx => {
                let i = info.get(ctx);
                if (!i) {
                    i = { playing: 0, media: [], keep: false, left: false, ours: false, asked: false, timer: 0 };
                    info.set(ctx, i);
                    refs.add(new WeakRef(ctx));
                    ctx.addEventListener('statechange', () => settle(ctx));
                }
                return i;
            };

            const wake = ctx => {
                if (!(ctx instanceof Ctx)) return;
                const i = track(ctx);
                i.asked = false;
                if (i.ours) { i.ours = false; resume.call(ctx).catch(() => {}); }
                settle(ctx);
            };

            // Runs `fn(self, args)` after a call or a construction that did not throw.
            const tap = (owner, name, fn) => {
                const original = owner && owner[name];
                if (typeof original !== 'function') return;
                const then = (value, self, args) => { try { fn(self, args); } catch (e) {} return value; };
                owner[name] = new Proxy(original, {
                    apply: (target, self, args) => then(Reflect.apply(target, self, args), self, args),
                    construct: (target, args, newTarget) => {
                        const made = Reflect.construct(target, args, newTarget);
                        return then(made, made, args);
                    },
                });
                if (original.prototype && original.prototype.constructor === original) original.prototype.constructor = owner[name];
            };

            tap(window, 'AudioContext', ctx => wake(ctx));
            if (window.webkitAudioContext === Ctx) window.webkitAudioContext = window.AudioContext;
            // What the page suspends is the page's to resume.
            tap(Ctx.prototype, 'suspend', ctx => { const i = info.get(ctx); if (i) i.ours = false; });
            tap(Ctx.prototype, 'resume', ctx => {
                const i = info.get(ctx);
                if (i && i.ours) { i.ours = false; i.asked = document.hidden; }
            });

            for (const name of ['AudioScheduledSourceNode', 'AudioBufferSourceNode', 'OscillatorNode', 'ConstantSourceNode']) {
                const proto = window[name] && window[name].prototype;
                if (!proto || !Object.hasOwn(proto, 'start')) continue;
                tap(proto, 'start', node => {
                    const ctx = node.context;
                    if (!(ctx instanceof Ctx)) return;
                    const i = track(ctx);
                    i.playing++;
                    node.addEventListener('ended', () => { i.playing--; settle(ctx); }, { once: true });
                    wake(ctx);
                });
            }

            const media = (ctx, el) => {
                if (!(ctx instanceof Ctx) || !el) return;
                track(ctx).media.push(el);
                el.addEventListener('play', () => wake(ctx));
                for (const type of ['pause', 'ended', 'emptied']) el.addEventListener(type, () => settle(ctx));
                wake(ctx);
            };
            tap(Ctx.prototype, 'createMediaElementSource', (ctx, args) => media(ctx, args[0]));
            tap(window, 'MediaElementAudioSourceNode', (node, args) => media(args[0], args[1] && args[1].mediaElement));

            // A stream, a worklet or a script processor can sound at any moment, and a stream
            // destination has a listener other than the speakers: never suspend such a context.
            const keep = ctx => { if (ctx instanceof Ctx) { track(ctx).keep = true; wake(ctx); } };
            for (const name of ['createMediaStreamSource', 'createMediaStreamDestination', 'createMediaStreamTrackSource', 'createScriptProcessor']) {
                tap(Ctx.prototype, name, keep);
            }
            for (const name of ['MediaStreamAudioSourceNode', 'MediaStreamAudioDestinationNode', 'MediaStreamTrackAudioSourceNode', 'AudioWorkletNode']) {
                tap(window, name, (node, args) => keep(args[0]));
            }

            document.addEventListener('visibilitychange', () => {
                for (const ref of refs) {
                    const ctx = ref.deref();
                    if (!ctx) { refs.delete(ref); continue; }
                    if (document.hidden) { settle(ctx); continue; }
                    info.get(ctx).left = false;
                    wake(ctx);
                }
            });
        })();
        """
    }
}
