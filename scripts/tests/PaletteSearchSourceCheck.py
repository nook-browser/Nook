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
assert 'if let calculationResult' in palette, '2+2= has no local palette result'
assert 'if calculationResult != nil {' in palette, 'The calculator row must suppress remote suggestions'
assert 'significant.count <= 15' in palette, 'Fractional precision beyond the copy format must be rejected'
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
