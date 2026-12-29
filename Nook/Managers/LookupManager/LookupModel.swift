// Licensed under GPL-3.0. See LICENSE.
//
//  LookupModel.swift
//  Nook
//
//  What Look It Up asks of a language model, whichever one answers. NookWeb is imported only
//  when it exists, so `scripts/tests/LookupPipelineCheck.swift` and the scored eval compile
//  this file beside the package's sources.
//

import Foundation
import os
#if canImport(NookWeb)
import NookWeb
#endif

/// How much a model is given: characters of each page, and how many pages.
struct LookupBudget: Sendable {
    let pageCharacters: Int
    let pages: Int
    /// Characters of page text one call takes in all. Zero: the answer is written from notes.
    var answerCharacters = 0
}

enum LookupModelError: Error {
    case unavailable
    case badReply

    /// Matched by case name: macOS 27 throws `LanguageModelError`, macOS 26 `GenerationError`.
    static func isRefusal(_ error: Error) -> Bool {
        ["refusal", "guardrailViolation"].contains(Mirror(reflecting: error).children.first?.label ?? "")
    }

    /// An error's type and case, which is all a FoundationModels error says for itself.
    static func describe(_ error: Error) -> String {
        let label = Mirror(reflecting: error).children.first?.label
        return String(reflecting: type(of: error)) + (label.map { "." + $0 } ?? "")
    }
}

enum LookupStream {
    /// The last value `stream` reported before it ended, failed, or reported nothing new for
    /// `stall`. A stop and a `fatal` error are thrown; any other failure is returned beside the value.
    static func last<T: Equatable & Sendable>(
        stall: Duration, fatal: @escaping @Sendable (Error) -> Bool = { _ in false },
        _ stream: @escaping @Sendable (@escaping @Sendable (T) -> Void) async throws -> Void
    ) async throws -> (value: T?, failure: Error?, wentQuiet: Bool) {
        let state = OSAllocatedUnfairLock(initialState: (value: T?.none, at: ContinuousClock.Instant?.none, failure: (any Error)?.none))
        let wentQuiet = try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                do {
                    try await stream { value in
                        state.withLock { if $0.value != value { $0.value = value; $0.at = .now } }
                    }
                } catch where !(error is CancellationError) && !fatal(error) {
                    state.withLock { $0.failure = error }
                }
                return false
            }
            // The clock starts at the first value: until then the model is reading the prompt.
            group.addTask {
                while true {
                    try await Task.sleep(for: stall / 2)
                    if let at = state.withLock({ $0.at }), ContinuousClock.now - at > stall { return true }
                }
            }
            let quiet = try await group.next() ?? false
            group.cancelAll()
            return quiet
        }
        try Task.checkCancellation()
        return state.withLock { ($0.value, $0.failure, wentQuiet) }
    }
}

/// One piece of a page a model writes from notes. Code checks every sentence of it afterwards.
enum LookupPart: Sendable {
    /// The direct answer in a sentence, with a title.
    case lead
    /// More facts, in `points`.
    case facts
    /// The one thing the notes name as best, in `options`, with a title.
    case top
    /// Things to pick from, in `options`.
    case picks
    /// One day of a plan: its stops in `options`, their times in `times`, its title.
    case day(stops: Int)
    /// A sentence about each of two things, in `points`.
    case sides
    /// The rows worth showing, in `labels`, out of the ones given.
    case rows([String])
}

/// What a model wrote for one part. Nothing in it is checked yet.
struct LookupDraft: Decodable, Sendable {
    var title = ""
    var points: [LookupPoint] = []
    var options: [LookupOption] = []
    var times: [String] = []
    var labels: [String] = []

    init(title: String = "", points: [LookupPoint] = [], options: [LookupOption] = [], times: [String] = [], labels: [String] = []) {
        self.title = title
        self.points = points
        self.options = options
        self.times = times
        self.labels = labels
    }

    private enum CodingKeys: String, CodingKey { case title, points, options, times, labels }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        title = (try? values.decode(String.self, forKey: .title)) ?? ""
        points = (try? values.decode([LookupPoint].self, forKey: .points)) ?? []
        options = (try? values.decode([LookupOption].self, forKey: .options)) ?? []
        times = (try? values.decode([String].self, forKey: .times)) ?? []
        labels = (try? values.decode([String].self, forKey: .labels)) ?? []
    }
}

protocol LookupModel: Sendable {
    var budget: LookupBudget { get }

    /// The searches to run and the kind of request.
    func plan(for request: String) async throws -> LookupPlan

    /// What one page states that bears on the request, as short bullet lines, or NONE.
    func notes(on text: String, title: String, request: String, search: String) async throws -> String

    /// The page's answer, written from numbered notes only. `smaller` asks for a shape that fits
    /// when the full one was cut off.
    func answer(request: String, kind: LookupKind, notes: [String], smaller: Bool) async throws -> LookupAnswer

    /// One part of the page, written from the numbered notes in `prompt`.
    func write(_ part: LookupPart, _ prompt: String) async throws -> LookupDraft

    /// Whether `passage`, a page's own words, says everything `claim` does.
    func supports(_ claim: String, passage: String) async throws -> Bool

    /// The party size, day and time a booking request names.
    func booking(in request: String, today: Date) async throws -> BookingDetails

    /// One line saying what a place is, from its own page.
    func about(_ text: String, title: String) async throws -> String
}
