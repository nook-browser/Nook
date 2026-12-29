// Licensed under GPL-3.0. See LICENSE.
//
//  ContentRuleChunks.swift
//  Nook
//
//  Splits the converted rules into the pieces WebKit compiles. Each piece ends at a rule picked
//  by its own content and is named by what it holds, so an edit to one filter list changes the
//  piece around the edit and the rest are found already compiled.
//
//  WebKit lets an exception (`@@`) cancel only blocks before it in the same piece, so every piece
//  ends with the exceptions that can match what its blocks match.
//

import CryptoKit
import Foundation

struct ContentRuleChunk: Sendable, Equatable {
    /// Same rules, same name, on every launch.
    let id: String
    let json: String
}

enum ContentRuleChunks {
    /// `json` is the array the converter returns. `sizes` counts rules before the exceptions.
    static func split(_ json: String, sizes: ClosedRange<Int> = 20_000...30_000) -> [ContentRuleChunk] {
        let bytes = Array(json.utf8)
        let rules = rules(in: bytes)
        let exceptions = rules.filter { $0.kind == .exception }
        // Blocks that name no site can match anywhere, so theirs is the piece with every exception.
        return pieces(of: rules.filter { $0.kind == .hide }, sizes: sizes).map { chunk($0, of: bytes) }
            + pieces(of: rules.filter { $0.kind == .block && $0.sites.isEmpty }, sizes: sizes).map {
                chunk($0 + exceptions, of: bytes)
            }
            + pieces(of: rules.filter { $0.kind == .block && !$0.sites.isEmpty }, sizes: sizes).map { blocks in
                let sites = Set(blocks.compactMap(\.sites.last))
                return chunk(blocks + exceptions.filter { $0.sites.isEmpty || !sites.isDisjoint(with: $0.sites) }, of: bytes)
            }
    }

    /// `$important` beats every exception, so those blocks are converted apart and get pieces no
    /// exception is in. A `$badfilter` line can cancel one of either, so both have it.
    static func separatingImportant(_ lines: [String]) -> (important: [String], others: [String]) {
        var important: [String] = [], others: [String] = []
        for line in lines {
            var isImportant = false, isBadfilter = false
            if line.contains("important") || line.contains("badfilter"), !line.contains("##"), let mark = line.lastIndex(of: "$") {
                let options = line[line.index(after: mark)...].split(separator: ",")
                isImportant = options.contains("important") && !line.hasPrefix("@@")
                isBadfilter = options.contains("badfilter")
            }
            if isImportant || isBadfilter { important.append(line) }
            if !isImportant || isBadfilter { others.append(line) }
        }
        return (important, others)
    }

    /// Two pieces of a chunk WebKit would not compile whole, each with the exceptions.
    static func halves(of chunk: ContentRuleChunk) -> [ContentRuleChunk] {
        let bytes = Array(chunk.json.utf8)
        let rules = rules(in: bytes)
        let exceptions = rules.filter { $0.kind == .exception }
        let others = rules.filter { $0.kind != .exception }
        guard others.count > 1 else { return [] }
        return [others[..<(others.count / 2)], others[(others.count / 2)...]].map { Self.chunk($0 + exceptions, of: bytes) }
    }

    private enum Kind { case hide, block, exception }

    private struct Rule {
        let range: Range<Int>
        let hash: UInt64
        let kind: Kind
        /// Hashes of each two neighbouring labels in the host the rule is anchored to, empty when
        /// it names none. A block's last pair is in every host it matches: the converter leaves
        /// `||a.com^` open at the end, so that is `a.com.au` too.
        let sites: [UInt64]
    }

    private static func pieces(of rules: [Rule], sizes: ClosedRange<Int>) -> [ArraySlice<Rule>] {
        var pieces: [ArraySlice<Rule>] = []
        var start = 0
        while start < rules.count {
            var end = rules.count
            if end - start > sizes.upperBound {
                // The lowest hash in the window: an edit elsewhere leaves the same rule lowest.
                let window = (start + sizes.lowerBound - 1)..<(start + sizes.upperBound)
                end = window.min { rules[$0].hash < rules[$1].hash }! + 1
            }
            pieces.append(rules[start..<end])
            start = end
        }
        return pieces
    }

