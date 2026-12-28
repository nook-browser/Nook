// Licensed under GPL-3.0. See LICENSE.
// Run against a Debug build: python3 scripts/tests/PaletteSearchSourceCheck.py <derived-data>

import Foundation
@testable import Nook

@main
struct PaletteRefinementCheck {
    static func main() {
        precondition(PaletteCalculator.result(for: "2+2=") == "4")
        precondition(PaletteCalculator.result(for: "2 + 3 × (4 − 1)") == "11")
        precondition(PaletteCalculator.result(for: "-12 / 3 / 2=") == "-2")
        precondition(PaletteCalculator.result(for: "1/0=") == nil)
        precondition(PaletteCalculator.result(for: "2+2==") == nil)
        precondition(PaletteCalculator.result(for: "staging approvals") == nil)
        precondition(PaletteCalculator.result(for: "12345") == nil)
        // Review follow-up: dates and phone numbers stay searchable without an explicit "=".
        precondition(PaletteCalculator.result(for: "2026-12-28") == nil)
        precondition(PaletteCalculator.result(for: "1-800-555-1234") == nil)
        precondition(PaletteCalculator.result(for: "2026-12-28=") == "1986")
        precondition(PaletteCalculator.result(for: "2-3") == "-1")
        // Review follow-up: rounded integer results are rejected instead of copied.
        precondition(PaletteCalculator.result(for: "999999999*999999999=") == nil)
        precondition(PaletteCalculator.result(for: "9007199254740991+0=") == nil)
        precondition(PaletteCalculator.result(for: "9007199254740993-9007199254740992=") == nil)
        precondition(PaletteCalculator.result(for: "1000000*1000000=") == "1000000000000")
        // Review follow-up: fractional results the 15-significant-digit format would round.
        precondition(PaletteCalculator.result(for: "0.12345678901234567+0=") == nil)
        precondition(PaletteCalculator.result(for: "123456789012.123456+0=") == nil)
        // The decimal separator follows the machine locale ("0,3" under da_DK); normalizing
        // keeps this regression honest on any locale.
        precondition((PaletteCalculator.result(for: "0.1+0.2=") ?? "").replacingOccurrences(of: ",", with: ".") == "0.3")
        print("Palette calculator checks passed")
    }
}
