// Licensed under GPL-3.0. See LICENSE.
//
//  KeyboardShortcut.swift
//  Nook
//
//  Created by Jonathan Caudill on 09/30/2025.
//

import Foundation
import AppKit

// MARK: - Keyboard Shortcut Data Model
struct KeyboardShortcut: Identifiable, Hashable, Codable {
    let id: UUID
    let action: ShortcutAction
    var keyCombination: KeyCombination
    var isEnabled: Bool = true
    var isCustomizable: Bool = true

    init(action: ShortcutAction, keyCombination: KeyCombination, isEnabled: Bool = true, isCustomizable: Bool = true) {
        self.id = UUID()
        self.action = action
        self.keyCombination = keyCombination
        self.isEnabled = isEnabled
        self.isCustomizable = isCustomizable
    }

    /// Unique hash for O(1) lookup: "cmd+shift+t". A cleared shortcut gets its own key per action.
    var lookupKey: String {
        keyCombination.key.isEmpty ? "none:\(action.rawValue)" : keyCombination.lookupKey
    }
}

// MARK: - Shortcut Actions
enum ShortcutAction: String, CaseIterable, Hashable, Codable {
    // Navigation
    case goBack = "go_back"
    case goForward = "go_forward"
    case refresh = "refresh"
    case clearCookiesAndRefresh = "clear_cookies_and_refresh"

    // Tab Management
    case newTab = "new_tab"
    case closeTab = "close_tab"
    case undoCloseTab = "undo_close_tab"
    case nextTab = "next_tab"
    case previousTab = "previous_tab"
    case goToTab1 = "go_to_tab_1"
    case goToTab2 = "go_to_tab_2"
    case goToTab3 = "go_to_tab_3"
    case goToTab4 = "go_to_tab_4"
    case goToTab5 = "go_to_tab_5"
    case goToTab6 = "go_to_tab_6"
    case goToTab7 = "go_to_tab_7"
    case goToTab8 = "go_to_tab_8"
    case goToLastTab = "go_to_last_tab"
    case duplicateTab = "duplicate_tab"
    case toggleTopBarAddressView = "toggle_top_bar_address_view"

    // Space Management
    case nextSpace = "next_space"
    case previousSpace = "previous_space"
    case goToSpace1 = "go_to_space_1"
    case goToSpace2 = "go_to_space_2"
    case goToSpace3 = "go_to_space_3"
    case goToSpace4 = "go_to_space_4"
    case goToSpace5 = "go_to_space_5"
    case goToSpace6 = "go_to_space_6"
    case goToSpace7 = "go_to_space_7"
    case goToSpace8 = "go_to_space_8"
    case goToSpace9 = "go_to_space_9"

    // Window Management
    case newWindow = "new_window"
    case closeWindow = "close_window"
    case closeBrowser = "close_browser"
    case toggleFullScreen = "toggle_full_screen"

    // Tools & Features
    case openCommandPalette = "open_command_palette"
    case openDevTools = "open_dev_tools"
    case openDevPanel = "open_dev_panel"
    case pickElement = "pick_element"
    case viewDownloads = "view_downloads"
    case viewHistory = "view_history"
    case expandAllFolders = "expand_all_folders"

    // Missing actions that exist in NookCommands but not here
    case focusAddressBar = "focus_address_bar"  // Cmd+L
    case findInPage = "find_in_page"            // Cmd+F
    case zoomIn = "zoom_in"                     // Cmd++
    case zoomOut = "zoom_out"                   // Cmd+-
    case actualSize = "actual_size"             // Cmd+0

    // NEW: Menu items in NookCommands that were missing ShortcutAction definitions
    case toggleSidebar = "toggle_sidebar"                      // Cmd+S
    case toggleAIAssistant = "toggle_ai_assistant"             // Cmd+Shift+A
    case togglePictureInPicture = "toggle_pip"                 // Cmd+Shift+P
    case copyCurrentURL = "copy_current_url"                   // Cmd+Shift+C
    case printPage = "print_page"                              // Cmd+P
    case hardReload = "hard_reload"                            // Cmd+Shift+R
    case muteUnmuteAudio = "mute_unmute_audio"                 // Cmd+M
    case installExtension = "install_extension"                // Cmd+Shift+E
    case customizeSpaceGradient = "customize_space_gradient"   // Cmd+Shift+G
    case organizeTabs = "organize_tabs"                        // Cmd+Shift+Option+O
    case togglePinTab = "toggle_pin_tab"                       // Cmd+D
    case stopLoading = "stop_loading"                          // Cmd+.

