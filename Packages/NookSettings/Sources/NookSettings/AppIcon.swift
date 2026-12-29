// Licensed under GPL-3.0. See LICENSE.
//
//  AppIcon.swift
//  Nook
//
//  Created by Bain Gurley on 28/12/2026.
//

import Foundation

/// The app icon a person can pick. Raw values are saved in settings and name the image,
/// `AppIcon-<rawValue>.png`, so never rename one.
public enum AppIcon: String, CaseIterable, Identifiable, Sendable {
    case classic
    case evergreen, ocean, violet, rose, tangerine, honey, graphite
    case midnight, spectrum, sunset, blueprint, cardboard
    case windowSeat = "window-seat"
    case littleGift = "little-gift"
    case neonSign = "neon-sign"
    case glassGarden = "glass-garden"
    case leadlight
    case paperFold = "paper-fold"
    case desktopEra = "desktop-era"
    case smallOrbit = "small-orbit"
    case woodInlay = "wood-inlay"
    case blueIce = "blue-ice"

    public var id: String { rawValue }

    /// Nil for the icon the app bundle carries, which has no image of its own.
    public var resourceName: String? { self == .classic ? nil : "AppIcon-\(rawValue)" }

    public var displayName: String {
        rawValue.split(separator: "-").map(\.capitalized).joined(separator: " ")
    }
}