    private static func chunk(_ rules: some Collection<Rule>, of bytes: [UInt8]) -> ContentRuleChunk {
        var hasher = SHA256()
        var json: [UInt8] = []
        for rule in rules {
            withUnsafeBytes(of: rule.hash.littleEndian) { hasher.update(bufferPointer: $0) }
            json.append(json.isEmpty ? UInt8(ascii: "[") : UInt8(ascii: ","))
            json += bytes[rule.range]
        }
        json.append(UInt8(ascii: "]"))
        let id = hasher.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
        return ContentRuleChunk(id: id, json: String(decoding: json, as: UTF8.self))
    }

    /// Where each rule sits in the array. The converter writes `resource-type` in a different
    /// order every run, so a rule's hash adds up its strings' hashes, each mixed with its key.
    private static func rules(in bytes: [UInt8]) -> [Rule] {
        var rules: [Rule] = []
        var depth = 0, start = 0
        var inString = false, escaped = false
        var word: UInt64 = 0, key: UInt64 = 0, sum: UInt64 = 0
        bytes.withUnsafeBufferPointer { bytes in
            for i in bytes.indices {
                let byte = bytes[i]
                if inString {
                    if byte == UInt8(ascii: "\""), !escaped {
                        inString = false
                        sum &+= word
                    } else {
                        escaped = byte == UInt8(ascii: "\\") && !escaped
                        word = fnv(word, byte)
                    }
                    continue
                }
                switch byte {
                case UInt8(ascii: "\""):
                    inString = true
                    word = fnvBasis ^ key
                case UInt8(ascii: ":"):
                    key = word
                case UInt8(ascii: "["), UInt8(ascii: "{"):
                    depth += 1
                    if depth == 2 { start = i; key = 0; sum = 0 }
                case UInt8(ascii: "]"), UInt8(ascii: "}"):
                    depth -= 1
                    if depth == 1 {
                        let rule = bytes[start...i]
                        let kind = kind(of: rule)
                        rules.append(Rule(range: start..<(i + 1), hash: sum, kind: kind,
                                          sites: kind == .hide ? [] : sites(of: rule)))
                    }
                default:
                    sum &+= UInt64(byte)  // true, false
                }
            }
        }
        return rules
    }

    private static let blockStart = Array(#"{"action":{"type":"block"},"trigger":{"url-filter":""#.utf8)
    private static let exceptionStart = Array(#"{"action":{"type":"ignore-previous-rules"},"trigger":{"url-filter":""#.utf8)
    private static let hostStart = Array(#"^[^:]+:(//)?([^/]+\\.)?"#.utf8)

    private static func kind(of rule: Slice<UnsafeBufferPointer<UInt8>>) -> Kind {
        rule.starts(with: blockStart) ? .block : rule.starts(with: exceptionStart) ? .exception : .hide
    }

    /// Empty when the filter names no whole host: a bare path, a wildcard in the host, one label.
    private static func sites(of rule: Slice<UnsafeBufferPointer<UInt8>>) -> [UInt64] {
        let filter = rule.dropFirst(kind(of: rule) == .block ? blockStart.count : exceptionStart.count)
        guard filter.starts(with: hostStart) else { return [] }
        var labels: [UInt64] = [fnvBasis]
        var i = filter.startIndex + hostStart.count
        scan: while i < filter.endIndex {
            switch filter[i] {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "-"), UInt8(ascii: "_"):
                labels[labels.count - 1] = fnv(labels[labels.count - 1], filter[i])
                i += 1
            case UInt8(ascii: "\\") where filter[i...].starts(with: #"\\."#.utf8):  // a regex dot, in JSON
                labels.append(fnvBasis)
                i += 3
            case UInt8(ascii: "/"), UInt8(ascii: ":"), UInt8(ascii: "\""):
                break scan
            default:
                return []
            }
        }
        guard labels.last != fnvBasis else { return [] }
        return zip(labels, labels.dropFirst()).map { $0 &* 31 &+ $1 }
    }

    private static let fnvBasis: UInt64 = 0xcbf2_9ce4_8422_2325
    private static func fnv(_ hash: UInt64, _ byte: UInt8) -> UInt64 { (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
}
