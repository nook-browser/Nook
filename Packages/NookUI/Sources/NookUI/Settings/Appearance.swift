// Licensed under GPL-3.0. See LICENSE.
//
//  Appearance.swift
//  Nook
//
//  Created by Maciek Bagiński on 07/12/2025.
//

import NookDesign
import NookSettings
import SwiftUI

public struct SettingsAppearanceTab: View {
    @Environment(NookSettingsService.self) var nookSettings


    public init() {}

    public var body: some View {
        @Bindable var settings = nookSettings
        Form {
            Section("Theme") {
                Picker("Appearance", selection: $settings.appearanceMode) {
                    ForEach(AppearanceMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
            }

            // Every row here is about the Mac window: a sidebar side, the
            // floating URL bar, and a hover preview. None has a touch meaning.
            #if os(macOS)
            Section("Layout") {
                Picker("Sidebar Position", selection: $settings.sidebarPosition) {
                    ForEach(SidebarPosition.allCases) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                }
                Toggle("Show URL bar in the web view", isOn: $settings.topBarAddressView)
                Toggle("Preview link URL on hover", isOn: $settings.showLinkStatusBar)
                Toggle("Show previews when hovering favorites", isOn: $settings.favoritePreviews)
                Toggle("Translucent space themes", isOn: $settings.themeTranslucency)
                Toggle("Hide border", isOn: $settings.hideWebContentBorder)
            }

            Section("App Icon") {
                AppIconPicker(selection: $settings.appIcon)
            }
            #endif
        }
        .formStyle(.grouped)
    }
}

#if os(macOS)
/// Every app icon as a grid of tiles; a click applies it at once.
private struct AppIconPicker: View {
    @Binding var selection: AppIcon
    private let iconSize: CGFloat = 64

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: iconSize + NookDesign.Spacing.xl))], spacing: NookDesign.Spacing.md) {
            ForEach(AppIcon.allCases) { icon in
                Button { selection = icon } label: {
                    VStack(spacing: NookDesign.Spacing.xs) {
                        Image(nsImage: preview(icon))
                            .resizable()
                            .frame(width: iconSize, height: iconSize)
                        Text(icon.displayName)
                            .font(NookDesign.Font.caption)
                            .foregroundStyle(selection == icon ? .primary : .secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, NookDesign.Spacing.sm)
                    .nookRowSelection(selection == icon, radius: NookDesign.Radius.lg)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(icon.displayName)
                .accessibilityAddTraits(selection == icon ? .isSelected : [])
            }
        }
    }

    /// Classic has no picture of its own: it is whatever icon the app bundle carries.
    private func preview(_ icon: AppIcon) -> NSImage {
        icon.resourceName.flatMap { NSImage(named: $0) }
            ?? NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
    }
}
#endif
