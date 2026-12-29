// Licensed under GPL-3.0. See LICENSE.
//
//  LookupModels.swift
//  NookWeb
//
//  The values Look It Up passes between its stages and saves beside the page it writes.
//  Foundation only, so the checks can compile it.
//

import Foundation

// MARK: - Plan and Search

public enum LookupKind: String, Codable, Equatable, Sendable {
    /// Wants to understand something.
    case explain
    /// Wants things to pick from.
    case choose
    /// Wants something done on a site.
    case act
}

public struct LookupPlan: Codable, Equatable, Sendable {
    public var searches: [String]
    public var kind: LookupKind

    public init(searches: [String], kind: LookupKind) {
        self.searches = searches
        self.kind = kind
    }
}

/// One row of a results page.
public struct LookupHit: Codable, Equatable, Sendable {
    public let url: URL
    public let title: String
    public let snippet: String

    public init(url: URL, title: String, snippet: String) {
        self.url = url
        self.title = title
        self.snippet = snippet
    }
}

/// What a booking request asked for. `date` is `yyyy-MM-dd`, `time` is `HH:mm`.
public struct BookingDetails: Codable, Equatable, Sendable {
    public var people: Int?
    public var date: String?
    public var time: String?

    public init(people: Int? = nil, date: String? = nil, time: String? = nil) {
        self.people = people
        self.date = date
        self.time = time
    }
}

// MARK: - Pages Read

/// One page Look It Up found, and what it got from it. File names are relative to the lookup's folder.
public struct LookupSource: Codable, Equatable, Sendable {
    public var hit: LookupHit
    /// Index of the search that found it.
    public var search: Int
    public var title: String
    public var text: String
    /// False when neither the fetch nor a reader page gave any text; `text` is then the snippet.
    public var wasRead: Bool
    public var usedReaderPage: Bool
    public var imageFile: String?
    public var iconFile: String?
    public var notes: String
    // Booking pages only.
    public var name: String
    public var about: String
    public var prefilledURL: URL?
    public var times: [String]
    public var shotFile: String?
    /// The site's own name and the page's newest date, `yyyy-MM-dd`. Nil in records from before 1.9.
    public var site: String?
    public var date: String?

    public init(hit: LookupHit, search: Int, title: String = "", text: String = "", wasRead: Bool = false, usedReaderPage: Bool = false,
                imageFile: String? = nil, iconFile: String? = nil, notes: String = "", name: String = "", about: String = "",
                prefilledURL: URL? = nil, times: [String] = [], shotFile: String? = nil) {
        self.hit = hit
        self.search = search
        self.title = title
        self.text = text
        self.wasRead = wasRead
        self.usedReaderPage = usedReaderPage
        self.imageFile = imageFile
        self.iconFile = iconFile
        self.notes = notes
        self.name = name
        self.about = about
        self.prefilledURL = prefilledURL
        self.times = times
        self.shotFile = shotFile
    }
}

// MARK: - The Answer

/// How a page is laid out. Nil in records from before 1.9.
public enum LookupLayout: String, Codable, Equatable, Sendable {
    case quick, comparison, days, picks
}

/// One labelled fact. `source` is the 1-based number of the page it came from.
public struct LookupPoint: Codable, Equatable, Sendable {
    public var label: String
    public var sentence: String
    public var source: Int
    /// The one figure in the sentence worth showing large, copied from it.
    public var figure: String
    /// The page's own words behind it.
    public var quote: String

    public init(label: String = "", sentence: String, source: Int, figure: String = "", quote: String = "") {
        self.label = label
        self.sentence = sentence
        self.source = source
        self.figure = figure
        self.quote = quote
    }
}

public struct LookupSection: Codable, Equatable, Sendable {
    public var heading: String
    public var points: [LookupPoint]

    public init(heading: String, points: [LookupPoint]) {
        self.heading = heading
        self.points = points
    }
}

/// One thing the person could pick.
public struct LookupOption: Codable, Equatable, Sendable {
    public var name: String
    public var detail: String
    public var source: Int
    /// Read by code from under the thing's own heading.
    public var price: String
    /// What a page calls it, such as "Best budget", and that page's number.
    public var award: String
    public var awardSource: Int
    /// The pages that call it the best overall.
    public var tops: [Int]
    public var quote: String
    public var imageFile: String

    public init(name: String, detail: String, source: Int, price: String = "", award: String = "", awardSource: Int = 0,
                tops: [Int] = [], quote: String = "", imageFile: String = "") {
        self.name = name
        self.detail = detail
        self.source = source
        self.price = price
        self.award = award
        self.awardSource = awardSource
        self.tops = tops
        self.quote = quote
        self.imageFile = imageFile
    }
}

/// Two things side by side, every value copied from one page's own table.
public struct LookupComparison: Codable, Equatable, Sendable {
    public struct Side: Codable, Equatable, Sendable {
        /// The part of the table's heading the person asked for, and the heading whole.
        public var name: String
        public var heading: String
        public var detail = ""
        public var imageFile = ""

        public init(name: String, heading: String) {
            self.name = name
            self.heading = heading
        }
    }

    public struct Row: Codable, Equatable, Sendable {
        public var label: String
        public var first: String
        public var second: String

        public init(label: String, first: String, second: String) {
            self.label = label
            self.first = first
            self.second = second
        }
    }

