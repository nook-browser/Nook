#!/usr/bin/env python3
# Licensed under GPL-3.0. See LICENSE.
"""Check shared palette wiring; pass Debug derived data to also test the provider boundary."""
from pathlib import Path
from shutil import copy2
from subprocess import run
from tempfile import TemporaryDirectory
import sys

root = Path(__file__).resolve().parents[2]
commands = (root / "App/NookCommands.swift").read_text()
assert 'commandPalette?.open()' in commands.split('Button("New Tab")', 1)[1].split('Button(', 1)[0]
assert 'commandPalette?.open(prefill:' in commands.split('Button("Open Command Bar")', 1)[1].split('Button(', 1)[0]
palette = (root / "CommandPalette/CommandPaletteView.swift").read_text()
assert 'extensionActions(for: userTypedText)' in palette, 'Extension matches are not in the shared palette'
extension_rows = palette.split('private func extensionActions(for query:', 1)[1].split('private var leadTab:', 1)[0]
assert 'action.isEnabled' not in extension_rows, 'Tab-specific action state must not hide an installed extension'
assert 'context.action(for: nil)?.label' in extension_rows, 'Match the default label when the tab has no action'
assert 'triggerAction(for: ext.id, in: windowState)' in palette
assert 'onChange(of: visibleSuggestions)' in palette, 'Selection must reset when rows shift under it'
assert 'actionID' not in palette, 'Row identity must not rely on action IDs alone'
assert 'onReceive(extensionSetChanges)' in palette, 'Extension registration must re-render the palette row check'
library = (root / "Nook/Components/Extensions/ExtensionLibraryView.swift").read_text()
assert "hasn't finished loading" in library, 'Rejected activation needs user-visible feedback'
assert 'hasAccessToPrivateData' in library, 'Private-window rejection needs user-visible feedback'
assert 'includeWebSuggestions: false' in palette, 'AI-refined queries must search locally'
assert 'if let calculationResult' in palette, '2+2= has no local palette result'
assert 'if calculationResult != nil {' in palette, 'The calculator row must suppress remote suggestions'
assert 'significant.count <= 15' in palette, 'Fractional precision beyond the copy format must be rejected'
return_handler = palette.split('.onKeyPress(keys: [.return])', 1)[1].split('.onKeyPress(.rightArrow)', 1)[0]
assert 'guard lookupAvailable else' in return_handler, 'Shift-Return with no model must not fall through to web search'
assert '@AppStorage("palette.shortcutHintOpens")' in palette, 'Shortcut onboarding must persist across launches'
space_change = palette.split('.onChange(of: windowState.spaceID)', 1)[1].split('.onChange', 1)[0]
assert 'resetRefinement()' in space_change and 'text = userTypedText' in space_change, (
    'Space changes must clear refinement and restore the typed query'
)
history_delete = palette.split('private func removeSelectedHistoryRow()', 1)[1].split('private var', 1)[0]
assert 'if refinedTerms != nil' in history_delete and 'navigateSuggestions(direction: 0)' in history_delete, (
    'Deleting a refined history row must restore the query without triggering an ordinary search'
)
actions = palette.split('private var paletteActions:', 1)[1].split('private func extensionActions(', 1)[0]
assert 'actions.insert(PaletteAction(id: "refine"' in actions and 'run: refineSearch), at: 0)' in actions, (
    'AI refinement must precede extension rows so it remains reachable when the palette is full'
)
print('Palette wiring checks passed')

if len(sys.argv) > 1:
    derived = Path(sys.argv[1]).resolve()
    products = derived / 'Build/Products/Debug'
    frameworks = products / 'Nook.app/Contents/Frameworks'
    with TemporaryDirectory(prefix='nook-palette-check-') as folder:
        library = Path(folder) / 'Nook.debug.dylib'
        executable = Path(folder) / 'PaletteRefinementCheck'
        copy2(products / 'Nook.app/Contents/MacOS/Nook.debug.dylib', library)
        run(['codesign', '--force', '--sign', '-', library], check=True)
        run([
            'xcrun', 'swiftc', '-parse-as-library', '-I', products, '-I', products / 'include',
            '-I', derived / 'SourcePackages/checkouts/swift-atomics/Sources/_AtomicsShims/include',
            '-Xcc', '-fmodule-map-file=' + str(derived / 'Build/Intermediates.noindex/GeneratedModuleMaps/MuteableWKWebView.modulemap'),
            '-F', products, '-F', frameworks, root / 'scripts/tests/PaletteRefinementCheck.swift',
            library, '-Xlinker', '-rpath', '-Xlinker', '@executable_path',
            '-Xlinker', '-rpath', '-Xlinker', frameworks, '-o', executable,
        ], check=True)
        run([executable], check=True)
