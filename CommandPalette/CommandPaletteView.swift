// Licensed under GPL-3.0. See LICENSE.
//
//  CommandPaletteView.swift
//  Nook
//
//  Created by Maciek Bagiński on 28/07/2025.
//

import AppKit
import Combine
import SwiftUI
import Garnish
import NookDesign
import NookSettings
import NookWeb
import NookUI

/// What a key does with the typed text, at the trailing edge of the field or a row: a label and a keycap.
private struct PaletteKeyHint: View {
    let label: String
    let key: String

    var body: some View {
        HStack(spacing: 6) {
            Text(label)
                .font(NookDesign.Font.body)
                .foregroundStyle(Color.secondary)

            Text(key)
                .font(NookDesign.Font.caption)
                .foregroundStyle(Color.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    NookDesign.Radius.shape(NookDesign.Radius.xs)
                        .fill(NookDesign.Surface.fill)
                )
                .overlay(
                    NookDesign.Radius.shape(NookDesign.Radius.xs)
                        .stroke(NookDesign.Surface.hairline, lineWidth: 0.5)
                )
        }
        .allowsHitTesting(false)
        .transition(
            .blur(intensity: 4, scale: 0.92)
            .animation(NookDesign.Motion.standard)
        )
    }
}

/// Palette actions share a row and keyboard handling without changing URL-bar suggestions.
private struct PaletteAction {
    let id: String
    let title: String
    let icon: String
    let label: String
    let run: @MainActor () -> Void
}

private enum PaletteRow: Equatable {
    case suggestion(SearchManager.SearchSuggestion)
    case action(PaletteAction)

    // Rows compare by content, never by the UUID a render creates: actions by id,
    // suggestions by SearchSuggestion equality (kind and text, plus tab/history identity).
    static func == (lhs: PaletteRow, rhs: PaletteRow) -> Bool {
        switch (lhs, rhs) {
        case let (.suggestion(lhs), .suggestion(rhs)): return lhs == rhs
        case let (.action(lhs), .action(rhs)): return lhs.id == rhs.id
        default: return false
        }
    }

    var suggestion: SearchManager.SearchSuggestion? {
        if case .suggestion(let suggestion) = self { return suggestion }
        return nil
    }
}

struct CommandPaletteView: View {
    @EnvironmentObject var browserManager: BrowserManager
    @Environment(BrowserWindowState.self) private var windowState
    @Environment(CommandPalette.self) private var commandPalette
    @EnvironmentObject var gradientColorManager: GradientColorManager
    @State private var searchManager = SearchManager()
    @Environment(\.nookSettings) var nookSettings

    @FocusState private var isSearchFocused: Bool
    @State private var text: String = ""
    @State private var selectedSuggestionIndex: Int = -1
    @State private var hoveredSuggestionIndex: Int? = nil
    @State private var userTypedText: String = ""
    @State private var isNavigatingSuggestion: Bool = false
    @State private var activeSiteSearch: SiteSearchEntry? = nil
    /// Set by a deletion, so backspacing out of a completion does not bring it straight back.
    @State private var completionSuppressed: Bool = false
    /// Shift held a beat, which moves the highlight to the Look It Up row.
    @State private var shiftHeld: Bool = false
    @State private var shiftHold: Task<Void, Never>?
    /// Read when the palette opens: the answer can reach the Keychain, and rows ask it on every render.
    @State private var lookupAvailable = false
    /// Bumped when the window's extension set publishes, so a late registration re-renders the
    /// rows and the selection check runs without waiting for the next user input.
    @State private var extensionSetRevision = 0
    @AppStorage("palette.shortcutHintOpens") private var shortcutHintOpens = 0
    @State private var showShortcutHints = false
    @State private var refinementTask: Task<Void, Never>?
    @State private var refinementStatus: String?
    @State private var refinedTerms: String?

    private var siteSearchMatch: SiteSearchEntry? {
        guard activeSiteSearch == nil else { return nil }
        return SiteSearchEntry.match(for: text, in: nookSettings.siteSearchEntries)
    }

    /// True while an input method is composing, i.e. the field editor holds marked text.
    ///
    /// SwiftUI delivers `onKeyPress` ahead of the text input context, so without this the
    /// palette eats the keys a CJK input method needs: Return commits a candidate rather
    /// than submitting, and the arrow keys pick candidates rather than moving through
    /// suggestions. Handlers return `.ignored` while this is true so the IME gets them.
    private var isComposing: Bool {
        (NSApp.keyWindow?.firstResponder as? NSTextInputClient)?.hasMarkedText() ?? false
    }