    var displayName: String {
        switch self {
        case .goBack: return "Go Back"
        case .goForward: return "Go Forward"
        case .refresh: return "Refresh"
        case .clearCookiesAndRefresh: return "Clear Cookies and Refresh"
        case .newTab: return "New Tab"
        case .closeTab: return "Close Tab"
        case .undoCloseTab: return "Undo Close Tab"
        case .nextTab: return "Next Tab"
        case .previousTab: return "Previous Tab"
        case .goToTab1: return "Go to Tab 1"
        case .goToTab2: return "Go to Tab 2"
        case .goToTab3: return "Go to Tab 3"
        case .goToTab4: return "Go to Tab 4"
        case .goToTab5: return "Go to Tab 5"
        case .goToTab6: return "Go to Tab 6"
        case .goToTab7: return "Go to Tab 7"
        case .goToTab8: return "Go to Tab 8"
        case .goToLastTab: return "Go to Last Tab"
        case .duplicateTab: return "Duplicate Tab"
        case .toggleTopBarAddressView: return "Toggle Top Bar Address View"
        case .nextSpace: return "Next Space"
        case .previousSpace: return "Previous Space"
        case .goToSpace1: return "Go to Space 1"
        case .goToSpace2: return "Go to Space 2"
        case .goToSpace3: return "Go to Space 3"
        case .goToSpace4: return "Go to Space 4"
        case .goToSpace5: return "Go to Space 5"
        case .goToSpace6: return "Go to Space 6"
        case .goToSpace7: return "Go to Space 7"
        case .goToSpace8: return "Go to Space 8"
        case .goToSpace9: return "Go to Space 9"
        case .newWindow: return "New Window"
        case .closeWindow: return "Close Window"
        case .closeBrowser: return "Close Browser"
        case .toggleFullScreen: return "Toggle Full Screen"
        case .openCommandPalette: return "Open Command Palette"
        case .openDevTools: return "Developer Tools"
        case .openDevPanel: return "Developer Panel"
        case .pickElement: return "Pick Element"
        case .viewDownloads: return "View Downloads"
        case .viewHistory: return "View History"
        case .expandAllFolders: return "Expand All Folders"
        case .focusAddressBar: return "Focus Address Bar"
        case .findInPage: return "Find in Page"
        case .zoomIn: return "Zoom In"
        case .zoomOut: return "Zoom Out"
        case .actualSize: return "Actual Size"
        case .toggleSidebar: return "Toggle Sidebar"
        case .toggleAIAssistant: return "Toggle AI Assistant"
        case .togglePictureInPicture: return "Toggle Picture in Picture"
        case .copyCurrentURL: return "Copy Current URL"
        case .printPage: return "Print"
        case .hardReload: return "Hard Reload"
        case .muteUnmuteAudio: return "Mute/Unmute Audio"
        case .installExtension: return "Install Extension"
        case .customizeSpaceGradient: return "Space Settings"
        case .organizeTabs: return "Organize Tabs"
        case .togglePinTab: return "Pin/Unpin Tab"
        case .stopLoading: return "Stop Loading"
        }
    }

    static let goToSpaceActions: [ShortcutAction] = [.goToSpace1, .goToSpace2, .goToSpace3, .goToSpace4, .goToSpace5, .goToSpace6, .goToSpace7, .goToSpace8, .goToSpace9]

    /// 0-based space for the Go to Space actions.
    var spaceIndex: Int? { Self.goToSpaceActions.firstIndex(of: self) }

    var category: ShortcutCategory {
        switch self {
        case .goBack, .goForward, .refresh, .clearCookiesAndRefresh, .stopLoading:
            return .navigation
        case .newTab, .closeTab, .undoCloseTab, .nextTab, .previousTab, .goToTab1, .goToTab2, .goToTab3, .goToTab4, .goToTab5, .goToTab6, .goToTab7, .goToTab8, .goToLastTab, .duplicateTab, .togglePinTab, .toggleTopBarAddressView:
            return .tabs
        case .nextSpace, .previousSpace, .goToSpace1, .goToSpace2, .goToSpace3, .goToSpace4, .goToSpace5, .goToSpace6, .goToSpace7, .goToSpace8, .goToSpace9:
            return .spaces
        case .newWindow, .closeWindow, .closeBrowser, .toggleFullScreen:
            return .window
        case .openCommandPalette, .openDevTools, .openDevPanel, .pickElement, .viewDownloads, .viewHistory, .expandAllFolders:
            return .tools
        case .focusAddressBar, .findInPage:
            return .navigation
        case .zoomIn, .zoomOut, .actualSize:
            return .tools
        case .toggleSidebar:
            return .window
        case .toggleAIAssistant:
            return .tools
        case .togglePictureInPicture:
            return .tools
        case .copyCurrentURL, .printPage:
            return .tools
        case .hardReload:
            return .navigation
        case .muteUnmuteAudio:
            return .tools
        case .installExtension:
            return .tools
        case .customizeSpaceGradient:
            return .spaces
        case .organizeTabs:
            return .tools
        }
    }
}

