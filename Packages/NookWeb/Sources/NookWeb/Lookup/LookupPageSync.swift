// Licensed under GPL-3.0. See LICENSE.
//
//  LookupPageSync.swift
//  NookWeb
//
//  Brings an open lookup page up to date block by block, so it fills in without a reload: where
//  the person has scrolled to and what they have opened stay. Nook runs the script in its own
//  script world; the page itself has none.
//

import Foundation

public enum LookupPageSync {
    /// Arguments `id` (the record's), `html` (`LookupPageRenderer.body`) and `title`. A tab can move
    /// on between the asking and the running, so the page itself is checked for being the lookup's. True once the page holds them.
    static let script = """
        if (location.protocol !== 'file:' || !location.pathname.endsWith('/' + id + '/page.html')) return false;
        const main = document.querySelector('main');
        if (!main) return false;
        const made = document.createElement('template');
        made.innerHTML = html;
        // Only what is added from here on fades in: a page opened finished is all there at once.
        document.documentElement.dataset.live = '';
        // As written: without what the person opened, or what has faded in already.
        const plain = block => {
          const copy = block.cloneNode(true);
          for (const one of [copy, ...copy.querySelectorAll('*')]) {
            one.removeAttribute('data-reveal');
            if (one.localName === 'details') one.removeAttribute('open');
          }
          return copy;
        };
        const sync = (old, next) => {
          let at = old.firstElementChild;
          for (const want of [...next.children]) {
            let have = [...old.children].find(block => block.id === want.id);
            if (!have) {
              have = document.importNode(want, true);
              old.insertBefore(have, at);
            } else {
              if (have === at) at = at.nextElementSibling; else old.insertBefore(have, at);
              if ('parts' in want.dataset && 'parts' in have.dataset) {
                have.className = want.className;
                sync(have, want);
              } else if (!plain(have).isEqualNode(plain(want))) {
                const fresh = document.importNode(want, true);
                fresh.removeAttribute('data-reveal');
                if (have.querySelector('details[open]')) fresh.querySelector('details')?.setAttribute('open', '');
                have.replaceWith(fresh);
              }
            }
          }
          while (at) { const gone = at; at = at.nextElementSibling; gone.remove(); }
        };
        sync(main, made.content);
        document.title = title;
        return true;
        """
}