    public var source: Int
    public var first: Side
    public var second: Side
    public var rows: [Row]

    public init(source: Int, first: Side, second: Side, rows: [Row]) {
        self.source = source
        self.first = first
        self.second = second
        self.rows = rows
    }
}

/// One day of a plan, from one page.
public struct LookupDay: Codable, Equatable, Sendable {
    public struct Stop: Codable, Equatable, Sendable {
        public var time: String
        public var name: String
        public var detail: String

        public init(time: String = "", name: String, detail: String = "") {
            self.time = time
            self.name = name
            self.detail = detail
        }
    }

    public var number: Int
    public var title: String
    public var stops: [Stop]
    public var imageFile = ""

    public init(number: Int, title: String = "", stops: [Stop] = []) {
        self.number = number
        self.title = title
        self.stops = stops
    }
}

/// What the page says. A quick answer fills `lead` and `points`, picks fill `options`. Records
/// from before 1.9 have no layout and use `points` with `sections`, or `intro` with `options`.
public struct LookupAnswer: Codable, Equatable, Sendable {
    public var title: String
    public var points: [LookupPoint]
    public var sections: [LookupSection]
    public var intro: String
    public var options: [LookupOption]
    public var layout: LookupLayout?
    public var lead: LookupPoint?
    public var comparison: LookupComparison?
    public var days: [LookupDay]
    /// The page a plan of days came from.
    public var planSource: Int

    public init(title: String, points: [LookupPoint] = [], sections: [LookupSection] = [], intro: String = "", options: [LookupOption] = [],
                layout: LookupLayout? = nil, lead: LookupPoint? = nil, comparison: LookupComparison? = nil, days: [LookupDay] = [], planSource: Int = 0) {
        self.title = title
        self.points = points
        self.sections = sections
        self.intro = intro
        self.options = options
        self.layout = layout
        self.lead = lead
        self.comparison = comparison
        self.days = days
        self.planSource = planSource
    }

    public var isEmpty: Bool {
        points.isEmpty && sections.isEmpty && options.isEmpty && lead == nil && (comparison?.rows.isEmpty ?? true) && days.allSatisfy(\.stops.isEmpty)
    }
}

// MARK: - The Record

public enum LookupOutcome: String, Codable, Equatable, Sendable {
    case running, done, stopped, nothingFound, failed
}

/// Everything about one lookup, saved as `record.json` beside its `page.html`.
public struct LookupRecord: Codable, Equatable, Sendable {
    public var id: UUID
    public var request: String
    /// The same text as an ordinary search in the person's search engine.
    public var searchURL: URL?
    public var startedAt: Date
    public var plan: LookupPlan?
    public var booking: BookingDetails?
    public var sources: [LookupSource]
    public var answer: LookupAnswer?
    public var outcome: LookupOutcome
    public var seconds: Double

    public init(id: UUID = UUID(), request: String, searchURL: URL? = nil, startedAt: Date = Date(), plan: LookupPlan? = nil,
                booking: BookingDetails? = nil, sources: [LookupSource] = [], answer: LookupAnswer? = nil,
                outcome: LookupOutcome = .running, seconds: Double = 0) {
        self.id = id
        self.request = request
        self.searchURL = searchURL
        self.startedAt = startedAt
        self.plan = plan
        self.booking = booking
        self.sources = sources
        self.answer = answer
        self.outcome = outcome
        self.seconds = seconds
    }
}

// MARK: - Forgiving Decoders

// A connected model writes these as JSON and gets details wrong: a list left out, a number sent
// as text, a kind in capitals. Decoding takes what is there.

private extension KeyedDecodingContainer {
    func text(_ key: Key) -> String { (try? decodeIfPresent(String.self, forKey: key)) ?? "" }

    func number(_ key: Key) -> Int {
        if let value = try? decodeIfPresent(Int.self, forKey: key) { return value }
        return (try? decodeIfPresent(String.self, forKey: key)).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } ?? 0
    }

    func list<T: Decodable>(_ key: Key) -> [T] { (try? decodeIfPresent([T].self, forKey: key)) ?? [] }
}

extension LookupPlan {
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        searches = values.list(.searches)
        kind = LookupKind(rawValue: values.text(.kind).trimmingCharacters(in: .whitespaces).lowercased()) ?? .explain
    }
}

extension LookupPoint {
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        label = values.text(.label)
        sentence = values.text(.sentence)
        source = values.number(.source)
        figure = values.text(.figure)
        quote = values.text(.quote)
    }
}

extension LookupSection {
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        heading = values.text(.heading)
        points = values.list(.points)
    }
}

extension LookupOption {
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = values.text(.name)
        detail = values.text(.detail)
        source = values.number(.source)
        price = values.text(.price)
        award = values.text(.award)
        awardSource = values.number(.awardSource)
        tops = values.list(.tops)
        quote = values.text(.quote)
        imageFile = values.text(.imageFile)
    }
}

extension LookupAnswer {
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        title = values.text(.title)
        points = values.list(.points)
        sections = values.list(.sections)
        intro = values.text(.intro)
        options = values.list(.options)
        layout = LookupLayout(rawValue: values.text(.layout))
        lead = try? values.decodeIfPresent(LookupPoint.self, forKey: .lead)
        comparison = try? values.decodeIfPresent(LookupComparison.self, forKey: .comparison)
        days = values.list(.days)
        planSource = values.number(.planSource)
    }
}