// MARK: - Shortcut Categories
enum ShortcutCategory: String, CaseIterable, Hashable, Codable {
    case navigation = "navigation"
    case tabs = "tabs"
    case spaces = "spaces"
    case window = "window"
    case tools = "tools"

    var displayName: String {
        switch self {
        case .navigation: return "Navigation"
        case .tabs: return "Tabs"
        case .spaces: return "Spaces"
        case .window: return "Window"
        case .tools: return "Tools"
        }
    }

    var icon: String {
        switch self {
        case .navigation: return "arrow.left.arrow.right"
        case .tabs: return "doc.on.doc"
        case .spaces: return "rectangle.3.group"
        case .window: return "macwindow"
        case .tools: return "wrench.and.screwdriver"
        }
    }
}

// MARK: - Key Combination
struct KeyCombination: Hashable, Codable {
    let key: String
    let modifiers: Modifiers

    init(key: String, modifiers: Modifiers = []) {
        self.key = key.lowercased()
        self.modifiers = modifiers
    }

    /// Arrow and function keys arrive from NSEvent as private-use characters; store and match them by name.
    static func keyName(_ key: String) -> String {
        if let functionKey = functionKeyName(for: key) { return functionKey }
        switch key {
        case "\u{F700}": return "up"
        case "\u{F701}": return "down"
        case "\u{F702}": return "left"
        case "\u{F703}": return "right"
        // An event reads Tab as "\t" (Shift-Tab as backtab) while shortcuts store "tab".
        case "\t", "\u{19}": return "tab"
        default: return key
        }
    }

    private static func functionKeyName(for key: String) -> String? {
        guard key.unicodeScalars.count == 1, let scalar = key.unicodeScalars.first,
              (NSF1FunctionKey...NSF12FunctionKey).contains(Int(scalar.value)) else { return nil }
        return "f\(Int(scalar.value) - NSF1FunctionKey + 1)"
    }

    static func functionKeyCharacter(for name: String) -> Character? {
        guard name.hasPrefix("f"), let number = Int(name.dropFirst()),
              (1...12).contains(number),
              name == "f\(number)",
              let scalar = UnicodeScalar(NSF1FunctionKey + number - 1) else { return nil }
        return Character(scalar)
    }

    /// Menu style: "⌃⌥⇧⌘T".
    var displayString: String {
        let name = Self.keyName(key)
        let symbols = ["up": "↑", "down": "↓", "left": "←", "right": "→", "tab": "⇥", "return": "↩",
                       "delete": "⌫", "escape": "⎋", "space": "Space", "\t": "⇥", "\r": "↩", " ": "Space"]
        return modifiers.displayStrings.joined() + (symbols[name] ?? name.uppercased())
    }

    // For matching with NSEvent
    func matches(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown || event.type == .keyUp else { return false }

        // Try charactersIgnoringModifiers first (for bracket keys like [ ] { })
        // Fall back to characters for regular keys
        let keyWithoutModifiers = Self.keyName(event.charactersIgnoringModifiers?.lowercased() ?? "")
        let keyWithModifiers = Self.keyName(event.characters?.lowercased() ?? "")
        let key = Self.keyName(self.key)

        // Match if either form matches (handles bracket keys on different layouts)
        let keyMatches = (keyWithoutModifiers == key) || (keyWithModifiers == key)

        let modifierMatches =
            (modifiers.contains(.command) == (event.modifierFlags.contains(.command))) &&
            (modifiers.contains(.option) == (event.modifierFlags.contains(.option))) &&
            (modifiers.contains(.control) == (event.modifierFlags.contains(.control))) &&
            (modifiers.contains(.shift) == (event.modifierFlags.contains(.shift)))

        return keyMatches && modifierMatches
    }

    /// Unique hash for O(1) lookup: "cmd+shift+t"
    var lookupKey: String {
        var parts: [String] = []
        if modifiers.contains(.command) { parts.append("cmd") }
        if modifiers.contains(.option) { parts.append("opt") }
        if modifiers.contains(.control) { parts.append("ctrl") }
        if modifiers.contains(.shift) { parts.append("shift") }
        parts.append(Self.keyName(key.lowercased()))
        return parts.joined(separator: "+")
    }