    /// A leading tab, then the row for what was typed, then the rest. Index -1 is the top row,
    /// which Return takes.
    private var visibleSuggestions: [PaletteRow] {
        if let calculationResult {
            return [.action(PaletteAction(id: "calculator", title: calculationResult, icon: "equal", label: "Copy result") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(calculationResult, forType: .string)
                commandPalette.close()
            })]
        }
        var found = searchManager.suggestions
        if activeSiteSearch != nil {
            found = found.filter {
                if case .search = $0.type { return true }
                return false
            }
        }
        guard let primary = primarySuggestion else { return found.map(PaletteRow.suggestion) }
        let rest = found.filter { row in
            guard row.id != leadTab?.id else { return false }
            switch row.type {
            case .tab, .history: return true
            case .url, .search: return row.text.caseInsensitiveCompare(primary.text) != .orderedSame
            }
        }
        let typed = lookupRowIndex == nil ? [primary] : [primary, primary]
        let first = ((leadTab.map { [$0] } ?? []) + typed).map(PaletteRow.suggestion)
        return Array((first + paletteActions.map(PaletteRow.action) + rest.map(PaletteRow.suggestion)).prefix(5))
    }

    private var calculationResult: String? {
        guard activeSiteSearch == nil else { return nil }
        return PaletteCalculator.result(for: userTypedText)
    }

    private var paletteActions: [PaletteAction] {
        guard commandPalette.isVisible, activeSiteSearch == nil else { return [] }
        var actions = Array(extensionActions(for: userTypedText).prefix(2))
        if !windowState.isIncognito, windowState.privateTree == nil,
           browserManager.aiService?.hasSearchProvider == true,
           refinementTask == nil, refinedTerms == nil,
           !isLikelyURL(userTypedText), userTypedText.split(whereSeparator: \.isWhitespace).count >= 2 {
            // Keep refinement reachable when the leading rows and extension matches fill the palette.
            actions.insert(PaletteAction(id: "refine", title: "Find in Tabs & History with AI", icon: "sparkle.magnifyingglass",
                                         label: "Sends query to AI provider", run: refineSearch), at: 0)
        }
        return actions
    }

    private func extensionActions(for query: String) -> [PaletteAction] {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty, !isLikelyURL(query),
              let manager = browserManager.extensionManager(for: windowState) else { return [] }
        let tab = manager.actionAdapter(in: windowState)
        return manager.installedExtensions.compactMap { ext in
            guard ext.isEnabled, let context = manager.actionContext(for: ext.id, in: windowState) else { return nil }
            // Like the extension library, list the extension even if this tab has no enabled toolbar action.
            let labels = [ext.name, context.action(for: tab)?.label ?? "", context.action(for: nil)?.label ?? ""]
            guard words.allSatisfy({ word in labels.contains { $0.localizedStandardContains(String(word)) } }) else { return nil }
            return PaletteAction(id: "extension:\(ext.id)", title: ext.name, icon: "puzzlepiece.extension", label: "Extension") {
                guard browserManager.extensionManager(for: windowState) === manager else { return }
                commandPalette.close()
                manager.triggerAction(for: ext.id, in: windowState)
            }
        }
    }

    /// Extension registration mutates the window's ExtensionManager, which this view does not
    /// observe; republishing it keeps the row-shift check honest without waiting for user input.
    private var extensionSetChanges: AnyPublisher<Void, Never> {
        guard let manager = browserManager.extensionManager(for: windowState) else {
            return Empty(completeImmediately: false).eraseToAnyPublisher()
        }
        return manager.objectWillChange.map { _ in () }.eraseToAnyPublisher()
    }

    /// The open tab that heads the list, so Return switches to it: the first whose host or title
    /// starts with what was typed. None from the URL bar, where Return edits the current tab.
    private var leadTab: SearchManager.SearchSuggestion? {
        guard activeSiteSearch == nil, !commandPalette.shouldNavigateCurrentTab else { return nil }
        return searchManager.suggestions.first {
            guard case .tab(let match) = $0.type else { return false }
            return typedStartsTab(userTypedText, title: match.title, url: match.url)
        }
    }

    /// Where the row for what was typed sits: under a leading tab, else first.
    private var typedRowIndex: Int { leadTab == nil ? 0 : 1 }

    /// The query targeted by Look It Up, even if a model isn't available yet.
    private var lookupText: String? {
        guard calculationResult == nil, activeSiteSearch == nil, siteSearchMatch == nil else { return nil }
        let row = selectedSuggestionIndex >= 0 && selectedSuggestionIndex < visibleSuggestions.count
            ? visibleSuggestions[selectedSuggestionIndex].suggestion : primarySuggestion
        guard let row, case .search = row.type else { return nil }
        let request = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return request.isEmpty ? nil : request
    }

    /// The Look It Up row's place, right under the typed row, when Return there would search.
    /// Judged on the typed text, not the field's, so the rows hold still while the arrows move.
    private var lookupRowIndex: Int? {
        guard calculationResult == nil, activeSiteSearch == nil,
              SiteSearchEntry.match(for: userTypedText, in: nookSettings.siteSearchEntries) == nil,
              lookupAvailable,
              let primary = primarySuggestion, case .search = primary.type else { return nil }
        return typedRowIndex + 1
    }

    /// The row drawn selected. With Shift down on the top row or the typed row, that is the Look It Up row.
    private var highlightedIndex: Int {
        if shiftHeld, selectedSuggestionIndex <= typedRowIndex, let lookupRowIndex { return lookupRowIndex }
        return max(selectedSuggestionIndex, 0)
    }

    /// What Return does with what was typed: the completed host, the address, or a search.
    private var primarySuggestion: SearchManager.SearchSuggestion? {
        let typed = userTypedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return nil }
        if let host = completionHost { return SearchManager.SearchSuggestion(text: host, type: .url) }
        return SearchManager.SearchSuggestion(text: typed, type: activeSiteSearch == nil && isLikelyURL(typed) ? .url : .search)
    }

    private static let shiftHoldDelay: Duration = .milliseconds(180)

    let commandPaletteWidth: CGFloat = 765
    let commandPaletteHorizontalPadding: CGFloat = 10
    
    /// Active window width
    private var currentWindowWidth: CGFloat {
        return NSApplication.shared.keyWindow?.frame.width ?? 0
    }
    
    /// Check if the command palette fits in the window
    private var isWindowTooNarrow: Bool {
        let requiredWidth = commandPaletteWidth + (commandPaletteHorizontalPadding * 2)
        return currentWindowWidth <= requiredWidth
    }
    
    /// Caclulate the correct command palette width
    private var effectiveCommandPaletteWidth: CGFloat {
        if isWindowTooNarrow {
            return max(200, currentWindowWidth - (commandPaletteHorizontalPadding * 2))
        } else {
            return commandPaletteWidth
        }
    }

    var body: some View {
        let isVisible = commandPalette.isVisible
        let textFieldColor: Color = text.isEmpty ? .secondary : .primary

        return ZStack {
            Color.clear
                .ignoresSafeArea()
                .backgroundDraggable(onClick: {
                    commandPalette.close()
                })

            VStack {
                Spacer()
                HStack {
                    Spacer()
                    VStack {
                        VStack(alignment: .center,spacing: 6) {
                            HStack(spacing: 15) {
                                Image(systemName: leadingIconName)
                                .id(leadingIconName)
                                .transition(.blur(intensity: 2, scale: 0.6).animation(NookDesign.Motion.standard))
                                .font(NookDesign.Font.bodyRegular)
                                .foregroundStyle(Color.primary)
                                .frame(width: 15)

                                if let site = activeSiteSearch {
                                    Text(site.name)
                                        .font(NookDesign.Font.label)
                                        .foregroundStyle(Garnish.contrastingShade(of: site.color, targetRatio: 4.5, blendStyle: .strong) ?? .white)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 4)
                                        .background(site.color)
                                        .clipShape(Capsule())
                                        .transition(
                                            .blur(intensity: 8, scale: 0.6)
                                            .animation(NookDesign.Motion.spring)
                                        )
                                }

                                ZStack(alignment: .trailing) {
                                    TextField(
                                        activeSiteSearch != nil
                                            ? "Search \(activeSiteSearch!.name)..."
                                            : "Search tabs, history, extensions, or web…",
                                        text: $text
                                    )
                                    .textFieldStyle(.plain)
                                    .font(NookDesign.Font.heading)
                                    .foregroundColor(textFieldColor)
                                    .tint(gradientColorManager.accentColor)
                                    .overlay(alignment: .leading) {
                                        inlineCompletionOverlay
                                    }
                                    .focused($isSearchFocused)
                                    .onKeyPress(.tab) {
                                        if isComposing { return .ignored }
                                        if let match = siteSearchMatch, activeSiteSearch == nil {
                                            withAnimation(NookDesign.Motion.spring) {
                                                activeSiteSearch = match
                                            }
                                            text = ""
                                            return .handled
                                        }
                                        if acceptInlineCompletion() { return .handled }
                                        // With nothing selected, Tab moves to the first suggestion. It passes the
                                        // Look It Up row, so Tab twice still opens that suggestion.
                                        let firstSuggestion = lookupRowIndex == 1 ? 2 : 1
                                        if selectedSuggestionIndex < 0 && visibleSuggestions.count > firstSuggestion {
                                            navigateSuggestions(direction: 1)
                                            if selectedSuggestionIndex < firstSuggestion { navigateSuggestions(direction: 1) }
                                            return .handled
                                        }
                                        // Tab with a selected suggestion = accept it (same as Enter)
                                        if selectedSuggestionIndex >= 0 && selectedSuggestionIndex < visibleSuggestions.count {
                                            selectRow(selectedSuggestionIndex)
                                            return .handled
                                        }
                                        return .ignored
                                    }
                                    .onKeyPress(keys: [.return]) { press in
                                        if isComposing { return .ignored }
                                        if press.modifiers.contains(.shift), let request = lookupText {
                                            guard lookupAvailable else {
                                                if windowState.isIncognito || windowState.privateTree != nil {
                                                    refinementStatus = "Look It Up is unavailable in private windows."
                                                } else if !nookSettings.lookupEnabled {
                                                    refinementStatus = "Enable Look It Up in Settings → AI."
                                                } else {
                                                    refinementStatus = "Choose an available search model in Settings → AI."
                                                }
                                                return .handled
                                            }
                                            startLookup(request)
                                            return .handled
                                        }
                                        handleReturn()
                                        return .handled
                                    }
                                    .onKeyPress(.rightArrow) {
                                        if isComposing || !caretIsAtEnd { return .ignored }
                                        return acceptInlineCompletion() ? .handled : .ignored
                                    }
                                    .onKeyPress(.upArrow) {
                                        if isComposing { return .ignored }
                                        navigateSuggestions(direction: -1)
                                        return .handled
                                    }
                                    .onKeyPress(.downArrow) {
                                        if isComposing { return .ignored }
                                        navigateSuggestions(direction: 1)
                                        return .handled
                                    }
                                    .onKeyPress(.escape) {
                                        if isComposing { return .ignored }
                                        if activeSiteSearch != nil {
                                            withAnimation(NookDesign.Motion.standard) {
                                                activeSiteSearch = nil
                                            }
                                            return .handled
                                        }
                                        commandPalette.close()
                                        return .handled
                                    }
                                    .onKeyPress(keys: [.delete]) { press in
                                        if isComposing { return .ignored }
                                        if press.modifiers.contains(.shift), removeSelectedHistoryRow() { return .handled }
                                        if activeSiteSearch != nil && text.isEmpty {
                                            withAnimation(NookDesign.Motion.standard) {
                                                activeSiteSearch = nil
                                            }
                                            return .handled
                                        }
                                        return .ignored
                                    }
                                    .onKeyPress(characters: CharacterSet(charactersIn: "\u{7F}")) { press in
                                        if isComposing { return .ignored }
                                        if press.modifiers.contains(.shift), removeSelectedHistoryRow() { return .handled }
                                        if activeSiteSearch != nil && text.isEmpty {
                                            withAnimation(NookDesign.Motion.standard) {
                                                activeSiteSearch = nil
                                            }
                                            return .handled
                                        }
                                        return .ignored
                                    }
                                    .onChange(of: text) { _, newValue in
                                        if isNavigatingSuggestion {
                                            isNavigatingSuggestion = false
                                            return
                                        }
                                        resetRefinement()
                                        // Shift for a capital letter is not Shift for the second row until it stays down.
                                        holdShift(NSEvent.modifierFlags.contains(.shift))
                                        completionSuppressed = newValue.count < userTypedText.count
                                        userTypedText = newValue
                                        search(newValue)
                                        selectedSuggestionIndex = -1
                                    }
                                    .onModifierKeysChanged(mask: .shift) { _, new in
                                        holdShift(new.contains(.shift))
                                    }

                                    if activeSiteSearch == nil, let match = siteSearchMatch {
                                        PaletteKeyHint(label: "Search \(match.name)", key: "Tab")
                                    }
                                }
                            }
                            .animation(NookDesign.Motion.spring, value: activeSiteSearch != nil)
                            .padding(.vertical, 8)
                            .padding(.horizontal, 8)

                            if let refinementStatus {
                                Text(refinementStatus)
                                    .font(NookDesign.Font.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 10)
                            }

                            if !visibleSuggestions.isEmpty {
                                Capsule()
                                    .fill(NookDesign.Surface.hairline)
                                    .frame(height: 0.5)
                                    .frame(maxWidth: .infinity)
                            }

                            if !visibleSuggestions.isEmpty {
                                CommandPaletteSuggestionsListView(
                                    suggestions: visibleSuggestions,
                                    selectedIndex: highlightedIndex,
                                    lookupIndex: lookupRowIndex,
                                    hoveredIndex: $hoveredSuggestionIndex,
                                    onSelect: { index in
                                        selectRow(index)
                                    }
                                )
                            }
                            if showShortcutHints {
                                ViewThatFits(in: .horizontal) {
                                    HStack(spacing: 12) {
                                        PaletteKeyHint(label: "Select", key: "↑↓")
                                        PaletteKeyHint(label: "Open or search", key: "↩")
                                        PaletteKeyHint(label: "Look It Up", key: "⇧↩")
                                    }
                                    PaletteKeyHint(label: "Look It Up", key: "⇧↩")
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity)
                        .frame(width: effectiveCommandPaletteWidth)
                        .nookFloatingSurface(in: NookDesign.Radius.shape(NookDesign.Radius.xxl))
                        .animation(
                            NookDesign.Motion.quick,
                            value: searchManager.suggestions.count
                        )
                        Spacer()
                    }
                    .frame(
                        width: effectiveCommandPaletteWidth,
                        height: 328
                    )

                    Spacer()
                }
                Spacer()
            }

        }
        .allowsHitTesting(isVisible)
        .opacity(isVisible ? 1.0 : 0.0)
        .onChange(of: commandPalette.isVisible) { _, newVisible in
            if newVisible {
                lookupAvailable = browserManager.lookupManager.isAvailable(in: windowState)
                showShortcutHints = shortcutHintOpens < 12
                if showShortcutHints { shortcutHintOpens += 1 }
                searchManager.setTabs(browserManager.tabs, window: windowState)
                searchManager.setHistoryManager(browserManager.historyManager)
                searchManager.updateSpaceContext()

                text = commandPalette.prefilledText
                userTypedText = commandPalette.prefilledText
                // A Shift let go while another app was in front never reported its release.
                shiftHeld = NSEvent.modifierFlags.contains(.shift)
                if commandPalette.prefilledText.isEmpty {
                    searchManager.showOpenTabs()
                }

                DispatchQueue.main.async {
                    isSearchFocused = true
                    DispatchQueue.main.async {
                        NSApplication.shared.sendAction(
                            #selector(NSText.selectAll(_:)),
                            to: nil,
                            from: nil
                        )
                    }
                }
            } else {
                resetRefinement()
                isSearchFocused = false
                searchManager.clearSuggestions()
                text = ""
                userTypedText = ""
                activeSiteSearch = nil
                selectedSuggestionIndex = -1
            }
        }
        .onChange(of: windowState.spaceID) { _, _ in
            guard commandPalette.isVisible else { return }

            resetRefinement()
            commandPalette.shouldNavigateCurrentTab = false
            selectedSuggestionIndex = -1

            if text != userTypedText {
                isNavigatingSuggestion = true
                text = userTypedText
            }

            search(userTypedText)
        }
        .onChange(of: visibleSuggestions) { oldRows, newRows in
            guard selectedSuggestionIndex >= 0 else { return }
            let index = selectedSuggestionIndex
            // Any insert, removal, or replacement at or before the selection makes the sticky
            // index point at a different row than the text field describes; reset instead of
            // opening the row that moved underneath it.
            if !newRows.indices.contains(index)
                || Array(oldRows.prefix(index + 1)) != Array(newRows.prefix(index + 1)) {
                navigateSuggestions(direction: 0)
            }
        }
        .onReceive(extensionSetChanges) { _ in extensionSetRevision += 1 }
        .onChange(of: commandPalette.prefilledText) { _, newValue in
            if isVisible {
                resetRefinement()
                text = newValue
                userTypedText = newValue
                DispatchQueue.main.async {
                    isSearchFocused = true
                }
            }
        }
    }

    // MARK: - Suggestions List Subview
    private struct CommandPaletteSuggestionsListView: View {
        let suggestions: [PaletteRow]
        let selectedIndex: Int
        /// The row that is Look It Up for the typed text, when there is one.
        let lookupIndex: Int?
        @Binding var hoveredIndex: Int?
        let onSelect: (Int) -> Void

        var body: some View {
            LazyVStack(spacing: 5) {
                ForEach(suggestions.indices, id: \.self) { index in
                    let suggestion = suggestions[index]
                    let isHovered = hoveredIndex == index
                    // Rows keep the text roles on a neutral fill, so the chosen row reads on any accent.
                    row(for: suggestion, isSelected: false, isLookup: index == lookupIndex)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 11)
                        .background(
                            selectedIndex == index
                                ? NookDesign.Surface.fillPressed
                                : isHovered
                                    ? NookDesign.Surface.fill
                                    : .clear
                        )
                        .clipShape(
                            NookDesign.Radius.shape(NookDesign.Radius.sm)
                        )
                        .font(NookDesign.Font.label)
                        .foregroundStyle(.primary)
                        .contentShape(NookDesign.Radius.shape(NookDesign.Radius.sm))
                        .onHoverTracking { hovering in
                            withAnimation(NookDesign.Motion.hover(hovering)) {
                                if hovering {
                                    hoveredIndex = index
                                } else {
                                    hoveredIndex = nil
                                }
                            }
                        }
                        .onTapGesture { onSelect(index) }
                }
            }
        }

        @ViewBuilder
        private func row(
            for row: PaletteRow,
            isSelected: Bool,
            isLookup: Bool
        ) -> some View {
            switch row {
            case .suggestion(let suggestion):
                suggestionRow(suggestion, isSelected: isSelected, isLookup: isLookup)
            case .action(let action):
                HStack {
                    GenericSuggestionItem(icon: Image(systemName: action.icon), text: action.title)
                    Text(action.label).font(NookDesign.Font.caption).foregroundStyle(.secondary)
                }
                .accessibilityAddTraits(.isButton)
            }
        }

        @ViewBuilder
        private func suggestionRow(_ suggestion: SearchManager.SearchSuggestion, isSelected: Bool, isLookup: Bool) -> some View {
            switch suggestion.type {
            case .search where isLookup:
                HStack(spacing: NookDesign.Spacing.md) {
                    GenericSuggestionItem(
                        icon: Image(systemName: "sparkle.magnifyingglass"),
                        text: suggestion.text,
                        isSelected: isSelected
                    )
                    PaletteKeyHint(label: "Look It Up", key: "⇧⏎")
                }
            case .tab(let tab):
                TabSuggestionItem(tab: tab, isSelected: isSelected)
            case .history(let entry):
                HistorySuggestionItem(entry: entry, isSelected: isSelected)
            case .url:
                GenericSuggestionItem(
                    icon: Image(systemName: "link"),
                    text: suggestion.text,
                    isSelected: isSelected
                )
            case .search:
                GenericSuggestionItem(
                    icon: Image(systemName: "magnifyingglass"),
                    text: suggestion.text,
                    isSelected: isSelected
                )
            }
        }
    }

    private func handleReturn() {
        if let site = activeSiteSearch {
            let query: String
            if visibleSuggestions.indices.contains(selectedSuggestionIndex),
               let suggestion = visibleSuggestions[selectedSuggestionIndex].suggestion {
                query = suggestion.text
            } else {
                query = text
            }
            guard !query.isEmpty else { return }
            let navigateURL: String
            if let url = site.searchURL(for: query) {
                navigateURL = url.absoluteString
            } else {
                // Fallback: search on the site's domain directly
                navigateURL = "https://\(site.domain)/search?q=\(query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query)"
            }
            if let url = URL(string: navigateURL) {
                open(url)
            }
            text = ""
            activeSiteSearch = nil
            selectedSuggestionIndex = -1
            commandPalette.close()
            return
        }

        if selectedSuggestionIndex >= 0
            && selectedSuggestionIndex < visibleSuggestions.count
        {
            selectRow(selectedSuggestionIndex)
        } else if !visibleSuggestions.isEmpty {
            // The top row: a leading tab, what was typed, or with nothing typed the most recent tab.
            selectRow(0)
        }
    }

    /// Return, Tab or a click on a row: the Look It Up row starts a lookup, any other opens.
    private func selectRow(_ index: Int) {
        guard visibleSuggestions.indices.contains(index) else { return }
        switch visibleSuggestions[index] {
        case .suggestion(let suggestion):
            if index == lookupRowIndex { startLookup(suggestion.text) }
            else { selectSuggestion(suggestion) }
        case .action(let action):
            action.run()
        }
    }

    private func search(_ query: String) {
        // The calculator row stands in for suggestions; don't fire a remote request for it,
        // including when a space switch refreshes the palette.
        if calculationResult != nil {
            searchManager.clearSuggestions()
            return
        }
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && activeSiteSearch == nil {
            searchManager.showOpenTabs()
            return
        }

        searchManager.searchSuggestions(for: query)
    }

    /// Draws the Look It Up row selected once Shift has stayed down a beat, so a capital does not flash it.
    private func holdShift(_ down: Bool) {
        shiftHold?.cancel()
        shiftHeld = false
        guard down else { return }
        shiftHold = Task { @MainActor in
            try? await Task.sleep(for: Self.shiftHoldDelay)
            if !Task.isCancelled { shiftHeld = true }
        }
    }

    private func resetRefinement() {
        refinementTask?.cancel()
        refinementTask = nil
        refinementStatus = nil
        refinedTerms = nil
    }

    private func refineSearch() {
        guard refinementTask == nil, !windowState.isIncognito, windowState.privateTree == nil,
              let provider = browserManager.aiService?.searchProvider() else { return }
        let query = userTypedText
        let space = windowState.spaceID
        let model = ProviderLookupModel(provider: provider.provider, model: provider.model, config: provider.config)
        navigateSuggestions(direction: 0)
        refinementStatus = "Finding in tabs and history…"
        refinementTask = Task { @MainActor in
            let terms = try? await model.browsingSearchTerms(for: query)
            guard !Task.isCancelled else { return }
            refinementTask = nil
            guard commandPalette.isVisible, userTypedText == query, windowState.spaceID == space,
                  !windowState.isIncognito, windowState.privateTree == nil else { return }
            guard let terms, !terms.isEmpty else {
                refinementStatus = "AI couldn’t refine this search."
                return
            }
            navigateSuggestions(direction: 0)
            refinedTerms = terms
            refinementStatus = "Searching tabs and history for: \(terms)"
            searchManager.clearSuggestions()
            searchManager.searchSuggestions(for: terms, includeWebSuggestions: false)
        }
    }

    private func startLookup(_ request: String) {
        guard browserManager.lookupManager.start(request, in: windowState) != nil else {
            refinementStatus = "Couldn’t start Look It Up. Check Settings → AI."
            return
        }
        text = ""
        selectedSuggestionIndex = -1
        commandPalette.close()
    }

    private func selectSuggestion(_ suggestion: SearchManager.SearchSuggestion)
    {
        switch suggestion.type {
        case .tab(let match):
            browserManager.tabs.select(match.itemID, in: windowState)
        case .history(let historyEntry):
            open(historyEntry.url)
        case .url, .search:
            // A page another window holds is not navigated from here; the text opens a new tab.
            if commandPalette.shouldNavigateCurrentTab, let session = browserManager.tabs.controllableSession(in: windowState) {
                session.navigate(to: suggestion.text)
                windowState.closeHistoryPage()
            } else {
                // Normalize the URL/search query first, then create the tab with
                // the correct URL so the webview loads it directly without a race.
                let template = browserManager.nookSettings?.resolvedSearchEngineTemplate ?? SearchProvider.google.queryTemplate
                let resolved = normalizeURL(suggestion.text, queryTemplate: template)
                if let url = URL(string: resolved) {
                    browserManager.tabs.open(url: url, in: windowState, placement: .newTab)
                }
            }
        }

        text = ""
        activeSiteSearch = nil
        selectedSuggestionIndex = -1
        commandPalette.close()
    }

    /// Loads `url` in the selected page when the palette was opened to navigate it, else in a new tab.
    private func open(_ url: URL) {
        let navigateCurrent = commandPalette.shouldNavigateCurrentTab && windowState.selectedItemID != nil
        browserManager.tabs.open(url: url, in: windowState, placement: navigateCurrent ? .replaceCurrent : .newTab)
    }

    /// Makes the inline completion the field's text. False when none is showing.
    private func acceptInlineCompletion() -> Bool {
        guard let host = autofillTarget else { return false }
        text = host
        return true
    }

    private var caretIsAtEnd: Bool {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return true }
        return editor.selectedRange().location >= (editor.string as NSString).length
    }

    private func navigateSuggestions(direction: Int) {
        let maxIndex = visibleSuggestions.count - 1

        // Row 0 is the Return row, which index -1 already stands for.
        if direction > 0 {
            guard maxIndex >= 1 else { return }
            selectedSuggestionIndex = min(max(selectedSuggestionIndex, 0) + 1, maxIndex)
        } else if direction < 0 {
            selectedSuggestionIndex = selectedSuggestionIndex <= 1 ? -1 : selectedSuggestionIndex - 1
        } else {
            selectedSuggestionIndex = -1
        }

        // Action labels never replace the query or get sent to the suggestion provider.
        let shown = visibleSuggestions.indices.contains(selectedSuggestionIndex)
            && selectedSuggestionIndex != lookupRowIndex
            ? visibleSuggestions[selectedSuggestionIndex].suggestion.map(displayTextForSuggestion) ?? userTypedText
            : userTypedText
        // onChange clears the flag, and it runs only when the text changes.
        guard shown != text else { return }
        isNavigatingSuggestion = true
        text = shown
    }

    private func stripScheme(_ urlString: String) -> String {
        for prefix in ["https://", "http://"] {
            if urlString.hasPrefix(prefix) {
                return String(urlString.dropFirst(prefix.count))
            }
        }
        return urlString
    }

    private func displayTextForSuggestion(_ suggestion: SearchManager.SearchSuggestion) -> String {
        switch suggestion.type {
        case .tab(let tab):
            return stripScheme(tab.url.absoluteString)
        case .history(let entry):
            return stripScheme(entry.url.absoluteString)
        case .url, .search:
            return suggestion.text
        }
    }

    /// Globe once Return would navigate, which includes the case where only the inline
    /// completion makes it a URL.
    private var leadingIconName: String {
        guard activeSiteSearch == nil else { return "magnifyingglass" }
        return isLikelyURL(text) || autofillTarget != nil ? "globe" : "magnifyingglass"
    }

    /// Host that what was typed completes to, while it still prefixes it.
    private var completionHost: String? {
        // No completion under a leading tab: Return switches to the tab.
        guard activeSiteSearch == nil, leadTab == nil,
              !completionSuppressed,
              !userTypedText.isEmpty,
              let host = searchManager.autofillHost,
              host.count > userTypedText.count,
              host.lowercased().hasPrefix(userTypedText.lowercased()) else { return nil }
        return host
    }

    /// The completion shown in the field. Nil while a suggestion is selected by hand, since the
    /// field then holds that row's text instead.
    private var autofillTarget: String? {
        guard selectedSuggestionIndex == -1, text == userTypedText else { return nil }
        return completionHost
    }

    /// Shift-Delete on a history row forgets that page and puts the typed text back.
    private func removeSelectedHistoryRow() -> Bool {
        guard selectedSuggestionIndex >= 0, selectedSuggestionIndex < visibleSuggestions.count,
              let suggestion = visibleSuggestions[selectedSuggestionIndex].suggestion,
              case .history(let entry) = suggestion.type else { return false }
        browserManager.historyManager.deleteHistoryEntry(entry.id)
        if refinedTerms != nil {
            navigateSuggestions(direction: 0)
        } else {
            selectedSuggestionIndex = -1
            text = userTypedText
        }
        searchManager.searchSuggestions(for: refinedTerms ?? userTypedText, includeWebSuggestions: refinedTerms == nil)
        return true
    }

    private var inlineCompletionSuffix: String? {
        autofillTarget.map { String($0.dropFirst(text.count)) }
    }

    /// The ghost completion behind the field, broken out of the huge TextField chain so the
    /// compiler stays inside its type-check budget.
    @ViewBuilder
    private var inlineCompletionOverlay: some View {
        if let suffix = inlineCompletionSuffix {
            (Text(text).foregroundColor(.clear) + Text(suffix).foregroundColor(.secondary))
                .font(NookDesign.Font.heading)
                .lineLimit(1)
                .allowsHitTesting(false)
        }
    }
}

