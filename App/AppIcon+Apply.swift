// Licensed under GPL-3.0. See LICENSE.
//
//  AppIcon+Apply.swift
//  Nook
//
//  Created by Bain Gurley on 28/12/2026.
//

import AppKit
import NookSettings

extension AppIcon {
    /// Shows this icon in the Dock and app switcher, and tells the Dock tile plug-in, which
    /// draws it once Nook has quit. A nil image puts the bundle's own icon back.
    @MainActor func apply() {
        NSApp.applicationIconImage = resourceName.flatMap { NSImage(named: $0) }
        guard let id = Bundle.main.bundleIdentifier else { return }
        CFPreferencesAppSynchronize(id as CFString)
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("\(id).appIconChanged"), object: nil, deliverImmediately: true)
    }
}
