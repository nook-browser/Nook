// Licensed under GPL-3.0. See LICENSE.
//
//  ContentRuleChunksCheck.swift
//  Nook
//
//  An edit to one filter list leaves the other compiled pieces reusable, no rule is lost or
//  repeated by the split, and every exception sits after each block it could cancel. The rules
//  come from the real converter, whose output format the split reads.
//
//    swiftc -O -I Nook/ThirdParty/AdblockRustFFI/NookAdblock.xcframework/macos-arm64/Headers \
//           Packages/NookBlocker/Sources/NookBlocker/RustContentBlockingConverter.swift \
//           Packages/NookBlocker/Sources/NookBlocker/ContentRuleChunks.swift \
//           Packages/NookBlocker/Checks/ContentRuleChunksCheck.swift \
//           Nook/ThirdParty/AdblockRustFFI/NookAdblock.xcframework/macos-arm64/libnook_adblock.a \
//           -o /tmp/content-rule-chunks && /tmp/content-rule-chunks
//

import Foundation

@main
struct ContentRuleChunksCheck {
    static func split(_ lines: [String]) -> [ContentRuleChunk] {
        ContentRuleChunks.split(RustContentBlockingConverter.convert(rules: lines).json, sizes: 200...300)
    }

    /// (type, url-filter or selector) for each rule of a chunk.
    static func rules(_ chunk: ContentRuleChunk) -> [(type: String, text: String)] {
        let parsed = try! JSONSerialization.jsonObject(with: Data(chunk.json.utf8)) as! [[String: [String: Any]]]
        return parsed.map { rule in
            (rule["action"]!["type"] as! String,
             rule["action"]!["selector"] as? String ?? (rule["trigger"]!["url-filter"] as! String).replacingOccurrences(of: "\\", with: ""))
        }
    }

    static func main() {
        var lines = (0..<4_000).map { "||a\($0).example\($0 % 900).com^$image,script" }
        lines += (0..<1_000).map { "/banner\($0)/ad.js$script" }
        lines += (0..<1_500).map { "site\($0).com##.ad-\($0)" }
        lines += ["@@||cdn.example7.com/ok.js", "@@/banner5/ad.js$domain=x.com", "@@||example8.*/ok.js", "@@||example9.com.au/ok.js"]
        let before = split(lines)

        // Every block and hide rule once; exceptions only after them, and none among the hide rules.
        let all = before.flatMap { rules($0) }
        precondition(all.filter { $0.type == "block" }.count == 5_000)
        precondition(Set(all.filter { $0.type == "block" }.map(\.text)).count == 5_000)
        precondition(all.filter { $0.type == "css-display-none" }.count == 1_500)
        for chunk in before {
            let types = rules(chunk).map(\.type)
            let first = types.firstIndex(of: "ignore-previous-rules") ?? types.count
            precondition(types[first...].allSatisfy { $0 == "ignore-previous-rules" })
            precondition(!types.contains("css-display-none") || first == types.count)
        }

        // The exception for one site follows every block of that site and every block of no site;
        // one that names no whole host follows all of them.
        for chunk in before.map(rules) where chunk.contains(where: { $0.type == "block" }) {
            let named = chunk.contains { $0.type == "block" && ($0.text.hasSuffix("example7.com") || $0.text.hasPrefix("/banner")) }
            precondition(chunk.contains { $0.text.contains("cdn.example7.com/ok") } == named)
            // `||example9.com^` reaches WebKit without its end anchor, so it matches this host too.
            if chunk.contains(where: { $0.type == "block" && $0.text.hasSuffix("example9.com") }) {
                precondition(chunk.contains { $0.text.contains("example9.com.au/ok") })
            }
            precondition(chunk.contains { $0.type == "ignore-previous-rules" && $0.text.hasPrefix("/banner5") })
            precondition(chunk.contains { $0.type == "ignore-previous-rules" && $0.text.contains("example8.") })
        }

        // Add, remove or change one line anywhere: nearly every piece keeps its name.
        let names = Set(before.map(\.id))
        precondition(names.count == before.count)
        precondition(Set(split(lines).map(\.id)) == names, "names differ between two runs of the converter")
        var changed: [Int] = []
        for at in stride(from: 0, to: 6_500, by: 211) {
            var added = lines, removed = lines, edited = lines
            added.insert("||new\(at).test^", at: at)
            removed.remove(at: at)
            edited[at] = "new\(at).test##.promo"
            for edit in [added, removed, edited] {
                let new = split(edit).filter { !names.contains($0.id) }.count
                precondition(new >= 1, "an edit at \(at) went unnoticed")
                changed.append(new)
            }
        }
        changed.sort()
        precondition(changed[changed.count / 2] <= 2 && Double(changed.reduce(0, +)) / Double(changed.count) < 3, "\(changed)")

        // No exception reaches a must-block rule; what cancels a rule goes to both sides.
        let badfilter = "||ads.test^$important,badfilter"
        let parts = ContentRuleChunks.separatingImportant(
            ["||a.test^$script,important", "@@||a.test^", "||important.test^", "/x$y/important", "a.test##.important$important", "@@||c.test^$important", badfilter])
        precondition(parts.important == ["||a.test^$script,important", badfilter])
        precondition(parts.others == ["@@||a.test^", "||important.test^", "/x$y/important", "a.test##.important$important", "@@||c.test^$important", badfilter])

        // The same words under other keys are another rule.
        let swapped = [#""image","resource-type":["script"]"#, #""script","resource-type":["image"]"#].map {
            ContentRuleChunks.split(#"[{"action":{"type":"block"},"trigger":{"url-filter":\#($0)}}]"#)[0].id
        }
        precondition(swapped[0] != swapped[1])

        let whole = before.last { rules($0).contains { $0.type == "ignore-previous-rules" } }!
        let halves = ContentRuleChunks.halves(of: whole).map(rules)
        precondition(halves.count == 2)
        let blocks: ([(type: String, text: String)]) -> [String] = { $0.filter { $0.type == "block" }.map(\.text) }
        precondition(halves.flatMap(blocks) == blocks(rules(whole)))
        precondition(halves.allSatisfy { $0.last!.type == "ignore-previous-rules" })
        precondition(split([]).isEmpty)
        print("ContentRuleChunksCheck passed: \(before.count) pieces, one edit recompiles \(changed[changed.count / 2]) (worst \(changed.last!))")
    }
}