    /// Initialize from NSEvent
    init?(from event: NSEvent) {
        // Use charactersIgnoringModifiers for consistent handling of bracket keys
        // This ensures Cmd+[ works correctly on US keyboards where [ requires Shift
        guard let key = event.charactersIgnoringModifiers?.lowercased(), !key.isEmpty else { return nil }

        var modifiers: Modifiers = []
        if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
        if event.modifierFlags.contains(.option) { modifiers.insert(.option) }
        if event.modifierFlags.contains(.control) { modifiers.insert(.control) }
        if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }

        self.key = Self.functionKeyName(for: key) ?? key
        self.modifiers = modifiers
    }
}

// MARK: - Modifiers
struct Modifiers: OptionSet, Hashable, Codable {
    let rawValue: Int

    static let command = Modifiers(rawValue: 1 << 0)
    static let option = Modifiers(rawValue: 1 << 1)
    static let control = Modifiers(rawValue: 1 << 2)
    static let shift = Modifiers(rawValue: 1 << 3)

    var displayStrings: [String] {
        var strings: [String] = []
        if contains(.control) { strings.append("⌃") }
        if contains(.option) { strings.append("⌥") }
        if contains(.shift) { strings.append("⇧") }
        if contains(.command) { strings.append("⌘") }
        return strings
    }
}

