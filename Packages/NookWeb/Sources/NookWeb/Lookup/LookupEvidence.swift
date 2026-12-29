// Licensed under GPL-3.0. See LICENSE.
//
//  LookupEvidence.swift
//  NookWeb
//
//  What a page says about a claim, found by code: the passage that backs it, a price under a
//  thing's own heading, a table that compares two things, a plan split into its days. The rules
//  and limits here were scored on saved lookups; change none without scoring again.
//  Foundation only, so `Checks/LookupEvidenceCheck.swift` can compile it.
//

import Foundation

/// A page's sentences, with their words, figures and paragraph worked out once.
public struct LookupLines: Sendable {
    let sentences: [String]
    let words: [Set<String>]
    let figures: [Set<String>]
    let paragraph: [Int]
    /// The headings that open with a year, as a list of car models does.
    let models: String

    public init(_ text: String) {
        var sentences: [String] = [], paragraph: [Int] = []
        for (number, line) in text.split(separator: "\n").enumerated() {
            let found = LookupEvidence.sentences(String(line))
            sentences += found
            paragraph += found.map { _ in number }
        }
        self.sentences = sentences
        self.paragraph = paragraph
        words = sentences.map(LookupEvidence.words)
        figures = sentences.map(LookupEvidence.figures)
        models = sentences.filter { $0.count < LookupEvidence.longestHeading && $0.hasPrefix("20") }.joined(separator: "\n")
    }

    /// A short line of its own, as headings are.
    func isHeading(_ index: Int) -> Bool {
        sentences[index].count < LookupEvidence.longestHeading
            && (index == 0 || paragraph[index - 1] != paragraph[index])
            && (index + 1 >= sentences.count || paragraph[index + 1] != paragraph[index])
    }
}

/// The stretch of a page that covers most of a claim.
public struct LookupPassage: Equatable, Sendable {
    public var text = ""
    /// The share of the claim's words the stretch holds, and whether it holds every figure.
    public var coverage = 0.0
    public var hasFigures = false
}

public enum LookupEvidence {
    static let longestHeading = 90
    /// Characters a passage may run to, sentences it may span, and how far below its heading it may start.
    private static let longestPassage = 620
    private static let mostSentences = 12
    private static let reach = 1500
    private static let leastCoverage = 0.45
    private static let priceWithin = 6
    private static let mostHeads = 20

    // MARK: - Words

    private static let common = Set("""
        a an the is are was were be been it its this that these those they their them of to in on at by for from with and or as has have \
        had can will also more most you your which who than into when while so but best offers offering offer making make makes \
        features feature priced available like including include up use using uses provides provide ideal great
        """.split(separator: " ").map(String.init))

