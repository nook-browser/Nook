// Licensed under GPL-3.0. See LICENSE.
//
//  PaletteQuery.swift
//  Nook
//
//  What the typed text means to the palette beyond a search: an extension's name, or arithmetic.
//

import Foundation

enum PaletteQuery {
    /// Whether every typed word starts a word in one of the labels. One letter matches nothing.
    static func matches(_ query: String, labels: [String]) -> Bool {
        func split(_ text: String) -> [Substring] { text.split { !$0.isLetter && !$0.isNumber } }
        let typed = split(query)
        guard typed.reduce(0, { $0 + $1.count }) >= 2 else { return false }
        let words = labels.flatMap(split)
        return typed.allSatisfy { part in
            words.contains { $0.range(of: part, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    /// The words in a model's answer: eight at most, no punctuation around them, none twice.
    static func searchWords(_ answer: String) -> [String] {
        var seen = Set<String>()
        return Array(answer.prefix(160).split { $0.isWhitespace || $0 == "," }
            .map { $0.trimmingCharacters(in: .punctuationCharacters).lowercased() }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .prefix(8))
    }

    /// The words that find something together. Search wants every word on the page, so one the
    /// title does not use would empty the list; it is left out instead.
    @MainActor
    static func wordsFinding(_ words: [String], match: (String) async -> Bool) async -> [String] {
        var kept: [String] = []
        for word in words where await match((kept + [word]).joined(separator: " ")) { kept.append(word) }
        return kept
    }

    /// Rows extensions may take under the leading ones: two at most, and one stays for a tab or
    /// history match when there is one.
    static func extensionSlots(limit: Int, leading: Int, others: Int) -> Int {
        min(2, max(0, limit - leading - min(others, 1)))
    }
}

/// A bounded arithmetic grammar, not a general expression evaluator. Only a query ending in "="
/// is arithmetic: 24/7, 9/11 and 555-1234 are searches.
struct PaletteCalculator {
    private var input: String.SubSequence
    private var hasOperator = false
    /// The copy format holds 15 significant digits, so a larger number is rejected, not rounded.
    private static let exactLimit: Decimal = 1_000_000_000_000_000

    static func result(for query: String) -> String? {
        guard query.utf8.count <= 120 else { return nil }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.last == "=" else { return nil }
        var parser = Self(input: text.dropLast())
        guard let value = parser.expression(), parser.take() == nil,
              parser.hasOperator else { return nil }
        return value.formatted(.number.grouping(.never).precision(.significantDigits(1...15)))
    }

    private mutating func take() -> Character? {
        while input.first?.isWhitespace == true { input.removeFirst() }
        return input.first
    }

    private mutating func expression(_ minPrecedence: Int = 0) -> Decimal? {
        guard var value = operand() else { return nil }
        while let op = take(), let priority = precedence(of: op), priority >= minPrecedence {
            input.removeFirst()
            hasOperator = true
            guard let rhs = expression(priority + 1) else { return nil }
            switch op {
            case "+": value += rhs
            case "-", "−": value -= rhs
            case "*", "×": value *= rhs
            default:
                guard rhs != 0 else { return nil }
                value /= rhs
            }
            guard abs(value) < Self.exactLimit else { return nil }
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

    private mutating func operand() -> Decimal? {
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
        // Decimal reads the front of "1.2.3" and stops, so the shape is checked here.
        guard digits.contains(where: \.isNumber), digits.filter({ $0 == "." }).count <= 1,
              let value = Decimal(string: String(digits)), value < Self.exactLimit else { return nil }
        // The copy format holds 15 significant digits; a literal carrying more decimal
        // precision would be silently rounded when it is displayed or copied.
        var significant = String(digits.split(separator: ".").joined())
        while significant.hasPrefix("0") { significant.removeFirst() }
        while significant.hasSuffix("0") { significant.removeLast() }
        guard significant.count <= 15 else { return nil }
        return value
    }
}