/// A bounded arithmetic grammar, not a general expression evaluator.
struct PaletteCalculator {
    private var input: String.SubSequence
    private var hasOperator = false
    /// Integers at or beyond this magnitude lose exactness in Double and in the
    /// 15-significant-digit copy format, so reject rather than copy a rounded number.
    private static let exactLimit = 1e15

    static func result(for query: String) -> String? {
        guard query.utf8.count <= 120 else { return nil }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicit = text.last == "="
        var parser = Self(input: explicit ? text.dropLast() : text[...])
        guard let value = parser.expression(), parser.take() == nil,
              explicit || parser.hasOperator, value.isFinite else { return nil }
        // Dates and phone numbers like 2026-12-28 or 1-800-555-1234 stay searchable;
        // an explicit "=" still asks for the arithmetic.
        if !explicit, Self.looksLikeGroupedNumbers(text) { return nil }
        return (value == 0 ? 0 : value).formatted(.number.grouping(.never).precision(.significantDigits(1...15)))
    }

    private static func looksLikeGroupedNumbers(_ text: String) -> Bool {
        let groups = text.split(separator: "-", omittingEmptySubsequences: true)
        guard groups.count >= 3 else { return false }
        return groups.allSatisfy { group in
            group.allSatisfy { "0123456789".contains($0) }
        }
    }

