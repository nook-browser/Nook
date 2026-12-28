// Licensed under GPL-3.0. See LICENSE.
//
//  PaletteQueryCheck.swift
//  Nook
//
//  What the palette calculates, which extensions it lists, and how many rows they take.
//
//    swiftc CommandPalette/PaletteQuery.swift scripts/tests/PaletteQueryCheck.swift -o /tmp/palette-query && /tmp/palette-query
//

import Foundation

@main
struct PaletteQueryCheck {
    static func main() async {
        let results: [(String, String?)] = [
            ("2+2=", "4"),
            ("2 + 3 × (4 − 1) =", "11"),
            ("-12 / 3 / 2=", "-2"),
            ("0.1+0.2=", "0.3"),
            ("2026-12-28=", "1986"),
            ("1000000*1000000=", "1000000000000"),
            ("100000000000000+0.01-100000000000000=", "0.01"),
            ("1/3*3=", "1"), ("2-2=", "0"), (".5+1.=", "1.5"),
            // Searches: nothing without "=".
            ("2+2", nil), ("24/7", nil), ("9/11", nil), ("12/28/2026", nil), ("555-1234", nil),
            ("1-800-555-1234", nil), ("staging approvals", nil),
            // Not arithmetic, or no exact answer to copy.
            ("", nil), ("=", nil), ("12345=", nil), ("2+2==", nil), ("1.2.3+1=", nil), (".+1=", nil), ("0/0=", nil), ("(2+2=", nil), ("1/0=", nil),
            ("999999999*999999999=", nil), ("9007199254740991+0=", nil), ("0.12345678901234567+0=", nil),
            (String(repeating: "(", count: 200) + "1+1=", nil),
        ]
        for (query, expected) in results {
            // The result uses the Mac's own decimal separator.
            let got = PaletteCalculator.result(for: query)?.replacingOccurrences(of: ",", with: ".")
            precondition(got == expected, "\(query) gave \(got ?? "nil")")
        }

        let ublock = ["uBlock Origin", "", "uBlock₀"]
        precondition(PaletteQuery.matches("ublock", labels: ublock))
        precondition(PaletteQuery.matches("ori ubl", labels: ublock))
        precondition(PaletteQuery.matches("cafe", labels: ["Café Tools"]))
        precondition(PaletteQuery.matches("github", labels: ["Refined-GitHub"]))
        precondition(PaletteQuery.matches("Refined-GitHub", labels: ["Refined-GitHub"]))
        precondition(!PaletteQuery.matches("lock", labels: ublock), "letters inside a word are no match")
        precondition(!PaletteQuery.matches("ublock news", labels: ublock), "every word must match")
        precondition(!PaletteQuery.matches("u", labels: ublock), "one letter is no match")
        precondition(!PaletteQuery.matches("  ", labels: ublock))

        // A leading tab, the typed row and Look It Up leave two rows.
        precondition(PaletteQuery.extensionSlots(limit: 5, leading: 3, others: 4) == 1)
        precondition(PaletteQuery.extensionSlots(limit: 5, leading: 3, others: 0) == 2)
        precondition(PaletteQuery.extensionSlots(limit: 5, leading: 1, others: 4) == 2)
        precondition(PaletteQuery.extensionSlots(limit: 5, leading: 5, others: 4) == 0)

        precondition(PaletteQuery.searchWords(" Actors, reentrancy,  “Swift” actors ") == ["actors", "reentrancy", "swift"])
        precondition(PaletteQuery.searchWords("moka,pot") == ["moka", "pot"])
        precondition(PaletteQuery.searchWords("c++ 1 2 3 4 5 6 7 8") == ["c++", "1", "2", "3", "4", "5", "6", "7"])
        precondition(PaletteQuery.searchWords(" , . ").isEmpty)
        let page = "building a log cabin alone"
        let finds: (String) async -> Bool = { $0.split(separator: " ").allSatisfy(page.contains) }
        let kept = await PaletteQuery.wordsFinding(["cabin", "constructs", "alone"], match: finds)
        precondition(kept == ["cabin", "alone"], "a word the page lacks is skipped, not the ones after it")
        let none = await PaletteQuery.wordsFinding(["lisbon", "flights"], match: finds)
        precondition(none.isEmpty)
        print("palette query checks passed")
    }
}
