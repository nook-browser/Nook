// Licensed under GPL-3.0. See LICENSE.
//
//  LookupWriter.swift
//  Nook
//
//  Writes a lookup's page a part at a time. The model writes from the pages, code finds the
//  passage behind each sentence, and a second short call says whether the passage says it. Only
//  what passes is reported. Prices, awards and comparison values are never the model's: code
//  copies them from the page.
//

import Foundation
#if canImport(NookWeb)
import NookWeb
#endif

/// One page as the writer uses it. `number` is its place in the lookup's list, from 1.
struct LookupPage: Sendable {
    let number: Int
    let title: String
    let host: String
    let content: LookupPageContent
    let lines: LookupLines

    init(_ source: LookupWriter.Source) {
        number = source.number
        title = source.title
        host = source.host
        content = source.content
        lines = LookupLines(source.content.text)
    }
}

struct LookupWriter: Sendable {
    /// A page as it was read, before its sentences are worked out.
    struct Source: Sendable {
        let number: Int
        let title: String
        let host: String
        let content: LookupPageContent
    }

    let request: String
    let kind: LookupKind
    let pages: [LookupPage]
    let model: LookupModel
    /// A network model checks several claims at once; the on-device model answers one at a time.
    let together: Bool
    var log: @Sendable (String) -> Void = { _ in }
    /// Told of the page so far, each time a checked part joins it.
    let report: @Sendable (LookupAnswer) async -> Void

    /// Characters of one page the two sides of a comparison are written from.
    private static let sidesCharacters = 8000
    /// A cited page's passage needs this much of the claim, another page's this much.
    private static let otherCoverage = 0.6

    private struct Checked: Sendable {
        var text: String
        var source: Int
        var quote: String
    }

    // MARK: - Layouts