    private mutating func take() -> Character? {
        while input.first?.isWhitespace == true { input.removeFirst() }
        return input.first
    }

    private mutating func expression(_ minPrecedence: Int = 0) -> Double? {
        guard var value = operand() else { return nil }
        while let op = take(), let priority = precedence(of: op), priority >= minPrecedence {
            input.removeFirst()
            hasOperator = true
            guard let rhs = expression(priority + 1) else { return nil }
            switch op {
            case "+": value += rhs
            case "-", "−": value -= rhs
            case "*", "×": value *= rhs
            default: value /= rhs
            }
            guard value.isFinite, abs(value) < Self.exactLimit else { return nil }
        }
        return value
    }

    private func precedence(of op: Character) -> Int? {
        switch op {
        case "+", "-", "−": 1
        case "*", "×", "/", "÷": 2
        default: nil
        }
    }

    private mutating func operand() -> Double? {
        if let sign = take(), "+-−".contains(sign) {
            input.removeFirst()
            return operand().map { sign == "+" ? $0 : -$0 }
        }
        if take() == "(" {
            input.removeFirst()
            guard let value = expression(), take() == ")" else { return nil }
            input.removeFirst()
            return value
        }
        let digits = input.prefix { "0123456789.".contains($0) }
        input = input.dropFirst(digits.count)
        guard let value = Double(digits), abs(value) < Self.exactLimit else { return nil }
        // The copy format holds 15 significant digits; a literal carrying more decimal
        // precision would be silently rounded when it is displayed or copied.
        var significant = String(digits.split(separator: ".").joined())
        while significant.hasPrefix("0") { significant.removeFirst() }
        while significant.hasSuffix("0") { significant.removeLast() }
        guard significant.count <= 15 else { return nil }
        return value
    }
}
