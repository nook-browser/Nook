// Licensed under GPL-3.0. See LICENSE.
//
//  LookupProgressView.swift
//  Nook
//
//  What a tab shows while Look It Up works on its page: the request, the pages being read and a
//  way to stop, until the page has something of its own to show. Native, so the page under it
//  can neither draw nor press it.
//

import SwiftUI
import NookDesign
import NookUI
import NookWeb

struct LookupProgressView: View {
    let session: PageSession

    @Environment(LookupManager.self) private var lookups

    // The text keeps a reading width however wide the page is.
    private static let titleWidth: CGFloat = 720, listWidth: CGFloat = 460, margin: CGFloat = 32
    /// The page's own background, so the cover lifts without a jump. Kept as in `LookupPageRenderer`.
    private static let ground = Color(NSColor(name: nil) { look in
        look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .black : NSColor(srgbRed: 0.961, green: 0.961, blue: 0.969, alpha: 1)
    })

    var body: some View {
        let stage = lookups.stage(forPage: session.url)
        ZStack {
            if let stage {
                // The list of pages gives way where the pane is too short for it.
                ViewThatFits(in: .vertical) {
                    content(stage, pages: lookups.pages(forPage: session.url))
                    content(stage, pages: [])
                }
                .padding(Self.margin)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Self.ground)
                // At once on the way in: the page under it still holds its placeholder.
                .transition(.asymmetric(insertion: .identity, removal: .opacity))
            }
        }
        .animation(NookDesign.Motion.settle, value: stage)
    }

    private func content(_ stage: LookupStage, pages: [LookupReadingPage]) -> some View {
        VStack(spacing: NookDesign.Spacing.xxxl) {
            Text(lookups.request(forPage: session.url) ?? "")
                .font(NookDesign.Font.display)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .frame(maxWidth: Self.titleWidth)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: NookDesign.Spacing.md) {
                HStack(spacing: NookDesign.Spacing.sm) {
                    ProgressView().controlSize(.small)
                    Text(label(stage)).font(NookDesign.Font.body)
                }
                ForEach(Array(pages.enumerated()), id: \.offset) { index, page in
                    if index > 0 { Divider() }
                    row(page)
                }
            }
            .frame(maxWidth: Self.listWidth, alignment: pages.isEmpty ? .center : .leading)
            // No Return shortcut: it would take Return from the address bar.
            Button("Stop") { lookups.stop(page: session.url) }
                .buttonStyle(RectNavButtonStyle())
                .fixedSize()
        }
    }

    private func label(_ stage: LookupStage) -> String {
        switch stage {
        case .searching: "Searching the web"
        case .reading(let pages): pages.count == 1 ? "Reading 1 page" : "Reading \(pages.count) pages"
        case .writing: "Writing your page"
        }
    }

    private func row(_ page: LookupReadingPage) -> some View {
        HStack(spacing: NookDesign.Spacing.md) {
            Group {
                if let icon = FaviconCache.key(for: page.url).flatMap(FaviconCache.shared.swiftUIImage) {
                    icon.resizable().scaledToFit()
                } else {
                    Text(page.host.prefix(1).uppercased())
                        .font(NookDesign.Font.body)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(NookDesign.Radius.shape(NookDesign.Radius.xs).fill(NookDesign.Surface.fill))
                }
            }
            .frame(width: 20, height: 20)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: NookDesign.Spacing.xxs) {
                Text(page.title).font(NookDesign.Font.bodyRegular).lineLimit(2)
                Text(page.host).font(NookDesign.Font.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Stops a lookup whose page is already filling in: a small capsule over the page's bottom edge.
struct LookupStopButton: View {
    let session: PageSession

    @Environment(LookupManager.self) private var lookups

    var body: some View {
        if lookups.isFilling(page: session.url) {
            Button("Stop") { lookups.stop(page: session.url) }
                .buttonStyle(RectNavButtonStyle())
                .nookFloatingSurface(in: Capsule())
                .fixedSize()
                .padding(NookDesign.Spacing.xl)
        }
    }
}