    /// The whole page from the pages' own text, nil when nothing the model wrote stands.
    func write() async -> LookupAnswer? {
        let plan = LookupEvidence.layout(for: request, kind: kind)
        var answer: LookupAnswer?
        var fallback = plan.layout
        if let pair = plan.pair {
            answer = await comparison(pair)
            fallback = .quick
        } else if plan.layout == .days {
            answer = await days(plan.days)
            fallback = kind == .explain ? .quick : .picks
        }
        if answer == nil, model.budget.answerCharacters > 0, !Task.isCancelled {
            answer = fallback == .picks ? await picks() : await quick()
        }
        return answer.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The pages worth using for picks and comparisons.
    private var current: [LookupPage] { LookupEvidence.current(pages.map(\.content.date)).map { pages[$0] } }

    /// Every page, the one a card links to first: it speaks first on the thing's price.
    private func cited(_ number: Int) -> [LookupPage] { pages.filter { $0.number == number } + pages.filter { $0.number != number } }

    private func price(of pick: LookupOption, others: [String]) -> String? {
        let others = others.filter { !LookupEvidence.sameThing($0, pick.name, about: request) }
        return cited(pick.source).lazy.compactMap { LookupEvidence.price(of: pick.name, others: others, about: request, in: $0.lines) }.first
    }

    private func quick() async -> LookupAnswer? {
        var answer = LookupAnswer(title: headline, layout: .quick)
        let notes = notes(pages, characters: model.budget.answerCharacters)
        var turnedDown = ""
        for _ in 0..<2 where answer.lead == nil && !Task.isCancelled {
            guard let draft = await ask(.lead, "\(notes)\n\nRequest: \(request)\(turnedDown)\n\nAnswer the request directly."), let lead = draft.points.first else { break }
            guard let said = await check(lead.sentence, cited: lead.source, among: pages, stand: true), LookupEvidence.answers(request, said.text) else {
                turnedDown = "\n\nThis does not answer it, do not repeat:\n- \(lead.sentence)"
                continue
            }
            answer.lead = LookupPoint(sentence: said.text, source: said.source, figure: LookupEvidence.asksForFigure(request) ? LookupEvidence.mainFigure(of: said.text) : "", quote: said.quote)
            answer.title = title(draft.title, from: said.text + " " + said.quote)
            await report(answer)
        }
        if Task.isCancelled { return answer }
        let known = answer.lead.map { "\n\nAlready on the page, do not repeat:\n- \($0.sentence)" } ?? ""
        guard let draft = await ask(.facts, "\(notes)\n\nRequest: \(request)\(known)\n\nWrite six more facts.") else { return answer }
        await each(draft.points) { fact in
            await check(fact.sentence, cited: fact.source, among: pages)
        } done: { said in
            guard let said, !repeats(said.text, in: answer) else { return }
            answer.points.append(LookupPoint(sentence: said.text, source: said.source, figure: LookupEvidence.mainFigure(of: said.text), quote: said.quote))
            await report(answer)
        }
        return answer
    }

    private func picks() async -> LookupAnswer? {
        let pages = current
        var answer = LookupAnswer(title: headline, layout: .picks)
        let notes = notes(pages, characters: model.budget.answerCharacters)
        // Things the pages list whose sentence was turned down: they close the list, without one.
        var unsaid: [LookupOption] = [], rivals: [String] = []
        func add(_ option: LookupOption, _ said: Checked?) async {
            guard !answer.options.contains(where: { LookupEvidence.sameThing($0.name, option.name, about: request) }) else { return }
            guard let said else {
                let cited = pages.enumerated().filter { $0.offset + 1 == option.source }.map(\.element)
                if let page = (cited + pages).first(where: { LookupEvidence.lists(option.name, about: request, in: $0.lines) }) {
                    unsaid.append(LookupOption(name: option.name, detail: "", source: page.number))
                }
                return
            }
            await add(LookupOption(name: option.name, detail: said.text, source: said.source, quote: said.quote))
        }
        func add(_ option: LookupOption) async {
            var pick = option
            // The page the card links to speaks first on its price.
            pick.price = price(of: pick, others: rivals) ?? ""
            for page in cited(pick.source) {
                guard let award = LookupEvidence.award(of: pick.name, about: request, in: page.lines) else { continue }
                if award.isTop { pick.tops.append(page.number) }
                if pick.award.isEmpty, !award.label.isEmpty { (pick.award, pick.awardSource) = (award.label, page.number) }
            }
            // The one most pages name leads; the model's own choice leads a tie.
            if let first = answer.options.first, pick.tops.count > max(1, first.tops.count) {
                answer.options.insert(pick, at: 0)
            } else {
                answer.options.append(pick)
            }
            await report(answer)
        }
        if let draft = await ask(.top, "\(notes)\n\nRequest: \(request)\n\nName the best one."), let top = draft.options.first {
            answer.title = title(draft.title, from: "")
            await add(top, await check(top.detail, name: top.name, cited: top.source, among: pages, stand: true))
        }
        if Task.isCancelled { return answer }
        guard let draft = await ask(.picks, "\(notes)\n\nRequest: \(request)\n\nWrite the options.") else { return answer }
        let known = answer.options.map(\.name), names = draft.options.map(\.name)
        rivals = names
        // The first pick was priced before its neighbours on the page were known.
        for index in answer.options.indices {
            let pick = answer.options[index]
            answer.options[index].price = price(of: pick, others: rivals) ?? ""
        }
        let fresh = draft.options.filter { option in !known.contains { LookupEvidence.sameThing($0, option.name, about: request) } }
        await each(fresh) { option in
            (option, await check(option.detail, name: option.name, others: names.filter { $0 != option.name }, cited: option.source, among: pages, stand: true))
        } done: { option, said in
            await add(option, said)
        }
        for option in unsaid where !answer.options.contains(where: { LookupEvidence.sameThing($0.name, option.name, about: request) }) { await add(option) }
        return answer
    }

    /// One page's own table. The model only chooses rows and says who each side suits.
    private func comparison(_ pair: (String, String)) async -> LookupAnswer? {
        let found = current.compactMap { page in
            LookupEvidence.comparison(in: page.content.tables, first: pair.0, second: pair.1, source: page.number).map { (page, $0) }
        }
        guard let (page, whole) = found.max(by: { ($0.0.content.date ?? "", $0.1.rows.count) < ($1.0.content.date ?? "", $1.1.rows.count) }) else { return nil }
        var table = whole
        table.rows = []
        var answer = LookupAnswer(title: "\(table.first.name) or \(table.second.name)", layout: .comparison, comparison: table)
        let rows = whole.rows.map { "\($0.label): \($0.first) | \($0.second)" }.joined(separator: "\n")
        let labels = await ask(.rows(whole.rows.map(\.label)), """
            Request: \(request)

            Rows:
            \(rows)

            Choose the rows most people care about, such as price, size, battery, range or space.
            """)?.labels ?? []
        let chosen = whole.rows.filter { labels.contains($0.label) }
        table.rows = chosen.count >= 3 ? chosen : Array(whole.rows.prefix(6))
        answer.comparison = table
        await report(answer)
        if Task.isCancelled { return answer }
        let room = min(Self.sidesCharacters, max(model.budget.pageCharacters, model.budget.answerCharacters))
        if let draft = await ask(.sides, "\(notes([page], characters: room))\n\nRequest: \(request)\n\nThe first thing is \(pair.0), the second is \(pair.1)."), draft.points.count == 2 {
            await each(Array(zip([0, 1], draft.points))) { side, point in
                (side, await check(point.sentence, name: side == 0 ? pair.0 : pair.1, cited: 1, among: [page]))
            } done: { side, said in
                guard let said else { return }
                if side == 0 { answer.comparison?.first.detail = said.text } else { answer.comparison?.second.detail = said.text }
                await report(answer)
            }
        }
        return answer
    }

    /// One page's own plan, a call a day. A day the model turns down shows the page's headings.
    private func days(_ count: Int) async -> LookupAnswer? {
        let found = pages.compactMap { page in LookupEvidence.days(count, in: page.content.text).map { (page, $0) } }
        guard let (page, parts) = found.max(by: { a, b in
            func size(_ parts: [String]) -> Int { min(parts.map(\.count).min() ?? 0, 1500) }
            return (size(a.1), a.0.content.date ?? "") < (size(b.1), b.0.content.date ?? "")
        }) else { return nil }
        var answer = LookupAnswer(title: LookupEvidence.planTitle(page.title, days: count) ?? headline, layout: .days, planSource: page.number)
        answer.days = parts.enumerated().map { LookupDay(number: $0 + 1, title: LookupEvidence.dayTitle($1)) }
        if answer.days.contains(where: { !$0.title.isEmpty }) { await report(answer) }
        for (index, part) in parts.enumerated() where !Task.isCancelled {
            let lines = LookupLines(part)
            let draft = await ask(.day(stops: count > 3 ? 4 : 5), "The plan for day \(index + 1):\n<note 1>\n\(part)\n</note 1>\n\nRequest: \(request)\n\nLay out this day.")
            var stops: [LookupDay.Stop] = []
            for (at, var stop) in (draft?.options ?? []).enumerated() where !LookupEvidence.isAdvice(stop.name) && LookupEvidence.names(stop.name, in: lines) && !LookupEvidence.isClosed(stop.name, in: lines) && !stops.contains(where: { LookupEvidence.sameThing($0.name, stop.name) }) {
                let time = draft?.times.indices.contains(at) == true ? draft!.times[at] : ""
                stop.name = LookupEvidence.withoutPartOfDay(stop.name)
                let clock = LookupEvidence.time(time, of: stop.name, in: lines)
                // A time given to a whole morning is the first stop's.
                stops.append(.init(time: stops.contains { $0.time == clock } ? "" : clock, name: stop.name.prefix(1).uppercased() + stop.name.dropFirst(), detail: stop.detail))
            }
            let names = stops.map(\.name)
            var kept = stops
            await each(Array(stops.enumerated())) { at, stop in
                (at, await check(stop.detail, name: stop.name, others: names.filter { $0 != stop.name }, cited: 1, among: [page], only: lines))
            } done: { at, said in
                kept[at].detail = said?.text ?? ""
            }
            if kept.isEmpty { kept = LookupEvidence.headings(in: part).filter { !LookupEvidence.isAdvice($0) }.prefix(6).map { .init(name: $0) } }
            if answer.days[index].title.isEmpty {
                answer.days[index].title = LookupEvidence.dayTitle(draft?.title ?? "", stops: kept.map(\.name), in: lines)
            }
            answer.days[index].stops = kept
            await report(answer)
        }
        // A day the model would not write keeps its title: a plan that skips from 1 to 3 misleads.
        answer.days.removeAll { $0.stops.isEmpty && $0.title.isEmpty }
        return answer
    }

    /// An answer written another way, put through the same check: the notes path of a model
    /// without room for the pages.
    func checked(_ written: LookupAnswer) async -> LookupAnswer? {
        var answer = LookupAnswer(title: headline, layout: written.options.isEmpty ? .quick : .picks)
        await each(written.points + written.sections.flatMap(\.points)) { point in
            await check(point.sentence, cited: point.source, among: pages)
        } done: { said in
            guard let said, !repeats(said.text, in: answer) else { return }
            let point = LookupPoint(sentence: said.text, source: said.source, quote: said.quote)
            if answer.lead == nil { answer.lead = point } else { answer.points.append(point) }
            await report(answer)
        }
        let names = written.options.map(\.name)
        await each(written.options) { option in
            (option, await check(option.detail, name: option.name, others: names.filter { $0 != option.name }, cited: option.source, among: pages, stand: true))
        } done: { option, said in
            guard let said else { return }
            var pick = LookupOption(name: option.name, detail: said.text, source: said.source, quote: said.quote)
            pick.price = price(of: pick, others: names) ?? ""
            answer.options.append(pick)
            await report(answer)
        }
        answer.title = title(written.title, from: (answer.points + (answer.lead.map { [$0] } ?? [])).map(\.sentence).joined(separator: " "))
        return answer.isEmpty ? nil : answer
    }

    // MARK: - Checking

    /// `claim` with the page that says it, or nil. The cited page (its place in `among`, from 1)
    /// is looked at first. With `stand`, the page's own sentence takes a refused claim's place.
    private func check(_ claim: String, name: String? = nil, others: [String] = [], cited: Int, among pages: [LookupPage],
                       only: LookupLines? = nil, stand: Bool = false) async -> Checked? {
        guard !Task.isCancelled, !pages.isEmpty else { return nil }
        let claim = LookupEvidence.tidied(LookupText.straightQuotes(claim))
        guard !claim.isEmpty else { return nil }
        let full = name.map { claim.lowercased().contains($0.lowercased()) ? claim : "\($0): \(claim)" } ?? claim
        // Clamped before the subtraction: the number is the model's.
        let first = min(max(cited, 1), pages.count) - 1
        var page = pages[first]
        var passage = LookupEvidence.passage(for: full, name: name, others: others, about: request, in: only ?? page.lines)
        if only == nil, !passage.hasFigures || passage.coverage < 0.45 {
            for other in pages where other.number != pages[first].number {
                let found = LookupEvidence.passage(for: full, name: name, others: others, about: request, in: other.lines)
                if found.hasFigures, found.coverage > Self.otherCoverage { (passage, page) = (found, other); break }
            }
        }
        var refused = LookupEvidence.objection(to: claim, passage: passage, context: "\(page.title) \(name ?? "")", in: page.lines)
        if refused == nil, name == nil, !LookupEvidence.isAbout(request, claim: claim, passage: passage.text, title: page.title) { return nil }
        if refused == nil {
            do {
                if try await model.supports(full, passage: passage.text) {
                    return Checked(text: claim, source: page.number, quote: LookupEvidence.quote(for: full, in: passage.text))
                }
                refused = "judge"
            } catch {
                if error is CancellationError { return nil }
                // The model will not look at some subjects, health among them. There a claim stands
                // only when it is all but the page's own words.
                if LookupModelError.isRefusal(error), let own = LookupEvidence.sentence(behind: claim, in: passage.text) {
                    return Checked(text: own, source: page.number, quote: "")
                }
                log("check failed: \(LookupModelError.describe(error))")
                refused = "judge"
            }
        }
        log("turned down: \(refused ?? "")")
        guard stand, ["judge", "name", "voice", "cut off", "absolute", "year"].contains(refused), let own = LookupEvidence.ownWords(for: full, name: name, in: passage.text),
              name != nil || LookupEvidence.isAbout(request, claim: "1 " + own, passage: own, title: page.title) else { return nil }
        return Checked(text: own, source: page.number, quote: "")
    }

    private func repeats(_ sentence: String, in answer: LookupAnswer) -> Bool {
        ((answer.lead.map { [$0] } ?? []) + answer.points).contains { LookupEvidence.repeats(sentence, $0.sentence) }
    }

    // MARK: - Words

    /// The request as a heading.
    private var headline: String { LookupEvidence.headline(request) }

    /// The model's title when its words come from the request or from what was checked.
    private func title(_ written: String, from said: String) -> String {
        let title = LookupText.straightQuotes(written).trimmingCharacters(in: CharacterSet(charactersIn: " .\"\n"))
        return (2...70).contains(title.count) && LookupEvidence.isDrawn(title, from: "\(request) \(said)", figures: said) ? title : headline
    }

    /// Pages as numbered notes, cut to fit `characters` between them.
    private func notes(_ pages: [LookupPage], characters: Int) -> String {
        "Notes:\n" + zip(pages, LookupText.excerpts(pages.map(\.content.text), characters: characters)).enumerated().map { index, note in
            "<note \(index + 1)>\n\(note.0.title) (\(note.0.host))\n\(note.1)\n</note \(index + 1)>"
        }.joined(separator: "\n\n")
    }

    private func ask(_ part: LookupPart, _ prompt: String) async -> LookupDraft? {
        do {
            try Task.checkCancellation()
            return try await model.write(part, prompt)
        } catch {
            if !(error is CancellationError) { log("part failed: \(LookupModelError.describe(error))") }
            return nil
        }
    }

    /// `work` on each item, and `done` with each result in order: one at a time, or all at once
    /// for a model that takes calls together.
    private func each<Item: Sendable, Result: Sendable>(_ items: [Item], _ work: @escaping @Sendable (Item) async -> Result, done: (Result) async -> Void) async {
        guard together else {
            for item in items where !Task.isCancelled { await done(await work(item)) }
            return
        }
        let results = await withTaskGroup(of: (Int, Result).self) { group in
            for (index, item) in items.enumerated() { group.addTask { (index, await work(item)) } }
            var results: [(Int, Result)] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
        for result in results { await done(result) }
    }
}
