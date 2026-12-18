// Licensed under GPL-3.0. See LICENSE.
//
// swiftc Nook/Models/KeyboardShortcut/KeyboardShortcut.swift scripts/tests/FunctionKeyShortcutCheck.swift -o /tmp/function-key-shortcut-check && /tmp/function-key-shortcut-check

import AppKit

@main
struct FunctionKeyShortcutCheck {
    static func main() throws {
        for number in 1...12 {
            let name = "f\(number)"
            let scalar = UnicodeScalar(NSF1FunctionKey + number - 1)!
            let characters = String(scalar)
            for flags: NSEvent.ModifierFlags in [[.function], [.function, .shift]] {
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                             timestamp: 0, windowNumber: 0, context: nil,
                                             characters: characters, charactersIgnoringModifiers: characters,
                                             isARepeat: false, keyCode: 0)!
                let modifiers: Modifiers = flags.contains(.shift) ? [.shift] : []
                let expected = KeyCombination(key: name, modifiers: modifiers)
                precondition(KeyCombination.functionKeyCharacter(for: name) == Character(scalar))
                let recorded = KeyCombination(from: event)!
                precondition(recorded == expected, "Recorder must receive \(name) with its modifiers")
                let data = try JSONEncoder().encode(recorded)
                let saved = try JSONDecoder().decode(KeyCombination.self, from: data)
                precondition(saved.lookupKey == recorded.lookupKey && saved.matches(event))
                precondition(saved.displayString == modifiers.displayStrings.joined() + name.uppercased())
                // Existing modified bindings could have saved the raw AppKit character.
                let legacy = KeyCombination(key: characters, modifiers: modifiers)
                precondition(legacy.lookupKey == saved.lookupKey && legacy.matches(event))
            }
        }
        print("PASS: F1–F12 recording, persistence, matching, display and legacy bindings")
    }
}