// MARK: - Default Shortcuts
extension KeyboardShortcut {
    static var defaultShortcuts: [KeyboardShortcut] {
        [
            // Navigation
            KeyboardShortcut(action: .goBack, keyCombination: KeyCombination(key: "[", modifiers: [.command])),
            KeyboardShortcut(action: .goForward, keyCombination: KeyCombination(key: "]", modifiers: [.command])),
            KeyboardShortcut(action: .refresh, keyCombination: KeyCombination(key: "r", modifiers: [.command])),
            KeyboardShortcut(action: .clearCookiesAndRefresh, keyCombination: KeyCombination(key: "r", modifiers: [.command, .shift, .option])),

            // Tab Management
            KeyboardShortcut(action: .newTab, keyCombination: KeyCombination(key: "t", modifiers: [.command])),
            KeyboardShortcut(action: .closeTab, keyCombination: KeyCombination(key: "w", modifiers: [.command])),
            KeyboardShortcut(action: .undoCloseTab, keyCombination: KeyCombination(key: "z", modifiers: [.command])),
            KeyboardShortcut(action: .nextTab, keyCombination: KeyCombination(key: "tab", modifiers: [.control])),
            KeyboardShortcut(action: .previousTab, keyCombination: KeyCombination(key: "tab", modifiers: [.control, .shift])),
            KeyboardShortcut(action: .goToTab1, keyCombination: KeyCombination(key: "1", modifiers: [.command])),
            KeyboardShortcut(action: .goToTab2, keyCombination: KeyCombination(key: "2", modifiers: [.command])),
            KeyboardShortcut(action: .goToTab3, keyCombination: KeyCombination(key: "3", modifiers: [.command])),
            KeyboardShortcut(action: .goToTab4, keyCombination: KeyCombination(key: "4", modifiers: [.command])),
            KeyboardShortcut(action: .goToTab5, keyCombination: KeyCombination(key: "5", modifiers: [.command])),
            KeyboardShortcut(action: .goToTab6, keyCombination: KeyCombination(key: "6", modifiers: [.command])),
            KeyboardShortcut(action: .goToTab7, keyCombination: KeyCombination(key: "7", modifiers: [.command])),
            KeyboardShortcut(action: .goToTab8, keyCombination: KeyCombination(key: "8", modifiers: [.command])),
            KeyboardShortcut(action: .goToLastTab, keyCombination: KeyCombination(key: "9", modifiers: [.command])),
            KeyboardShortcut(action: .duplicateTab, keyCombination: KeyCombination(key: "d", modifiers: [.option])),
            KeyboardShortcut(action: .toggleTopBarAddressView, keyCombination: KeyCombination(key: "t", modifiers: [.command, .option])),

            // Space Management
            KeyboardShortcut(action: .nextSpace, keyCombination: KeyCombination(key: "right", modifiers: [.command, .option])),
            KeyboardShortcut(action: .previousSpace, keyCombination: KeyCombination(key: "left", modifiers: [.command, .option])),
            KeyboardShortcut(action: .goToSpace1, keyCombination: KeyCombination(key: "1", modifiers: [.control])),
            KeyboardShortcut(action: .goToSpace2, keyCombination: KeyCombination(key: "2", modifiers: [.control])),
            KeyboardShortcut(action: .goToSpace3, keyCombination: KeyCombination(key: "3", modifiers: [.control])),
            KeyboardShortcut(action: .goToSpace4, keyCombination: KeyCombination(key: "4", modifiers: [.control])),
            KeyboardShortcut(action: .goToSpace5, keyCombination: KeyCombination(key: "5", modifiers: [.control])),
            KeyboardShortcut(action: .goToSpace6, keyCombination: KeyCombination(key: "6", modifiers: [.control])),
            KeyboardShortcut(action: .goToSpace7, keyCombination: KeyCombination(key: "7", modifiers: [.control])),
            KeyboardShortcut(action: .goToSpace8, keyCombination: KeyCombination(key: "8", modifiers: [.control])),
            KeyboardShortcut(action: .goToSpace9, keyCombination: KeyCombination(key: "9", modifiers: [.control])),

            // Window Management
            KeyboardShortcut(action: .newWindow, keyCombination: KeyCombination(key: "n", modifiers: [.command])),
            KeyboardShortcut(action: .closeWindow, keyCombination: KeyCombination(key: "w", modifiers: [.command, .shift])),
            KeyboardShortcut(action: .closeBrowser, keyCombination: KeyCombination(key: "q", modifiers: [.command])),
            KeyboardShortcut(action: .toggleFullScreen, keyCombination: KeyCombination(key: "f", modifiers: [.command, .control])),

            // Tools & Features
            KeyboardShortcut(action: .openCommandPalette, keyCombination: KeyCombination(key: "p", modifiers: [.command, .shift])),
            KeyboardShortcut(action: .openDevTools, keyCombination: KeyCombination(key: "i", modifiers: [.command, .option])),
            KeyboardShortcut(action: .openDevPanel, keyCombination: KeyCombination(key: "j", modifiers: [.command, .option])),
            KeyboardShortcut(action: .pickElement, keyCombination: KeyCombination(key: "x", modifiers: [.command, .shift])),
            KeyboardShortcut(action: .viewDownloads, keyCombination: KeyCombination(key: "j", modifiers: [.command, .shift])),
            KeyboardShortcut(action: .viewHistory, keyCombination: KeyCombination(key: "y", modifiers: [.command])),
            KeyboardShortcut(action: .expandAllFolders, keyCombination: KeyCombination(key: "e", modifiers: [.command, .shift])),

            // Missing shortcuts that exist in NookCommands
            KeyboardShortcut(action: .focusAddressBar, keyCombination: KeyCombination(key: "l", modifiers: [.command])),
            KeyboardShortcut(action: .findInPage, keyCombination: KeyCombination(key: "f", modifiers: [.command])),
            KeyboardShortcut(action: .zoomIn, keyCombination: KeyCombination(key: "+", modifiers: [.command])),
            KeyboardShortcut(action: .zoomOut, keyCombination: KeyCombination(key: "-", modifiers: [.command])),
            KeyboardShortcut(action: .actualSize, keyCombination: KeyCombination(key: "0", modifiers: [.command])),

            // NEW: Menu shortcuts that were missing from ShortcutAction
            KeyboardShortcut(action: .toggleSidebar, keyCombination: KeyCombination(key: "s", modifiers: [.command])),
            KeyboardShortcut(action: .toggleAIAssistant, keyCombination: KeyCombination(key: "a", modifiers: [.command, .shift])),
            KeyboardShortcut(action: .togglePictureInPicture, keyCombination: KeyCombination(key: "p", modifiers: [.command, .shift])),
            KeyboardShortcut(action: .copyCurrentURL, keyCombination: KeyCombination(key: "c", modifiers: [.command, .shift])),
            KeyboardShortcut(action: .printPage, keyCombination: KeyCombination(key: "p", modifiers: [.command])),
            KeyboardShortcut(action: .hardReload, keyCombination: KeyCombination(key: "r", modifiers: [.command, .shift])),
            KeyboardShortcut(action: .muteUnmuteAudio, keyCombination: KeyCombination(key: "m", modifiers: [.command])),
            KeyboardShortcut(action: .installExtension, keyCombination: KeyCombination(key: "e", modifiers: [.command, .shift])),
            KeyboardShortcut(action: .customizeSpaceGradient, keyCombination: KeyCombination(key: "g", modifiers: [.command, .shift])),
            KeyboardShortcut(action: .organizeTabs, keyCombination: KeyCombination(key: "o", modifiers: [.command, .shift, .option])),
            KeyboardShortcut(action: .togglePinTab, keyCombination: KeyCombination(key: "d", modifiers: [.command])),
            KeyboardShortcut(action: .stopLoading, keyCombination: KeyCombination(key: ".", modifiers: [.command]))
        ]
    }
}