    /// `text` as lowercase words, with 1,399.00 as 1399 and a currency sign kept on its number.
    static func tokens(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: #"'s\b"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=\d),(?=\d)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(\d)\.00\b"#, with: "$1", options: .regularExpression)
            .split { !($0.isLetter || $0.isNumber || ".$€£'".contains($0)) }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".'")) }.filter { !$0.isEmpty }
    }

    /// The words that carry meaning, cut to five letters so "charging" matches "charge".
    static func words(_ text: String) -> Set<String> {
        Set(tokens(text).filter { !common.contains($0) }.map { $0.contains(where: \.isNumber) ? $0 : String($0.prefix(5)) })
    }

    static func figures(_ text: String) -> Set<String> {
        Set(tokens(text).filter { $0.contains(where: \.isNumber) }
            .map { $0.filter { $0.isNumber || $0 == "." }.trimmingCharacters(in: CharacterSet(charactersIn: ".")) })
    }

    static func sentences(_ line: String) -> [String] {
        var out: [String] = []
        var start = line.startIndex
        for end in ranges(#"[.!?]["”']?\s+(?=[A-Z“"$€])"#, in: line) {
            out.append(String(line[start..<end.upperBound]))
            start = end.upperBound
        }
        out.append(String(line[start...]))
        return out.map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.count > 3 || !prices($0).isEmpty }
    }

    /// The words inside a sentence that start with a capital: names, mostly.
    private static func properNouns(_ text: String) -> Set<String> {
        var out = Set<String>()
        for range in ranges(#"\b[A-Z][\p{L}\d'’-]*"#, in: text) {
            let before = text[..<range.lowerBound].last { !$0.isWhitespace }
            if let before, !".:!?".contains(before) { out.formUnion(words(String(text[range]))) }
        }
        return out
    }

    private static func ranges(_ pattern: String, in text: String) -> [Range<String.Index>] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text) }
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: - Names

    /// What `line` says besides `name`, or nil when it does not hold the name word for word.
    /// `bare` also takes the name without its first word, usually the maker's.
    static func rest(of line: String, without name: String, bare: Bool = false) -> [String]? {
        var wanted = tokens(name)
        let held = tokens(line)
        for _ in 0..<(bare ? 2 : 1) {
            if !wanted.isEmpty, held.count >= wanted.count,
               let at = (0...(held.count - wanted.count)).first(where: { Array(held[$0..<($0 + wanted.count)]) == wanted }) {
                return Array(held[..<at] + held[(at + wanted.count)...])
            }
            if wanted.count < 2 { return nil }
            wanted.removeFirst()
        }
        return nil
    }

    /// Words that make a name another model's: the Carry-On is not the Carry-On Flex.
    private static let variants = Set("""
        flex bigger pro max ultra plus mini aluminum se lite signature edition combo softside expandable large medium trunk air gen elite \
        classic premium omni edge
        """.split(separator: " ").map(String.init))

    /// Words that may follow a thing's name and still mean the same thing.
    private static let plain = words("""
        wireless noise active smart robot cordless electric portable compact home indoor outdoor air office kitchen review buy at in for \
        restaurant bar pizza pizzeria cafe hotel headphones earbuds chair machine purifier vacuum laptop
        """)

    /// Where `line` holds `name`, whatever stands between its words.
    private static func range(of name: String, in line: String) -> Range<String.Index>? {
        let words = tokens(name).map(NSRegularExpression.escapedPattern)
        guard !words.isEmpty else { return nil }
        return line.range(of: #"(?<![\p{L}\d])"# + words.joined(separator: #"(?:['’]s)?[^\p{L}\d]+"#) + #"(?:['’]s)?(?![\p{L}\d])"#, options: [.regularExpression, .caseInsensitive])
    }

    /// Whether `line` speaks of a longer name than `name`: the Barista Express Impress is not the
    /// Barista Express. `about` is the request, whose own words may follow any name.
    static func isSibling(_ line: String, of name: String, about: Set<String>) -> Bool {
        let short = tokens(name).dropFirst().joined(separator: " ")
        guard let found = range(of: name, in: line) ?? (short.contains(" ") ? range(of: short, in: line) : nil),
              let next = line[found.upperBound...].range(of: #"^ [\p{Lu}\d][\p{L}\d-]*"#, options: .regularExpression) else { return false }
        return !words(String(line[next])).isSubset(of: about.union(plain))
    }

    /// A heading for exactly this thing, never a sibling's.
    static func isHeading(_ line: String, for name: String, about: Set<String>) -> Bool {
        guard line.count < longestHeading, let rest = rest(of: line, without: name), !isSibling(line, of: name, about: about) else { return false }
        return !rest.contains { word in
            variants.contains(word) || (word.contains(where: \.isNumber) && !word.contains(where: "$€£".contains) && word.count < 4)
        }
    }

    /// Whether some line names the thing, whole or without its first word.
    public static func names(_ name: String, in lines: LookupLines) -> Bool {
        lines.sentences.contains { rest(of: $0, without: name, bare: true) != nil }
    }

    /// Whether the page gives the thing a heading of its own, as a list of picks does.
    public static func lists(_ name: String, about request: String, in lines: LookupLines) -> Bool {
        let about = words(request)
        return lines.sentences.indices.contains { lines.isHeading($0) && isHeading(lines.sentences[$0], for: name, about: about) }
    }

    /// Two names, or two sentences, that say the same: one holds four fifths of the other's words.
    /// The words of `request` do not count: asked for desks, "Uplift V3" is the "Uplift V3 Standing Desk".
    public static func sameThing(_ a: String, _ b: String, about request: String = "") -> Bool {
        let asked = words(request).filter { $0.count > 3 }
        func own(_ name: String) -> Set<String> {
            let all = words(name), left = all.filter { word in !asked.contains { $0.hasPrefix(word) || word.hasPrefix($0) } }
            return left.isEmpty ? all : left
        }
        let a = own(a), b = own(b)
        guard !a.isEmpty, !b.isEmpty else { return false }
        // "Pro 3" and "Pro 2" share most of their words and are two things.
        guard a.filter({ $0.contains(where: \.isNumber) }) == b.filter({ $0.contains(where: \.isNumber) }) else { return false }
        return a.intersection(b).count * 10 >= max(a.count, b.count) * 8
    }

    /// Whether `sentence` only says again what `earlier` says: the same thing, or the same figures
    /// with half of its words.
    public static func repeats(_ sentence: String, _ earlier: String) -> Bool {
        let new = words(sentence), old = words(earlier), figures = figures(sentence)
        return sameThing(sentence, earlier)
            || (!figures.isEmpty && figures.isSubset(of: self.figures(earlier)) && new.intersection(old).count * 2 >= new.count)
    }

    /// Whether every word of `label` that carries meaning is in `text`, and every figure in `said`:
    /// a year in the question is not yet the answer.
    public static func isDrawn(_ label: String, from text: String, figures said: String? = nil) -> Bool {
        let need = words(label)
        return !need.isEmpty && need.isSubset(of: words(text)) && figures(label).isSubset(of: figures(said ?? text))
    }

    /// The one amount, measure or date in `sentence`, as written. Empty when it holds none, or
    /// several, or runs long: then no single figure stands for it.
    public static func mainFigure(of sentence: String) -> String {
        let month = "(?:January|February|March|April|May|June|July|August|September|October|November|December)"
        let number = #"\d[\d,]*(?:\.\d+)?"#
        let unit = "(?:million|billion|trillion|percent|hours?|minutes?|seconds?|days?|weeks?|months?|years?|miles?|kilometers?|feet|pounds|ounces|grams|degrees|calories|kWh|kW|mph|mpg)"
        let found = ranges("\\b\(month) \\d{1,2}(?:, \\d{4})?|[$€£]\(number)(?: (?:million|billion|trillion))?|\\b\(number)(?:(?: to |[-–])\(number))?(?:%| ?°[FC]| \(unit)\\b)", in: sentence)
        guard found.count == 1, sentence.count <= 120, let figure = found.first.map({ String(sentence[$0]) }), figure.count <= 18 else { return "" }
        return figure
    }

    /// Whether `request` is answered by one amount or date, which then heads the page.
    public static func asksForFigure(_ request: String) -> Bool {
        matches(request, #"\bhow (many|much|long|tall|far|old|big|high|deep|fast|heavy)\b|^when\b|\bwhat (year|date|day|time|temperature|percent)"#)
    }

    /// `request` with its words capitalized as a heading's are.
    public static func headline(_ request: String) -> String {
        let small: Set<String> = ["a", "an", "the", "and", "or", "of", "in", "on", "at", "to", "for", "with", "vs", "by", "is", "from"]
        let capitals: Set<String> = ["ii", "iii", "iv", "vi", "vii", "ev", "tv", "ai", "uk", "usa", "nyc", "dc", "usb", "4k", "8k"]
        return request.split(separator: " ").enumerated().map { index, word in
            if capitals.contains(String(word)) { return word.uppercased() }
            return word != word.lowercased() || (index > 0 && small.contains(String(word))) ? String(word) : word.prefix(1).uppercased() + word.dropFirst()
        }.joined(separator: " ")
    }

    // MARK: - Passages

    /// The stretch of `lines` that covers most of `claim`. With `name`, only stretches that name
    /// the thing or sit under its heading, and none that runs into one of `others` or the next award.
    public static func passage(for claim: String, name: String? = nil, others: [String] = [], about request: String = "", in lines: LookupLines) -> LookupPassage {
        let need = words(claim), figures = figures(claim), nameWords = name.map(words) ?? [], about = words(request)
        let named = lines.words.indices.map { index in
            !nameWords.isEmpty && nameWords.intersection(lines.words[index]).count * 10 >= nameWords.count * 8
                && !isSibling(lines.sentences[index], of: name ?? "", about: about)
        }
        // Worked out once: every stretch asks it of every line.
        let others = nameWords.isEmpty ? [] : lines.sentences.indices.map { index -> Bool in
            guard lines.isHeading(index), !named[index] else { return false }
            let line = lines.sentences[index]
            return others.contains { rest(of: line, without: $0, bare: true) != nil } || (name.map { isSibling(line, of: $0, about: about) } ?? false)
                // "Best budget" over another thing's name opens that thing's part.
                || (matches(line, #"^best\b"#) && index + 1 < named.count && lines.isHeading(index + 1) && !named[index + 1])
        }
        func isOther(_ index: Int) -> Bool { !others.isEmpty && others[index] }
        /// The nearest sentence at or above `index` that names the thing for it, -1 for none.
        func head(of index: Int) -> Int {
            var at = index, far = 0
            while at >= 0, far < reach {
                if named[at], at == index || lines.paragraph[at] == lines.paragraph[index] || lines.isHeading(at) { return at }
                if isOther(at) { return -1 }
                far += lines.sentences[at].count
                at -= 1
            }
            return -1
        }
        var best: (score: Double, passage: LookupPassage)?
        for start in lines.sentences.indices {
            var heading: Int?
            if !nameWords.isEmpty {
                let found = head(of: start)
                if found < 0 { continue }
                if found < start { heading = found }
            }
            var length = heading.map { lines.sentences[$0].count } ?? 0
            var held = heading.map { lines.words[$0] } ?? [], heldFigures = heading.map { lines.figures[$0] } ?? []
            for end in start..<min(start + mostSentences, lines.sentences.count) {
                length += lines.sentences[end].count + 1
                if end > start, length > longestPassage || isOther(end) { break }
                held.formUnion(lines.words[end])
                heldFigures.formUnion(lines.figures[end])
                let coverage = Double(need.intersection(held).count) / Double(max(1, need.count))
                let whole = figures.isSubset(of: heldFigures)
                let score = coverage + (whole ? 0.5 : 0) - Double(length) / 5000
                if score > best?.score ?? 0 {
                    let text = (heading.map { [lines.sentences[$0]] } ?? []) + lines.sentences[start...end]
                    best = (score, LookupPassage(text: text.joined(separator: "\n"), coverage: coverage, hasFigures: whole))
                }
            }
        }
        return best?.passage ?? LookupPassage()
    }

    /// Why code alone turns `claim` down, nil when a model may be asked. `context` is what else
    /// may supply a name: the page's title and the thing's own name.
    public static func objection(to claim: String, passage: LookupPassage, context: String, in lines: LookupLines? = nil) -> String? {
        if matches(claim, #"\b(events|list|listed|see|shown|described|details|section|table) (below|above)\b|\bclick\b|^the following\b|\bthis (article|guide|page|list)\b"#) {
            return "points at the page"
        }
        if matches(claim, #"(\.\.\.|…)\W*$|\b(are|is|was|were|the|a|an|and|or|of|with|to|for|in|at|that)\W*$"#) { return "cut off" }
        if isSpoken(claim) { return "voice" }
        if passage.text.isEmpty { return "no passage" }
        if !passage.hasFigures { return "figure" }
        if passage.coverage < leastCoverage { return "coverage" }
        if !properNouns(claim).isSubset(of: words(passage.text + " " + context)) { return "name" }
        // "All-in-one" and "tangle-free" are not "all" and "free".
        let loose = claim.replacingOccurrences(of: #"\b\w+(-\w+)+\b"#, with: "", options: .regularExpression)
        if !words(loose).intersection(absolute).isSubset(of: words(passage.text)) { return "absolute" }
        if matches(claim, "favorite"), matches(passage.text, #"\b(my|our) (\w+ )?favorite|\bpersonal favorite"#) { return "voice" }
        if !places(of: passage.text, in: claim).isSubset(of: words(claim + " " + context)) { return "scope" }
        // One visit's Christmas trees are not there in June.
        if !words(claim).intersection(seasonal).isSubset(of: words(context)) { return "season" }
        if isFromRow(claim, passage.text, lines) { return "table row" }
        if let year = oldYear(in: passage.text + "\n" + (lines?.models ?? ""), of: claim), !figures(claim).contains(year) { return "year" }
        return nil
    }

    /// Words that widen or narrow a claim. The page has to use them too.
    private static let absolute = words("""
        weekday weekend daily every everyone always never only first last largest smallest oldest newest tallest longest shortest highest \
        lowest cheapest fastest all none free entire guaranteed
        """)

    private static let seasonal = words("christmas halloween thanksgiving easter")

    /// Where a record `claim` repeats holds: "the longest-running broadcast in the USA".
    private static func places(of passage: String, in claim: String) -> Set<String> {
        let records = #"\b(largest|biggest|smallest|oldest|newest|tallest|longest|shortest|highest|lowest|fastest|busiest|first|only)\b"#
        var out = Set<String>()
        for record in ranges("(?i)" + records, in: passage) where words(claim).isSuperset(of: words(String(passage[record]))) {
            let after = String(passage[record.upperBound...].prefix { !".!?\n".contains($0) }.prefix(70))
            guard let place = ranges(#"\bin (the )?\p{Lu}[\p{L}.]*"#, in: after).first else { continue }
            out.formUnion(words(String(after[place])))
        }
        return out
    }

    /// Whether a figure of `claim` stands only in a table row that lost its columns:
    /// "Shark Stratos 96.6% 98.4% 96.3%" does not say what each one is.
    private static func isFromRow(_ claim: String, _ passage: String, _ lines: LookupLines?) -> Bool {
        guard let lines else { return false }
        var rows = Set<String>(), prose = Set<String>()
        for (index, line) in lines.sentences.enumerated() where !lines.figures[index].isEmpty && passage.contains(line) {
            let all = tokens(line), numbers = all.filter { $0.contains(where: \.isNumber) }.count
            if numbers >= 3, numbers * 2 >= all.count, !line.hasSuffix(".") { rows.formUnion(lines.figures[index]) } else { prose.formUnion(lines.figures[index]) }
        }
        return !figures(claim).intersection(rows).isSubset(of: prose)
    }

    /// Whether a plan's line is advice and no place to go: "Buy your tickets early!"
    public static func isAdvice(_ name: String) -> Bool {
        matches(name, #"[!?]\s*$|^(alternatively|if|when|tips?|note|optional(ly)?|don[’']t|make sure|remember|set an?|buy|book|skip)\b|\b(car park|parking)\b"#)
    }

    /// "Morning: Take the shuttle" as "Take the shuttle".
    public static func withoutPartOfDay(_ name: String) -> String {
        name.replacingOccurrences(of: #"(?i)^(early |late |mid-?)?(morning|afternoon|evening|night|midday|noon)\s*[:–—-]\s*(?=\S)"#, with: "", options: .regularExpression)
    }

    /// Whether the page says, where it names the thing, that it has closed for good.
    public static func isClosed(_ name: String, in lines: LookupLines) -> Bool {
        lines.sentences.indices.contains { at in
            rest(of: lines.sentences[at], without: name, bare: true) != nil
                && lines.sentences.indices.contains { ($0 == at || $0 == at + 1) && lines.paragraph[$0] == lines.paragraph[at]
                    && matches(lines.sentences[$0], #"\bclosed (indefinitely|permanently|for good)|permanently closed"#) }
        }
    }

    /// The sentence of `passage` that `claim` all but repeats, turning on the same words: "safe" is
    /// not "not safe". It is shown in the claim's place where the model declines to judge.
    public static func sentence(behind claim: String, in passage: String) -> String? {
        let need = words(claim)
        return need.isEmpty ? nil : passage.components(separatedBy: "\n").flatMap(sentences).first { line in
            line.count <= 300 && !isSpoken(line) && words(line).intersection(need).count * 10 >= need.count * 9
                && figures(claim).isSubset(of: figures(line)) && turns(line) == turns(claim)
        }
    }

    private static func turns(_ text: String) -> [String] { tokens(text).filter { turning.contains($0) || $0.hasSuffix("n't") }.sorted() }

    private static let turning = Set("""
        not no never nor neither without none cannot unless except avoid more less fewer most least over under above below before after \
        only until if may might could should
        """.split(separator: " ").map(String.init))

    /// The lines of a page's `notes` that its `text` bears out.
    public static func backed(_ notes: String, by text: String, title: String = "") -> String {
        let lines = LookupLines(text)
        return notes.components(separatedBy: .newlines).filter { note in
            let claim = note.trimmingCharacters(in: CharacterSet(charactersIn: "-•* \t"))
            let found = passage(for: claim, in: lines), need = words(claim)
            let nearest = sentences(found.text.replacingOccurrences(of: "\n", with: " ")).max { words($0).intersection(need).count < words($1).intersection(need).count }
            // The page's sentence may run on ("after a vote"); its other turns the note must keep.
            let kept = Set(turns(claim)), said = Set(turns(nearest ?? ""))
            return !claim.isEmpty && objection(to: claim, passage: found, context: title, in: lines) == nil
                && kept.isSubset(of: said) && said.subtracting(kept).isSubset(of: ["before", "after", "more", "most"])
        }.joined(separator: "\n")
    }

    /// The past model year `passage` gives a thing `claim` has figures about: "2022 Rivian R1S".
    private static func oldYear(in passage: String, of claim: String) -> String? {
        guard !figures(claim).isEmpty else { return nil }
        let said = words(claim), now = Calendar.current.component(.year, from: Date())
        return ranges(#"\b20\d\d (?=\p{Lu}[\p{L}\d]+)"#, in: passage).lazy.compactMap { found -> String? in
            let year = String(passage[found].prefix(4)), next = String(passage[found.upperBound...].prefix { $0.isLetter || $0.isNumber })
            return (Int(year) ?? now) < now && !words(next).isEmpty && words(next).isSubset(of: said) ? year : nil
        }.first
    }

    /// The page's writer talking of themselves, which reads as Nook doing so.
    private static func isSpoken(_ text: String) -> Bool {
        text.range(of: #"\b([Mm]y|[Ww]e|[Oo]urs?)(?![\w-])|(?<!War )(?<!Type )\bI(?='| [a-z])"#, options: .regularExpression) != nil
    }

    /// `claim` without emoji, without a sentence too short to say anything ("It is."), and with
    /// the page's "our tests" as "tests".
    public static func tidied(_ claim: String) -> String {
        let plain = String(claim.unicodeScalars.filter { !$0.properties.isEmojiPresentation && $0.value != 0xFE0F })
            .replacingOccurrences(of: #"\b(in|during|from|by) our (?=[\w-]+)"#, with: "$1 ", options: .regularExpression)
            .replacingOccurrences(of: #"\bour (?=\w)"#, with: "the ", options: .regularExpression)
            .replacingOccurrences(of: #"\bOur (?=\w)"#, with: "The ", options: .regularExpression)
        let all = sentences(plain.trimmingCharacters(in: .whitespacesAndNewlines))
        let kept = all.filter { words($0).count >= 2 }
        return all.count > 1 ? kept.joined(separator: " ") : plain.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether `lead` speaks of what `request` asks about, by at least one of its words.
    public static func answers(_ request: String, _ lead: String) -> Bool {
        let asked = words(request).subtracting(words("how much many what when why who where does do did should long take get day year tell me about"))
        let said = words(lead)
        // "How long" is not answered by a sentence without a number.
        if asksForFigure(request), !matches(lead, #"\d|\b(one (minute|hour|day|week|month|year)|two|three|four|five|six|seven|eight|nine|ten|twelve|half|no|never|not)\b"#) { return false }
        return asked.isEmpty || asked.contains { word in said.contains { $0 == word || ($0.count > 3 && word.hasPrefix($0)) || (word.count > 3 && $0.hasPrefix(word)) } }
    }

    /// False when `claim` holds a figure and `request` asks about something with a number of its
    /// own (Model 3) that neither the passage nor the title names: a range over every model.
    public static func isAbout(_ request: String, claim: String, passage: String, title: String) -> Bool {
        // "Model 3" is a name; "5 facts" and "3 days" are amounts.
        let bare = request.replacingOccurrences(of: #"\b\d+[ -]\p{L}+s\b"#, with: "", options: .regularExpression)
        let asked = Set(figures(bare).filter { Int($0) != nil })
        return asked.isEmpty || figures(claim).isEmpty || asked.isSubset(of: figures(passage + " " + title))
    }

    /// The sentence of `passage` closest to `claim`, to stand in for a claim that was refused.
    /// One about nothing in particular ("It also has...") only stands under the name of a thing.
    public static func ownWords(for claim: String, name: String?, in passage: String) -> String? {
        let need = words(claim), nameWords = name.map(words) ?? []
        let best = sentences(passage.replacingOccurrences(of: "\n", with: " \n")).flatMap { $0.components(separatedBy: "\n") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { line in
                // "Another Thing : what it is" speaks of the other thing.
                if let name, let label = line.range(of: #"^[^.:]{3,90} ?: "#, options: .regularExpression), range(of: name, in: String(line[label])) == nil { return false }
                return (40...200).contains(line.count) && line.hasSuffix(".") && !line.hasSuffix("..") && prices(line).isEmpty && !isSpoken(line)
                    && words(line).subtracting(nameWords).count >= 5
                    && !matches(line, #"\b(below|above|click|we may|the following)\b|^(the )?(bottom line|verdict|pros|cons)\b"#)
                    && !matches(line, #"^(if|whether|when it comes|it would be|let[’']s)\b"#)
                    && (name != nil || !matches(line, #"^(this|these|he|she|but|and|that|however|still|also)\b|\b(it|its|they|their)\b"#))
            }
            .max { words($0).intersection(need).count < words($1).intersection(need).count }
        guard let best, words(best).intersection(need).count >= (name == nil ? 4 : 2) else { return nil }
        let label = name.map { "^" + NSRegularExpression.escapedPattern(for: $0) + ": " } ?? "^$"
        return best.replacingOccurrences(of: #"\s+(?=[.,])"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: label, with: "", options: [.regularExpression, .caseInsensitive])
    }

    /// The one sentence of `passage` that says most of `claim`, to show as a quote.
    public static func quote(for claim: String, in passage: String) -> String {
        let need = words(claim), figures = figures(claim)
        let best = passage.components(separatedBy: "\n").filter { (30...320).contains($0.count) }.max { a, b in
            func score(_ line: String) -> Int { words(line).intersection(need).count + 2 * self.figures(line).intersection(figures).count }
            return score(a) < score(b)
        }
        guard let best, words(best).intersection(need).count * 2 >= need.count else { return "" }
        return best.trimmingCharacters(in: CharacterSet(charactersIn: "\"“” "))
    }

    // MARK: - Prices and Awards

    static func prices(_ text: String) -> [String] {
        ranges(#"[$€£]\s?\d[\d,]*(?:\.\d\d)?"#, in: text).map { String(text[$0]).replacingOccurrences(of: ".00", with: "") }
    }

    /// The price under the thing's own heading: the lower one of a was and now pair, and nothing
    /// for a range or a saving.
    public static func price(of name: String, others: [String] = [], about request: String = "", in lines: LookupLines) -> String? {
        let about = words(request)
        func value(_ price: String) -> Double { Double(price.filter { $0.isNumber || $0 == "." }) ?? 0 }
        for index in lines.sentences.indices where isHeading(lines.sentences[index], for: name, about: about) {
            // "YOYO3 with Newborn Pack, $648" is the price of both.
            if matches(lines.sentences[index], NSRegularExpression.escapedPattern(for: name) + " with ") { continue }
            let near = Array(lines.sentences[index..<min(index + priceWithin, lines.sentences.count)])
            for (step, line) in near.enumerated() {
                // The next thing on a list opens with its own award: "Best Basic:", "Easiest to Use:".
                if step > 0, matches(line, #"^(the )?best\b|^runner|^jump to|sold out|unavailable|out of stock|^[^$€£:]{3,45}:$"#), !matches(line, "price|cost|buy") { break }
                if step > 0, others.contains(where: { isHeading(line, for: $0, about: about) }) { break }
                let found = prices(line)
                guard var price = found.first else { continue }
                if step > 0, line.count > longestHeading { break }
                if matches(line, #"save|off\b|under|over|up to|around|about|month|[$€£]\s?\d[\d,.]*\s*(-|–|—|to)+\s*[$€£]?\d"#) { break }
                if found.count > 1, value(found[1]) < value(price), matches(line, #"[$€£][\d,.]+\s+[$€£][\d,.]+"#) { price = found[1] }
                if found.count == 1, tokens(line).count == 1, step + 1 < near.count, let next = prices(near[step + 1]).first,
                   near[step + 1].hasPrefix(next), value(next) < value(price) { price = next }
                return price
            }
        }
        return nil
    }

    /// What the page calls the thing in or just above its heading ("Best budget"), and whether
    /// that is its top award. A runner-up is neither.
    public static func award(of name: String, about request: String = "", in lines: LookupLines) -> (label: String, isTop: Bool)? {
        let about = words(request)
        var found: (label: String, isTop: Bool)?
        for index in lines.sentences.indices where isHeading(lines.sentences[index], for: name, about: about) {
            let above = index > 0 && lines.sentences[index - 1].count < 60 ? lines.sentences[index - 1] : ""
            let both = above + "\n" + lines.sentences[index]
            if matches(both, "runner") { continue }
            if matches(both, #"best [^.\n]{0,40}overall|top pick\b|best overall|our pick\b"#) { return ("", true) }
            let label = [lines.sentences[index].components(separatedBy: ":").first ?? "", above].first {
                $0.count <= 45 && matches($0, #"^\s*best [\p{L}][\p{L}\d ,'’&-]*:?\s*$"#) && rest(of: $0, without: name) == nil
            }
            if found == nil, let label { found = (calm(label.trimmingCharacters(in: CharacterSet(charactersIn: ": "))), false) }
        }
        return found
    }

    // MARK: - Pictures

    /// The page's picture of one of `names`: its description names it, or it is the first one
    /// under its heading. `loose` takes a name without its first word.
    public static func picture(of names: [String], about request: String = "", in pictures: [LookupPicture], loose: Bool) -> URL? {
        let about = words(request)
        for name in names {
            if let found = pictures.first(where: { rest(of: $0.alt, without: name, bare: loose) != nil && !isSibling($0.alt, of: name, about: about) }) { return found.url }
            if let found = pictures.first(where: { isHeading($0.heading, for: name, about: about) }) { return found.url }
        }
        return nil
    }

    // MARK: - Tables

    private static let leastRows = 4
    private static let empty: Set<String> = ["", "na", "n/a", "tbd", "-", "–", "—"]

    /// The rows in which one page's table sets `first` and `second` apart, from the table with
    /// the most of them. `source` is the page's number.
    public static func comparison(in tables: [[[String]]], first: String, second: String, source: Int) -> LookupComparison? {
        var best: LookupComparison?
        for table in tables {
            for (index, head) in table.prefix(3).enumerated() where head.count >= 3 {
                func column(_ name: String) -> Int? {
                    // The Fenix 8 Pro's column does not speak for the Fenix 8.
                    (1..<head.count).filter { rest(of: head[$0], without: name, bare: true).map { variants.isDisjoint(with: $0) } ?? false }
                        .min { rest(of: head[$0], without: name, bare: true)!.count < rest(of: head[$1], without: name, bare: true)!.count }
                }
                guard rest(of: head[0], without: first, bare: true) == nil, let a = column(first), let b = column(second), a != b else { continue }
                var seen = Set<String>()
                let rows = table[(index + 1)...].compactMap { row -> LookupComparison.Row? in
                    guard row.count == head.count, (2...42).contains(row[0].count), row[a].count <= 70, row[b].count <= 70,
                          row[a].lowercased() != row[b].lowercased(), !empty.contains(row[a].lowercased()), !empty.contains(row[b].lowercased()),
                          seen.insert(row[0].lowercased()).inserted else { return nil }
                    return LookupComparison.Row(label: calm(row[0]), first: row[a], second: row[b])
                }
                if rows.count >= leastRows, rows.count > best?.rows.count ?? 0 {
                    best = LookupComparison(source: source, first: side(head[a], first), second: side(head[b], second), rows: rows)
                }
            }
        }
        return best
    }

    private static func side(_ heading: String, _ name: String) -> LookupComparison.Side {
        let heading = heading.replacingOccurrences(of: #"(?i)\s+(specifications|specs)$"#, with: "", options: .regularExpression)
        for wanted in [name, name.split(separator: " ").dropFirst().joined(separator: " ")] where !wanted.isEmpty {
            if let range = range(of: wanted, in: heading) {
                return LookupComparison.Side(name: String(heading[range]), heading: heading)
            }
        }
        return LookupComparison.Side(name: heading, heading: heading)
    }

    /// A row's label out of capitals; short words are often initials and keep them.
    private static func calm(_ label: String) -> String {
        guard label.count > 4, label == label.uppercased() else { return label }
        let words = label.split(separator: " ").map { word in
            word.split(separator: "/", omittingEmptySubsequences: false).map { $0.count > 3 || ["FOR", "AND", "THE", "OF", "IN", "TO", "ON", "WITH"].contains($0) ? $0.lowercased() : String($0) }.joined(separator: "/")
        }
        let line = words.joined(separator: " ")
        return line.prefix(1).uppercased() + line.dropFirst()
    }

    // MARK: - Plans

    private static let leastDay = 400
    private static let longestDay = 4000
    private static let mostDays = 14
    private static let partsOfDay = #"^(morning|afternoon|evening|night|breakfast|lunch|dinner)\b"#

    /// The page's text for each of `count` days, nil unless every day has a part of its own. A
    /// heading names exactly one day: a line naming several is a summary.
    public static func days(_ count: Int, in text: String) -> [String]? {
        guard (1...mostDays).contains(count) else { return nil }
        let lines = text.components(separatedBy: "\n")
        let named = lines.map { line -> Set<String> in
            guard line.count < 120, line.range(of: "day ", options: .caseInsensitive) != nil else { return [] }
            return Set(ranges(#"(?i)\bday \d+"#, in: line).map { String(line[$0].dropFirst(4)) })
        }
        let ends = lines.map(endsPlan)
        var out: [String] = []
        for day in 1...count {
            // A plan names a day a few times; a page doing so thousands of times is no plan.
            let parts = lines.indices.filter { named[$0] == ["\(day)"] }.prefix(mostHeads).map { head -> String in
                if let next = lines.indices[(head + 1)...].first(where: { !named[$0].isEmpty && !named[$0].contains("\(day)") }) {
                    return lines[head..<next].joined(separator: "\n")
                }
                // The last day runs to where the page goes on to something else.
                var end = head, size = 0
                while end < min(lines.count, head + 60), size <= leastDay || !ends[end] { (size, end) = (size + lines[end].count, end + 1) }
                return lines[head..<end].joined(separator: "\n")
            }
            guard let part = parts.max(by: { $0.count < $1.count }), part.count > leastDay else { return nil }
            out.append(String(part.prefix(longestDay)))
        }
        return out
    }

    /// What a day's heading calls it, "" when it only numbers the day or names a part of it.
    public static func dayTitle(_ part: String) -> String {
        let line = part.components(separatedBy: "\n").first ?? ""
        guard let day = line.range(of: #"(?i)\bday \d+"#, options: .regularExpression) else { return "" }
        let title = line[day.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " :–—-|.,"))
        return title.count < 3 || title.count > 80 || matches(title, #"^(morning|afternoon|evening|at a glance|itinerary|in\b.*)"#) ? "" : title.prefix(1).uppercased() + title.dropFirst()
    }

    /// A title for a day whose heading has none: the model's when its words are the day's own,
    /// else its first and last stops.
    public static func dayTitle(_ written: String, stops: [String], in lines: LookupLines) -> String {
        if !matches(written, #"\bday\b|\d"#), written.count <= 50, isDrawn(written, from: lines.sentences.joined(separator: " ")) { return written }
        let stops = stops.filter { !matches($0, partsOfDay) }
        guard let first = stops.first, let last = stops.last, first != last, first.count + last.count < 60 else { return stops.first ?? "" }
        return "\(first) to \(last)"
    }

    /// The plan page's title up to its first break, when that names the days: "3 Days in Lisbon".
    public static func planTitle(_ title: String, days: Int) -> String? {
        guard let part = title.components(separatedBy: CharacterSet(charactersIn: ":|–—(")).first?.components(separatedBy: " - ").first?
            .trimmingCharacters(in: .whitespaces), part.count <= 60, matches(part, #"(?<![\d–-])\b\#(days)[ -]days?\b"#) else { return nil }
        return part
    }

    /// The short lines of a day's text: its stops as the page lists them.
    /// A heading of what a page goes on to after its plan: "Cost of a 5-Day Trip".
    private static func endsPlan(_ line: String) -> Bool {
        line.count < 90 && !line.hasSuffix(".")
            && matches(line, #"^(\p{L}+ )?(tips|costs?|budget|faqs?|frequently asked|final thoughts|conclusion|where to stay|how to get|getting (to|around)|best time|what to pack|related|read (more|next)|more (time|days)|how (much|many)|is \d+ days)\b"#)
    }

    public static func headings(in part: String) -> [String] {
        let lines = LookupLines(part)
        return lines.sentences.indices.dropFirst().compactMap { index in
            // Some lists open their headings with a tick or a pin.
            let line = String(lines.sentences[index].drop { !$0.isLetter && !$0.isNumber })
            return lines.isHeading(index) && line.count < 50 && !line.hasSuffix(".") && line.first?.isUppercase == true
                && !matches(line, #"\bday \d|^(morning|afternoon|evening|lunch|dinner|breakfast)\b|:$"#) ? line : nil
        }
    }

    /// The clock time the plan gives `name`, from a sentence that names it. A duration is no time.
    public static func time(_ time: String, of name: String, in lines: LookupLines) -> String {
        guard let clock = time.range(of: #"(?i)\b([01]?\d|2[0-3])([:.][0-5]\d)?\s*([ap]\.?m\b\.?)?"#, options: .regularExpression),
              matches(String(time[clock]), #"[:.]\d\d|[ap]\.?m"#),
              lines.sentences.contains(where: { $0.lowercased().contains(time.lowercased()) && rest(of: $0, without: name, bare: true) != nil })
        else { return "" }
        var time = String(time[clock])
        // "9:00 AM: Walk to the Castle" gives way to "9:30 AM: Castle".
        let heads = lines.sentences.compactMap { line -> (clock: String, extra: Int)? in
            guard let at = line.range(of: #"(?i)^\s*\d{1,2}([:.]\d\d)?\s*[ap]\.?m\b\.?"#, options: .regularExpression),
                  let extra = rest(of: String(line[at.upperBound...]), without: name, bare: true) else { return nil }
            return (String(line[at]), extra.filter { !$0.contains(where: \.isNumber) && $0 != "am" && $0 != "pm" }.count)
        }
        if let head = heads.min(by: { $0.extra < $1.extra }) { time = head.clock }
        let digits = time.filter { $0.isNumber || $0 == ":" }
        return digits + (time.lowercased().first { $0 == "a" || $0 == "p" }.map { " \($0.uppercased())M" } ?? "")
    }

    // MARK: - Layout

    /// How to lay out an answer to `request`, and the two things or the number of days it names.
    public static func layout(for request: String, kind: LookupKind) -> (layout: LookupLayout, pair: (String, String)?, days: Int) {
        let low = request.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if matches(low, #"^compare | vs\.? | versus "#) {
            let bare = low.hasPrefix("compare ") ? String(low.dropFirst(8)) : low
            for word in [" vs. ", " vs ", " versus ", " and ", " or ", " with ", " to "] {
                let sides = bare.components(separatedBy: word).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " ?.")) }
                if sides.count == 2, !sides[0].isEmpty, !sides[1].isEmpty { return (.comparison, (sides[0], sides[1]), 0) }
            }
        }
        if let days = ranges(#"\b\d+[ -]days?\b"#, in: low).first, let count = Int(low[days].prefix { $0.isNumber }), (1...mostDays).contains(count) {
            return (.days, nil, count)
        }
        return (kind == .explain ? .quick : .picks, nil, 0)
    }

    /// The pages to use for picks and comparisons: one more than a year older than the newest is
    /// left out, unless that leaves fewer than two. A page without a date stays.
    public static func current(_ dates: [String?]) -> [Int] {
        guard let newest = dates.compactMap({ $0 }).max(), let year = Int(newest.prefix(4)) else { return Array(dates.indices) }
        let limit = "\(year - 1)" + newest.dropFirst(4)
        let kept = dates.indices.filter { dates[$0].map { $0 >= limit } ?? true }
        return kept.count >= 2 ? kept : Array(dates.indices)
    }
}
