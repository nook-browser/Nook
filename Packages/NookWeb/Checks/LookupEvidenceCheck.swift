// Licensed under GPL-3.0. See LICENSE.
//
//  LookupEvidenceCheck.swift
//  Nook
//
//  What Look It Up accepts as a page saying something: the passage behind a claim, a thing's own
//  price and award, a comparison table, a plan split into days.
//
//    L=Packages/NookWeb/Sources/NookWeb/Lookup
//    swiftc $L/LookupModels.swift $L/LookupText.swift $L/LookupEvidence.swift \
//           Packages/NookWeb/Checks/LookupEvidenceCheck.swift -o /tmp/lookup-evidence && /tmp/lookup-evidence
//

import Foundation

@main
struct LookupEvidenceCheck {
    static func main() {
        typealias E = LookupEvidence

        // MARK: a claim and its passage
        let town = LookupLines("The bridge opened in 1956. It is 1,250 feet long and carries 40,000 cars a day.\nVisitors\nThe museum beside it closes at 5 PM.")
        func refusal(_ claim: String, _ name: String? = nil, _ others: [String] = [], in lines: LookupLines, context: String = "") -> String? {
            E.objection(to: claim, passage: E.passage(for: claim, name: name, others: others, in: lines), context: context)
        }
        precondition(refusal("The bridge opened in 1956.", in: town) == nil)
        precondition(refusal("The bridge is 1250 feet long.", in: town) == nil, "1,250 is 1250")
        precondition(refusal("The bridge opened in 1957.", in: town) == "figure")
        precondition(refusal("The bridge, built by Roebling, opened in 1956.", in: town) == "name")
        precondition(refusal("The bridge, built by Roebling, opened in 1956.", in: town, context: "Roebling's Bridge") == nil, "the page's title may supply a name")
        precondition(refusal("Penguins nest under warm volcanic rock.", in: town) == "coverage")
        precondition(refusal("See the list below for the bridge.", in: town) == "points at the page")
        precondition(E.passage(for: "anything", in: LookupLines("")).text.isEmpty)

        // one thing's words never back a claim about the next thing
        let shop = LookupLines("""
            Robo One
            Quiet, with strong suction for carpets.
            $399
            Robo Two
            Mops floors and empties itself.
            $899
            """)
        precondition(refusal("Robo One: strong suction for carpets", "Robo One", ["Robo Two"], in: shop) == nil)
        precondition(refusal("Robo One: mops floors and empties itself", "Robo One", ["Robo Two"], in: shop) != nil)

        // a longer name is another thing, and "Best ..." over another name opens that thing's part
        let brew = LookupLines("""
            Best Entry-Level
            Breville Barista Express Espresso Machine
            Grinds beans and pulls good shots.
            $550
            Best for Beginners
            Breville Barista Express Impress
            Tamps the grounds for you with a lever.
            $775
            Best Super-Automatic
            De'Longhi Magnifica
            Makes drinks with one touch and advanced features.
            """)
        let express = "Breville Barista Express", wanted = "best espresso machines"
        precondition(E.price(of: express, about: wanted, in: brew) == "$550" && E.price(of: express + " Impress", about: wanted, in: brew) == "$775")
        precondition(E.award(of: express, about: wanted, in: brew)?.label == "Best Entry-Level")
        func about(_ claim: String) -> String { E.passage(for: "\(express): \(claim)", name: express, about: wanted, in: brew).text }
        precondition(about("grinds beans and pulls good shots").contains("Grinds") && !about("tamps the grounds for you with a lever").contains("Tamps"))
        precondition(!E.passage(for: "Impress: one touch and advanced features", name: express + " Impress", about: wanted, in: brew).text.contains("one touch"))

        // cut short, spoken by the page's writer, or beside the point
        precondition(refusal("The bridge's cables are", in: town) == "cut off" && refusal("The bridge opened in 1956 and...", in: town) == "cut off")
        precondition(refusal("The bridge is my favorite and it opened in 1956.", in: town) == "voice" && refusal("The bridge opened in 1956 after World War I.", in: town) != "voice")
        precondition(E.tidied("In most cases, it is. The bridge opened in 1956 \u{1F60D}") == "The bridge opened in 1956")
        precondition(E.tidied("Our top score in our studio tests.") == "The top score in studio tests.")
        precondition(refusal("The bridge is an all-in-one, toll-free road that opened in 1956.", in: town) != "absolute")
        precondition(E.lists("Breville Barista Express", about: wanted, in: brew) && !E.lists("Barista", about: wanted, in: brew))
        precondition(!E.answers("how much vitamin d should an adult take", "Get midday sun twice a week.") && E.answers("why did the train derail", "The derailment began at a bearing."))
        precondition(E.answers("when did it open", "Opened in 1956."))

        // words that widen a claim, and an old model's figures, have to be on the page as said
        let lunch = LookupLines("The martini lunch costs 25 cents (Wed/Thu/Fri only).\nThe 2022 Rivian R1S goes 260 miles on a charge.")
        precondition(refusal("The martini lunch costs 25 cents on weekdays.", in: lunch) == "absolute")
        precondition(refusal("The Rivian R1S goes 260 miles on a charge.", in: lunch) == "year" && refusal("The 2022 Rivian R1S goes 260 miles on a charge.", in: lunch) == nil)

        let cars = LookupLines("2022 Rivian R1S\nChange Vehicle\nThe Rivian R1S goes 260 miles on a charge.")
        precondition(E.objection(to: "The Rivian R1S goes 260 miles.", passage: E.passage(for: "The Rivian R1S goes 260 miles.", in: cars), context: "", in: cars) == "year")
        precondition(E.ownWords(for: "Impress: looks professional with many options", name: "Barista Impress", in: "Other Machine : This one looks professional and offers many options for drinks.") == nil)

        // a figure asked about something numbered has to be about that number
        precondition(!E.isAbout("model 3 charging", claim: "It takes 12 hours.", passage: "A Tesla takes 12 hours.", title: "Charging a Tesla"))
        precondition(E.isAbout("model 3 charging", claim: "It takes 12 hours.", passage: "The Model 3 takes 12 hours.", title: "Charging"))
        precondition(E.isAbout("why is the sky blue", claim: "Light at 450 nanometers scatters.", passage: "", title: ""))

        // the page's own sentence in place of a refused one
        let ramen = "Komé\nBottom line Our highest overall score for miso broth and noodles.\nThe miso broth has an umami mushroom base with chili oil and threads .\nIt costs $18 for the miso broth with an umami mushroom base."
        precondition(E.ownWords(for: "Komé: miso with a mushroom base and chili oil", name: "Komé", in: ramen) == "The miso broth has an umami mushroom base with chili oil and threads.")
        precondition(E.ownWords(for: "It closes early on holidays in winter", name: nil, in: "It also closes early on many holidays in the winter season.") == nil, "a sentence about nothing in particular")
        precondition(E.quote(for: "The bridge opened in 1956", in: "Visitors\nThe bridge opened in 1956 after four years of work.") == "The bridge opened in 1956 after four years of work.")
        precondition(E.quote(for: "Penguins nest under rocks", in: "The bridge opened in 1956 after four years of work.").isEmpty)

        // MARK: names, repeats and figures
        precondition(E.sameThing("Apple AirPods Pro 3", "AirPods Pro 3") == false && E.sameThing("Sony WH-1000XM6", "Sony WH-1000XM6 Headphones") == false)
        precondition(E.sameThing("Pro 3", "Pro 2") == false && E.sameThing("Steelcase Gesture", "The Steelcase Gesture"))
        precondition(E.sameThing("Uplift V3", "Uplift V3 Standing Desk", about: "best standing desks") && !E.sameThing("Uplift V3", "Uplift V2 Standing Desk", about: "best standing desks"))
        precondition(E.isAdvice("Set an alarm and buy your tickets early!") && E.isAdvice("Alternatively, on Fridays, the market") && !E.isAdvice("Notre-Dame") && !E.isAdvice("Setas de Sevilla"))
        let joe = LookupLines("Joe’s Kansas City\n$12\nGood ribs.\nThe 2024 Ford F-150 Lightning starts at $54,995.")
        precondition(E.price(of: "Joe's Kansas City", in: joe) == "$12" && !E.isSibling("Joe’s Kansas City", of: "Joe's Kansas City", about: []) && E.isSibling("Joe’s Kansas City Express", of: "Joe's Kansas City", about: []))
        precondition(E.objection(to: "Ford’s F-150 Lightning starts at $54,995.", passage: E.passage(for: "Ford’s F-150 Lightning starts at $54,995.", in: joe), context: "", in: joe) == "year")
        precondition(E.repeats("Level 2 charging completes a full charge in roughly 5.2 hours.", "On Level 2 charging a full charge takes 5.2 hours."))
        precondition(!E.repeats("The match had 20 fouls.", "Spain won 1-0 in front of 80,000 people."))
        precondition(E.mainFigure(of: "Tickets cost $45 for adults.") == "$45" && E.mainFigure(of: "It takes 4 to 6 hours to charge.") == "4 to 6 hours")
        precondition(E.mainFigure(of: "It fell from 45% to 30%.").isEmpty && E.mainFigure(of: "The 3 brothers left.").isEmpty)
        precondition(E.mainFigure(of: "The next one is on August 12, 2026.") == "August 12, 2026")
        precondition(E.headline("what to do in lisbon for 3 days") == "What to Do in Lisbon for 3 Days" && E.headline("canon r6 mark ii vs sony a7 iv") == "Canon R6 Mark II vs Sony A7 IV")

        // MARK: prices and awards
        precondition(E.price(of: "Robo One", in: shop) == "$399" && E.price(of: "Robo Two", in: shop) == "$899" && E.price(of: "Robo Three", in: shop) == nil)
        precondition(E.price(of: "Robo One", in: LookupLines("Robo One\n$499 $399\nBuy")) == "$399", "the lower of a was and now pair")
        precondition(E.price(of: "Robo One", in: LookupLines("Robo One\nSave $100 today")) == nil && E.price(of: "Robo One", in: LookupLines("Robo One\n$300 - $450")) == nil)
        let picks = LookupLines("Best Overall:\nRobo One at Amazon\n$85\nJump to Review\nEasiest to Use:\nRobo Two at Amazon\nJump to Review\nBest for Travel:\nRobo Six\n$340")
        precondition(E.price(of: "Robo One", in: picks) == "$85" && E.price(of: "Robo Two", in: picks) == nil, "the next thing's price is not its own")
        precondition(E.price(of: "Robo One", in: LookupLines("Robo One with Dock at Amazon, $648\nRobo One\nBurgers for around $6")) == nil, "a bundle's price and a rough one")
        precondition(E.price(of: "The Carry-On", in: LookupLines("The Carry-On Flex\n$325")) == nil, "a sibling's price is not its own")
        let awards = LookupLines("Best overall\nRobo One\nGood.\nBest Budget: Robo Two\nCheap.\nRunner-up: best overall\nRobo Four\nFine.")
        precondition(E.award(of: "Robo One", in: awards)?.isTop == true && E.award(of: "Robo Four", in: awards) == nil, "a runner-up is no top pick")
        precondition(E.award(of: "Robo Two", in: awards)?.label == "Best Budget" && E.award(of: "Robo Two", in: awards)?.isTop == false)

        // MARK: tables
        let table = [["", "MacBook Air (13-inch)", "MacBook Pro Specs"], ["WEIGHT", "2.7 pounds", "3.4 pounds"], ["Ports", "2", "3"], ["Chip", "M5", "M5"],
                     ["Refresh rate", "60 Hz", "120 Hz"], ["Cooling", "No fan", "Fan"], ["Price", "", "$1,999"]]
        let sides = E.comparison(in: [table], first: "macbook air", second: "macbook pro", source: 2)
        precondition(sides?.first.name == "MacBook Air" && sides?.first.heading == "MacBook Air (13-inch)" && sides?.second.heading == "MacBook Pro" && sides?.source == 2)
        precondition(sides?.rows.map(\.label) == ["Weight", "Ports", "Refresh rate", "Cooling"], "same and empty cells are no difference")
        precondition(E.comparison(in: [table], first: "macbook air", second: "surface laptop", source: 1) == nil)
        precondition(E.comparison(in: [Array(table.prefix(4))], first: "macbook air", second: "macbook pro", source: 1) == nil, "two rows are no comparison")

        let sibling = table.map { row in row.map { $0.replacingOccurrences(of: "Air (13-inch)", with: "Air Pro Max") } }
        precondition(E.comparison(in: [sibling], first: "macbook air", second: "macbook pro", source: 1) == nil, "a sibling's column is not its own")

        // MARK: records, rows and favorites
        let opry = LookupLines("The Grand Ole Opry is the longest-running radio broadcast in the USA, going back to 1925.\nLilikoi is my favorite flavor of all of them here.\nModel Overall Hardwoods Low High\nShark Stratos 96.6% 98.4% 96.3% 95.3%\nDyson V15 Detect 99.4% 100% 99.3% 98.8%")
        func says(_ claim: String) -> String? { E.objection(to: claim, passage: E.passage(for: claim, in: opry), context: "", in: opry) }
        precondition(says("The Grand Ole Opry is the longest-running radio broadcast.") == "scope" && says("The Grand Ole Opry is the longest-running radio broadcast in the USA.") == nil)
        precondition(says("Lilikoi is the favorite flavor of all here.") == "voice" && says("The Dyson V15 Detect scored 99.4% on hardwoods overall.") == "table row")
        let trees = LookupLines("Our tour of the East Wing had Christmas trees on display.")
        func seen(_ title: String) -> String? { E.objection(to: "The East Wing has Christmas trees on display.", passage: E.passage(for: "East Wing Christmas trees on display", in: trees), context: title) }
        precondition(seen("Two Days in Washington") == "season" && seen("Washington at Christmas") == nil)
        let shut = LookupLines("Stop at Punalu'u Bake Shop for malasadas. Closed indefinitely after the storm.\nHilo Market is open.")
        precondition(E.isClosed("Punalu'u Bake Shop", in: shut) && !E.isClosed("Hilo Market", in: shut))

        precondition(!E.answers("how long does it take to climb mount fuji", "The climb is one block in a longer sequence.") && E.answers("how long does it take to climb mount fuji", "The climb takes six hours."))
        precondition(E.withoutPartOfDay("Morning: Take the shuttle") == "Take the shuttle" && E.withoutPartOfDay("Night Market") == "Night Market")
        precondition(E.award(of: "Robo Two", in: LookupLines("BEST FOR COMPLEX LAWNS\nRobo Two\nGood."))?.label == "Best for complex lawns")

        // MARK: what the model will not judge, and hostile pages
        func seconds(_ body: () -> Void) -> Double { let start = Date(); body(); return Date().timeIntervalSince(start) }
        let pill = "The treatment is not safe during pregnancy.\nAdults over 65 should take 800 units of it a day."
        precondition(E.sentence(behind: "The treatment is safe during pregnancy.", in: pill) == nil && E.sentence(behind: "During pregnancy the treatment is not safe.", in: pill) == "The treatment is not safe during pregnancy.")
        precondition(E.sentence(behind: "Adults under 65 should take 800 units a day.", in: pill) == nil && E.sentence(behind: "Adults over 65 should take 800 units a day.", in: pill) != nil)
        precondition(E.backed("- Built in 1956 by the city\n- Admission costs $500", by: "The bridge was built in 1956 by the city after a vote.") == "- Built in 1956 by the city")
        precondition(E.backed("- The treatment is safe during pregnancy", by: pill).isEmpty)
        _ = refusal("The Rivian R1S goes 260 miles.", in: LookupLines("20\u{0662}\u{0664} Rivian R1S\nThe Rivian R1S goes 260 miles on a charge."))
        let many = seconds { _ = E.days(2, in: String(repeating: "Day 1\nA line of the plan.\n", count: 20_000) + "Day 2\n" + String(repeating: "Walk on. ", count: 60)) }
        precondition(many < 3, "a day named 20,000 times took \(many) s")
        precondition(E.price(of: "Robo One", others: ["Robo Two"], in: LookupLines("Robo One\nIn blue\nRobo Two\n$899")) == nil && E.price(of: "Robo One", in: LookupLines("Robo One\nSold out\nRobo Two\n$899")) == nil)
        precondition(E.isAbout("give me 5 facts about mars", claim: "Mars has 2 moons.", passage: "Mars has 2 moons.", title: "Mars") && !E.isAbout("how long does a model 3 take to charge", claim: "It takes 8 hours.", passage: "It takes 8 hours.", title: "Charging"))

        precondition(E.backed("The treatment is safe during pregnancy.", by: pill).isEmpty)
        precondition(!E.isDrawn("Bridge Opened in 1999", from: "was the bridge opened in 1999 The bridge opened in 1956.", figures: "The bridge opened in 1956."))

        // MARK: plans
        let filler = String(repeating: "Walk along the river and look around. ", count: 14)
        let plan = "Day 1 and Day 2 at a glance\nDay 1: The Old City\nCastle\nThe castle opens at 9 AM. \(filler)\nDay 2\nMorning\nMuseum\n\(filler)\nDinner\nCost Of A 2-Day Trip\nBudget for tickets."
        let days = E.days(2, in: plan)
        precondition(days?.count == 2 && days![0].contains("Castle") && !days![0].contains("Museum") && days![1].contains("Museum") && !days![1].contains("Budget"), "what follows the plan is no part of its last day")
        precondition(E.days(3, in: plan) == nil && E.days(0, in: plan) == nil && E.days(400, in: plan) == nil)
        precondition(E.dayTitle(days![0]) == "The Old City" && E.dayTitle(days![1]).isEmpty)
        precondition(E.headings(in: days![1]) == ["Museum"])
        // a heading inside a day does not end it, and one with a tick is a heading
        let inside = E.days(2, in: "Day 1: Town\nCastle\nGetting around\n\(filler)\nDay 2: Coast\n\u{2705} Visit the Lighthouse\n\(filler)")
        precondition(inside?.count == 2 && inside![0].contains("Walk along") && E.headings(in: inside![1]) == ["Visit the Lighthouse"])
        let first = LookupLines(days![0])
        precondition(E.time("9 AM", of: "Castle", in: first) == "9 AM" && E.time("10 AM", of: "Castle", in: first).isEmpty && E.time("9", of: "Castle", in: first).isEmpty)
        let walk = LookupLines("9:00 AM — Walk to São Jorge Castle\nGo by the cathedral.\n9:30 AM – 11:00 AM — São Jorge Castle\nSee the towers.")
        precondition(E.time("9:00 AM", of: "São Jorge Castle", in: walk) == "9:30 AM", "\(E.time("9:00 AM", of: "São Jorge Castle", in: walk))")
        precondition(E.award(of: "Robo One", in: LookupLines("Top picks\nRobo One\nGood.")) == nil)
        precondition(E.dayTitle("Day 2 Fun", stops: ["Castle", "Bridge", "Dinner and evening"], in: first) == "Castle to Bridge")
        precondition(E.planTitle("3 Days in Lisbon: The Best Itinerary | Site", days: 3) == "3 Days in Lisbon" && E.planTitle("Lisbon Guide", days: 3) == nil && E.planTitle("Paris for 3-5 Days", days: 5) == nil)

        // MARK: layouts and dates
        precondition(E.layout(for: "Compare MacBook Air and MacBook Pro", kind: .explain).pair! == ("macbook air", "macbook pro"))
        precondition(E.layout(for: "ps5 vs xbox", kind: .choose).layout == .comparison && E.layout(for: "3 day itinerary for rome", kind: .choose).days == 3)
        precondition(E.layout(for: "best soups", kind: .choose).layout == .picks && E.layout(for: "why is the sky blue", kind: .explain).layout == .quick)
        precondition(E.current(["2026-06-01", "2024-01-01", nil, "2025-08-01"]) == [0, 2, 3] && E.current(["2026-06-01", "2020-01-01"]) == [0, 1])

        // MARK: pictures
        let pictures = [LookupPicture(url: URL(string: "https://e.com/a.jpg")!, alt: "Robo One on a rug"), LookupPicture(url: URL(string: "https://e.com/b.jpg")!, heading: "Robo Two")]
        precondition(E.picture(of: ["Robo One"], in: pictures, loose: false)?.path == "/a.jpg" && E.picture(of: ["Robo Two"], in: pictures, loose: false)?.path == "/b.jpg")
        precondition(E.picture(of: ["Robo Nine"], in: pictures, loose: false) == nil)

        // a long page is searched in reasonable time
        let long = LookupLines(String(repeating: "The quick brown fox jumps over 14 lazy dogs near the river bank. ", count: 1500))
        let began = Date()
        _ = E.passage(for: "A fox jumps over dogs", name: "fox", others: ["cat"], in: long)
        // short lines are the costly kind: each may be another thing's heading
        let list = LookupLines((1...3000).map { "Best pick \($0)\nRobo \($0) deep clean" }.joined(separator: "\n"))
        _ = E.passage(for: "Robo 5: a deep clean", name: "Robo 5", others: (1...6).map { "Robo \($0)" }, about: "best robot vacuums", in: list)
        precondition(Date().timeIntervalSince(began) < 4, "took \(Date().timeIntervalSince(began)) s")
        print("LookupEvidenceCheck passed")
    }
}
