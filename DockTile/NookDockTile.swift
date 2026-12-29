// Licensed under GPL-3.0. See LICENSE.
//
//  NookDockTile.swift
//  NookDockTile
//
//  Created by Bain Gurley on 28/12/2026.
//

import AppKit

/// Loaded by the Dock, not by Nook: draws the chosen app icon while Nook is not running.
@objc(NookDockTile)
final class NookDockTile: NSObject, NSDockTilePlugIn {
    private var observer: NSObjectProtocol?

    /// Nook.app, from Contents/PlugIns/NookDockTile.plugin inside it.
    private let host = Bundle(url: Bundle(for: NookDockTile.self).bundleURL
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())

    func setDockTile(_ dockTile: NSDockTile?) {
        if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
        observer = nil
        guard let dockTile, let id = host?.bundleIdentifier else { return }

        observer = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("\(id).appIconChanged"), object: nil, queue: .main
        ) { [weak self] _ in self?.draw(on: dockTile, id: id) }
        draw(on: dockTile, id: id)
    }

    /// A missing or unknown choice clears the tile, which shows the bundle's own icon.
    private func draw(on dockTile: NSDockTile, id: String) {
        CFPreferencesAppSynchronize(id as CFString)
        let choice = CFPreferencesCopyAppValue("settings.appIcon" as CFString, id as CFString) as? String
        let image = choice
            .flatMap { host?.url(forResource: "AppIcon-\($0)", withExtension: "png") }
            .flatMap { NSImage(contentsOf: $0) }
        dockTile.contentView = image.map { NSImageView(image: $0) }
        dockTile.display()
    }
}
