// Licensed under GPL-3.0. See LICENSE.
//
//  CommittedAddress.swift
//  Nook
//
//  The address of the document a page shows (`PageSession.committedURL`), which chrome.debugger
//  decides access on. Foundation only, so CommittedAddressCheck compiles it as it is.
//

import Foundation

enum CommittedAddress {
    /// The committed address after the page changed its own address to `new`. Such a change never leaves its origin,
    /// and while another load is pending WebKit can name that load as the view's address, so `new` of another origin
    /// leaves `committed` as it was.
    static func afterSameDocumentChange(to new: URL, from committed: URL?) -> URL? {
        guard let committed, new.scheme?.lowercased() == committed.scheme?.lowercased(),
              new.host?.lowercased() == committed.host?.lowercased(), new.port == committed.port else { return committed }
        return new
    }

    /// A page changed its own address in a view of it, which now names `view` (a pending load's address, once one has
    /// started) while the view's history item names `item` (the page's own). The session's address follows the view;
    /// the committed one follows the page whether the session's changes or not: with a load pending, the session already
    /// shows that load's address. Returns the session's new address, nil when it stays `shown`, and the committed one.
    static func afterSameDocumentChange(view: URL, item: URL?, shown: URL, committed: URL?) -> (shown: URL?, committed: URL?) {
        (view.absoluteString != shown.absoluteString ? view : nil, afterSameDocumentChange(to: item ?? view, from: committed))
    }
}
