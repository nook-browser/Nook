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
}
