// Licensed under GPL-3.0. See LICENSE.
//
//  LookupPageRenderer.swift
//  NookWeb
//
//  The page a lookup becomes: static HTML with no script, every string from the web escaped,
//  every link an https result URL and every image a file in the lookup's own folder.
//  Every block has an id, and one marked `data-parts` is made of such blocks: `LookupPageSync`
//  updates an open page by them while a lookup is still being written.
//  Foundation only, so `Checks/LookupPageCheck.swift` can compile it.
//

import Foundation

public enum LookupPageRenderer {
    private static let maxTitle = 200
    private static let maxStats = 3
    /// A heading this short is set large: it is the answer itself.
    private static let bigTitle = 18

    public static func html(_ record: LookupRecord) -> String {
        document(title: title(record), body: body(record))
    }

    public static func title(_ record: LookupRecord) -> String {
        let written = record.answer?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return String((isWritten(record.answer, record) && !written.isEmpty ? written : record.request).prefix(maxTitle))
    }

    /// What `<main>` holds. `live` adds the empty shapes for what is still to come, which belong
    /// in an open tab only: a page read back from disk is as finished as it will get.
    public static func body(_ record: LookupRecord, live: Bool = false) -> String {
        if record.outcome == .done, record.sources.contains(where: { $0.prefilledURL != nil }) {
            return header(record, title: record.request) + places(record) + sources(record)
        }
        if let answer = record.answer, live ? isWritten(answer, record) : !answer.isEmpty {
            return page(answer, record, live: live && record.outcome == .running)
        }
        switch record.outcome {
        case .running, .stopped: return header(record, title: record.request) + searchInstead(record)
        case .nothingFound: return nothing(record)
        case .failed, .done: return notes(record) ?? nothing(record)
        }
    }

    /// Whether there is something to lay out. While a plan is written its days' titles are.
    private static func isWritten(_ answer: LookupAnswer?, _ record: LookupRecord) -> Bool {
        guard let answer else { return false }
        return !answer.isEmpty || (record.outcome == .running && !answer.days.isEmpty)
    }

    private static func page(_ answer: LookupAnswer, _ record: LookupRecord, live: Bool) -> String {
        switch answer.layout {
        case .comparison: if let sides = answer.comparison { return comparison(sides, record, live: live) }
        case .days: return days(answer, record, live: live)
        case .picks: return picks(answer, record, live: live)
        case .quick: return quick(answer, record, live: live)
        // From before 1.9.
        case nil: return answer.options.isEmpty ? quick(answer, record, live: false) : picks(answer, record, live: false)
        }
        return quick(answer, record, live: live)
    }

    // MARK: - Layouts

    /// The request, the title, and `lede` in HTML under it. `asked` leaves the request out where it is the title.
    private static func header(_ record: LookupRecord, title: String, lede: String = "", from: String = "", big: Bool = false) -> String {
        let title = String(title.prefix(maxTitle))
        let ask = title == String(record.request.prefix(maxTitle)) ? "" : "<p class=\"ask\" id=\"ask\">\(escaped(record.request))</p>"
        let size = big && title.count <= bigTitle ? " class=\"big\"" : title.count > 60 ? " class=\"long\"" : ""
        return "<header id=\"top\" data-parts>\(ask)<h1 id=\"title\"\(size)>\(escaped(title))</h1>"
            + (lede.isEmpty ? "" : "<p class=\"lede\" id=\"lede\" data-reveal>\(lede)</p>")
            + (from.isEmpty ? "" : "<div class=\"said\" id=\"said\" data-reveal>\(from)</div>") + "</header>"
    }

    private static func quick(_ answer: LookupAnswer, _ record: LookupRecord, live: Bool) -> String {
        let lead = answer.lead, figure = lead?.figure ?? ""
        var out = header(record, title: figure.isEmpty ? title(record) : figure, lede: escaped(lead?.sentence ?? ""),
                         from: lead.map { from($0.source, quote: $0.quote, record) } ?? "", big: true)
        let points = Array(answer.points.enumerated())
        let stats = points.filter { !$0.element.figure.isEmpty }.prefix(maxStats)
        let photo = ([lead?.source, answer.points.first?.source].compactMap { $0 }.compactMap { source($0, record)?.imageFile } + record.sources.compactMap(\.imageFile))
            .lazy.compactMap { image($0, class: "hero") }.first
        if let photo { out += "<figure id=\"hero\"\(stats.isEmpty ? "" : " class=\"under\"")>\(photo)</figure>" }
        if !stats.isEmpty {
            out += "<section class=\"stats card\" id=\"stats\" data-parts>" + stats.map { index, point in
                "<div class=\"stat\" id=\"fact-\(index)\" data-reveal><strong>\(escaped(point.figure))</strong><p>\(escaped(point.sentence))</p>\(from(point.source, quote: point.quote, record))</div>"
            }.joined() + "</section>"
        }
        let rest = points.filter { point in !stats.contains { $0.offset == point.offset } }
        if !rest.isEmpty || live {
            out += facts(rest, id: "more", record) { live ? waiting("li", id: "wait") : "" }
        }
        for (number, section) in answer.sections.enumerated() {
            out += "<h2 class=\"part\" id=\"part-\(number)\">\(escaped(section.heading))</h2>"
                + facts(Array(section.points.enumerated()), id: "more-\(number)", record) { "" }
        }
        return out + sources(record)
    }

    private static func facts(_ points: [(offset: Int, element: LookupPoint)], id: String, _ record: LookupRecord, end: () -> String) -> String {
        "<ul class=\"card more\" id=\"\(id)\" data-parts>" + points.map { index, point in
            let label = point.label.isEmpty ? "" : "<b>\(escaped(point.label))</b>"
            return "<li id=\"\(id)-\(index)\" data-reveal>\(label)<p>\(escaped(point.sentence))</p>\(from(point.source, quote: point.quote, record))</li>"
        }.joined() + end() + "</ul>"
    }

    private static func comparison(_ sides: LookupComparison, _ record: LookupRecord, live: Bool) -> String {
        let pictures = [sides.first, sides.second].map { image($0.imageFile) }
        func side(_ side: LookupComparison.Side, _ number: Int) -> String {
            "<div class=\"model\" id=\"side-\(number)\" data-parts>"
                + (pictures[number - 1].map { "<div class=\"shown\" id=\"side-\(number)-pic\">\($0)</div>" } ?? "")
                + "<h2 id=\"side-\(number)-name\">\(escaped(side.name))</h2>"
                + (side.heading.count > side.name.count ? "<p class=\"full\" id=\"side-\(number)-full\">\(escaped(side.heading))</p>" : "")
                + (side.detail.isEmpty ? (live ? waiting("div", id: "side-\(number)-wait") : "") : "<p class=\"who\" id=\"side-\(number)-who\" data-reveal>\(escaped(side.detail))</p>")
                + "</div>"
        }
        let page = source(sides.source, record)
        let when = page?.date.flatMap { month($0, short: false) }
        let origin = escaped(([page.map(name)] + [when]).compactMap { $0 }.joined(separator: ", "))
        return header(record, title: title(record))
            + "<section class=\"card vs\" id=\"vs\" data-parts><div class=\"models\" id=\"models\" data-parts>\(side(sides.first, 1))\(side(sides.second, 2))</div>"
            + "<div id=\"rows\" data-reveal>" + sides.rows.map(row).joined() + "</div>"
            + (page == nil ? "" : "<a class=\"from\" id=\"vs-from\" href=\"#source-\(sides.source)\">\(origin)</a>") + "</section>" + sources(record)
    }

    /// One row, with bars where both values are a single amount of something more of which is more.
    private static func row(_ row: LookupComparison.Row) -> String {
        let amounts = [row.first, row.second].map(amount)
        var tracks = ["", ""]
        if let first = amounts[0], let second = amounts[1], first.unit == second.unit, max(first.value, second.value) > 0 {
            let most = max(first.value, second.value)
            tracks = [first.value, second.value].map { "<div class=\"track\" aria-hidden=\"true\" style=\"--n:\(Int(($0 / most * 100).rounded()))\"></div>" }
        }
        return "<div class=\"row\"><h3>\(escaped(row.label))</h3><div class=\"value\"><strong>\(escaped(row.first))</strong>\(tracks[0])</div>"
            + "<div class=\"value\"><strong>\(escaped(row.second))</strong>\(tracks[1])</div></div>"
    }

    private static func amount(_ text: String) -> (value: Double, unit: String)? {
        let units = ["hours": "h", "hour": "h", "hr": "h", "hrs": "h", "hz": "hz", "nits": "nits", "gb": "gb", "tb": "tb"]
        let number = text.prefix { $0.isNumber || $0 == "." || $0 == "," }
        guard let value = Double(number.replacingOccurrences(of: ",", with: "")), value.isFinite,
              let unit = units[text.dropFirst(number.count).trimmingCharacters(in: .whitespaces).lowercased()] else { return nil }
        return (value, unit)
    }

    private static func days(_ answer: LookupAnswer, _ record: LookupRecord, live: Bool) -> String {
        let page = source(answer.planSource, record), stops = answer.days.flatMap(\.stops)
        let hasTimes = stops.contains { !$0.time.isEmpty || $0.detail.contains(where: isCurrency) }
        let updated = page?.date.flatMap { month($0, short: false) }.map { ", updated \($0)" } ?? ""
        let lede = page.map { "\(hasTimes ? "Times and prices are from" : "From") \(escaped(name($0)))\(updated)." } ?? ""
        return header(record, title: title(record), lede: lede) + answer.days.filter { live || !$0.stops.isEmpty || record.outcome == .done }.map { day in
            let id = "day-\(day.number)"
            let picture = image(day.imageFile).map { "<div class=\"shown\" id=\"\(id)-pic\">\($0)</div>" } ?? ""
            let head = "<div class=\"dayhead\" id=\"\(id)-head\"><p class=\"k\">Day <b>\(day.number)</b></p><h2>\(escaped(day.title))</h2></div>"
            let items: [String] = day.stops.map { stop in
                let detail = stop.detail.isEmpty ? "" : "<p>\(escaped(stop.detail))</p>"
                return "<li><time>\(escaped(stop.time))</time><div><b>\(escaped(stop.name))</b>\(detail)</div></li>"
            }
            var list = live ? waiting("div", id: "\(id)-wait") : ""
            if !items.isEmpty { list = "<ol id=\"\(id)-stops\" data-reveal>\(items.joined())</ol>" }
            return "<section class=\"card day\" id=\"\(id)\" data-parts>\(picture)\(head)\(list)</section>"
        }.joined() + sources(record)
    }

    private static func picks(_ answer: LookupAnswer, _ record: LookupRecord, live: Bool) -> String {
        let read = record.sources.filter(\.wasRead).count
        var lede = escaped(answer.intro.trimmingCharacters(in: .whitespacesAndNewlines))
        if let first = answer.options.first, first.tops.count > 1 {
            lede = "\(word(first.tops.count).capitalized) of the \(word(read)) pages name the <b>\(escaped(first.name))</b> the best overall."
        }
        return header(record, title: title(record), lede: lede) + "<section class=\"items\" id=\"items\" data-parts>" + answer.options.enumerated().map { index, option in
            let isFeature = index == 0 && !option.tops.isEmpty
            var kicker = ""
            if option.tops.count > 1 {
                let marks = (1...max(read, 1)).map { $0 <= option.tops.count ? "<i data-filled></i>" : "<i></i>" }.joined()
                kicker = "<span class=\"tally\" aria-hidden=\"true\">\(marks)</span>Best overall on \(option.tops.count) of \(read) pages"
            } else if let top = option.tops.first.flatMap({ source($0, record) }) {
                kicker = "Best overall, \(escaped(name(top)))"
            } else if !option.award.isEmpty, let by = source(option.awardSource, record) {
                kicker = "\(escaped(option.award)), \(escaped(name(by)))"
            }
            // Records from before 1.9 have no picture of the thing, only of its page.
            let picture = image(option.imageFile) ?? (answer.layout == nil ? image(source(option.source, record)?.imageFile) : nil)
            return "<article class=\"card item\(isFeature ? " feature" : "")\" id=\"pick-\(slug(option.name))\" data-reveal>" + (picture.map { "<div class=\"pic\">\($0)</div>" } ?? "")
                + "<div class=\"in\">" + (kicker.isEmpty ? "" : "<p class=\"k\">\(kicker)</p>") + "<h2>\(escaped(option.name))</h2>"
                + (option.price.isEmpty ? "" : "<p class=\"price\">\(escaped(option.price))</p>")
                + (option.detail.isEmpty ? "" : "<p class=\"d\">\(escaped(option.detail))</p>") + from(option.source, quote: option.quote, record) + "</div></article>"
        }.joined() + (live ? (1...3).map { waiting("div", id: "wait-\($0)", class: "card item") }.joined() : "") + "</section>" + sources(record)
    }

    /// A booking: one card a place. Nothing here was written across pages.
    private static func places(_ record: LookupRecord) -> String {
        "<section class=\"items\" id=\"items\">" + record.sources.enumerated().map { place($1, number: $0 + 1, record) }.joined() + "</section>"
    }

    /// A place's card: its booking page's picture, a line about it, what it offers at the asked time
    /// and its address set to the party and day. `#do/<number>` asks Nook to press that time.
    private static func place(_ source: LookupSource, number: Int, _ record: LookupRecord) -> String {
        let target = source.prefilledURL ?? source.hit.url
        let href = link(target)
        let name = String((source.name.isEmpty ? (source.title.isEmpty ? source.hit.title : source.title) : source.name).prefix(maxTitle))
        let shot = image(source.shotFile).map { picture in
            href.map { "<a class=\"pic shot\" href=\"\($0)\">\(picture)</a>" } ?? "<div class=\"pic shot\">\(picture)</div>"
        } ?? ""
        let times = source.prefilledURL != nil && !source.wasRead ? unread : LookupTimes.line(place: name, asked: record.booking?.time, times: source.times)
        let open = href.map { "<a class=\"open\" href=\"\($0)\">Open on \(escaped(host(target)))</a>" } ?? ""
        var pick = ""
        if source.prefilledURL != nil, source.wasRead, let asked = record.booking?.time, LookupTimes.offers(asked, in: source.times),
           let shown = LookupTimes.display(asked) {
            pick = "<a class=\"open go\" href=\"#do/\(number)\">Pick \(escaped(shown)) for Me</a>"
        }
        return "<article class=\"card item place\">\(shot)<div class=\"in\"><h2>\(escaped(name))</h2>"
            + (source.about.isEmpty ? "" : "<p class=\"d\">\(escaped(source.about))</p>") + (times.map { "<p class=\"times\">\(escaped($0))</p>" } ?? "")
            + "<p class=\"acts\">\(pick)\(open)</p></div></article>"
    }

    /// Each page's notes under its title, for when the answer could not be written.
    private static func notes(_ record: LookupRecord) -> String? {
        let noted = record.sources.enumerated().filter { _, source in
            let notes = source.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            return !notes.isEmpty && notes.uppercased() != "NONE"
        }
        guard !noted.isEmpty else { return nil }
        return header(record, title: record.request) + "<h2 class=\"part\" id=\"part\">What Each Page Says</h2>" + noted.map { index, source in
            let lines = source.notes.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "-•* \t")) }
                .filter { !$0.isEmpty && $0.uppercased() != "NONE" }
            return "<section class=\"card says src\" id=\"says-\(index)\">\(listed(source))<ul>" + lines.map { "<li>\(escaped($0))</li>" }.joined() + "</ul></section>"
        }.joined() + searchInstead(record)
    }

    /// The one line for a lookup with nothing to show, then whatever pages it did find.
    private static func nothing(_ record: LookupRecord) -> String {
        header(record, title: record.request, lede: "Nothing came back for this.") + searchInstead(record) + sources(record)
    }

    // MARK: - Pieces

    private static let unread = "This site would not load in the background."

    /// Where a sentence came from: the page's words behind it to open, or a link down to the page.
    private static func from(_ number: Int, quote: String, _ record: LookupRecord) -> String {
        guard let source = source(number, record) else { return "" }
        let site = escaped(name(source))
        return quote.isEmpty ? "<a class=\"from\" href=\"#source-\(number)\">\(site)</a>"
            : "<details class=\"from\"><summary>\(site)</summary><q>\(escaped(quote))</q></details>"
    }

    private static func sources(_ record: LookupRecord) -> String {
        guard !record.sources.isEmpty else { return "" }
        let answer = record.answer
        let said = (answer?.options.map(\.price) ?? []) + (answer?.comparison?.rows.flatMap { [$0.first, $0.second] } ?? []) + (answer?.days.flatMap(\.stops).map(\.detail) ?? [])
        let foot = said.contains { $0.contains(where: isCurrency) } ? "<p class=\"foot\" id=\"foot\">Prices as read on \(day(record.startedAt)).</p>" : ""
        return "<section class=\"src\" id=\"sources\" data-parts><h2 id=\"sources-title\">Sources</h2>"
            + record.sources.enumerated().map { listed($1, number: $0 + 1) }.joined() + foot + "</section>"
    }

    /// One page: its icon, or its site's first letter, its title, site and month.
    private static func listed(_ source: LookupSource, number: Int? = nil) -> String {
        let id = number.map { " id=\"source-\($0)\"" } ?? ""
        let site = host(source.hit.url)
        let icon = image(source.iconFile) ?? "<i aria-hidden=\"true\">\(escaped(String(site.prefix(1)).uppercased()))</i>"
        let inner = icon + "<span><b>\(escaped(String((source.title.isEmpty ? source.hit.title : source.title).prefix(maxTitle))))</b><small>\(escaped(site))</small>"
            + (number == nil || source.wasRead ? "" : "<small>\(unread)</small>") + "</span>" + (source.date.flatMap { month($0, short: true) }.map { "<em>\($0)</em>" } ?? "")
        return link(source.hit.url).map { "<a class=\"page\"\(id) href=\"\($0)\">\(inner)</a>" } ?? "<div class=\"page\"\(id)>\(inner)</div>"
    }

    /// The same text as an ordinary search. The address is the person's own search engine, not
    /// something a page supplied, so plain http is allowed: a local engine has no certificate.
    private static func searchInstead(_ record: LookupRecord) -> String {
        guard let url = record.searchURL, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host?.isEmpty == false else { return "" }
        return "<p class=\"end\" id=\"search\"><a class=\"open go\" href=\"\(escaped(url.absoluteString))\">Search the Web Instead</a></p>"
    }

    /// The shape of something still being written.
    private static func waiting(_ tag: String, id: String, class name: String = "") -> String {
        "<\(tag) class=\"wait\(name.isEmpty ? "" : " " + name)\" id=\"\(id)\" aria-busy=\"true\"><i></i><i></i><i></i></\(tag)>"
    }

    // MARK: - Words

    private static func source(_ number: Int, _ record: LookupRecord) -> LookupSource? {
        (1...max(record.sources.count, 1)).contains(number) && !record.sources.isEmpty ? record.sources[number - 1] : nil
    }

    /// What a site calls itself, else its address.
    private static func name(_ source: LookupSource) -> String {
        // "Wirecutter: Reviews for the Real World" goes by its first part.
        let site = source.site?.replacingOccurrences(of: #"(?<=.{3})\s*(:|\||\s[-–—])\s.*$"#, with: "", options: .regularExpression) ?? ""
        return site.isEmpty ? host(source.hit.url) : site
    }

    private static func isCurrency(_ character: Character) -> Bool { "$€£".contains(character) }

    private static func word(_ number: Int) -> String {
        let words = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"]
        return words.indices.contains(number) ? words[number] : "\(number)"
    }

    /// "Aug 2026" or "August 2026" for `2026-08-14`.
    private static func month(_ date: String, short: Bool) -> String? {
        let parts = date.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]) else { return nil }
        let names = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
        return "\(short ? String(names[parts[1] - 1].prefix(3)) : names[parts[1] - 1]) \(parts[0])"
    }

    private static func day(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US")
        format.dateFormat = "MMMM d, yyyy"
        return format.string(from: date)
    }

    /// `name` as an id: the same for the same thing wherever it stands in the list.
    private static func slug(_ name: String) -> String {
        String(name.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init).prefix(60))
    }

    // MARK: - Safety

    /// The escaped address of an https page, the only kind this page links to.
    private static func link(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == "https", url.host?.isEmpty == false else { return nil }
        return escaped(url.absoluteString)
    }

    /// An image tag for a file in the lookup's folder. A name with a path or a scheme is refused.
    private static func image(_ file: String?, class name: String? = nil) -> String? {
        guard let file, !file.isEmpty, !file.contains("/"), !file.contains(":"), !file.contains("\\"), !file.hasPrefix(".") else { return nil }
        return "<img\(name.map { " class=\"\($0)\"" } ?? "") src=\"\(escaped(file))\" alt=\"\">"
    }

    private static func host(_ url: URL) -> String {
        let host = url.host ?? ""
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    // MARK: - Document

    private static func document(title: String, body: String) -> String {
        """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src file:; style-src 'unsafe-inline'">
        <title>\(escaped(title))</title><style>\(style)</style></head><body><main>\(body)</main></body></html>
        """
    }

    private static let style = """
        :root{color-scheme:light dark;--bg:light-dark(#f5f5f7,#000);--card:light-dark(#fff,#1d1d1f);--ink:light-dark(#1d1d1f,#f5f5f7);--soft:light-dark(#636368,#b5b5bb);--line:light-dark(#dedee3,#404044);--well:light-dark(#e7e7ec,#343438);--link:light-dark(#0063c7,#63b4ff);--blue:light-dark(#0878e5,#409cff);--teal:light-dark(#008678,#49d6c1);--pad:clamp(20px,3vw,34px);--radius:clamp(20px,2.6vw,28px)}
        *{box-sizing:border-box}
        html{background:var(--bg)}
        body{margin:0;color:var(--ink);font:17px/1.45 -apple-system,system-ui,sans-serif;letter-spacing:-.022em;-webkit-font-smoothing:antialiased;overflow-wrap:anywhere}
        main{max-width:1032px;margin:auto;padding:clamp(36px,5vw,62px) clamp(16px,3vw,30px) 72px}
        h1,h2,h3,p,ul,ol,figure{margin:0;padding:0}ol,ul{list-style:none}h1,h2,strong,b{font-weight:600}
        a{color:inherit;text-decoration:none}
        img{display:block;width:100%;object-fit:cover;background:var(--well)}
        :focus-visible{outline:3px solid var(--blue);outline-offset:3px;border-radius:5px}
        header{text-align:center;margin-bottom:clamp(26px,3.6vw,40px)}
        .ask{color:var(--soft);font-size:16px;margin-bottom:9px}
        h1{font-size:clamp(36px,5.45vw,56px);letter-spacing:-.035em;line-height:1.07;text-wrap:balance}
        h1.big{font-size:clamp(52px,10vw,100px);line-height:1.02;letter-spacing:-.045em}
        h1.long{font-size:clamp(28px,4vw,40px);line-height:1.12}
        .lede{font-size:clamp(19px,2.4vw,24px);line-height:1.34;color:var(--soft);max-width:680px;margin:15px auto 0;text-wrap:balance}
        .lede b{color:var(--ink)}
        .said{max-width:560px;margin:0 auto}.said q{text-align:left}
        .card{background:var(--card);border-radius:var(--radius)}
        .from{display:block;width:fit-content;color:var(--link);font-size:14px;line-height:1.42;letter-spacing:-.012em;margin-top:12px}
        .said .from{margin-inline:auto}
        summary{cursor:pointer;list-style:none}summary::-webkit-details-marker{display:none}
        summary::after{content:"";display:inline-block;width:6px;height:6px;margin:0 2px 3px 8px;border:solid currentColor;border-width:0 1.6px 1.6px 0;transform:rotate(45deg)}
        [open] summary::after{transform:rotate(225deg);margin-bottom:0}
        q{display:block;color:var(--soft);quotes:"“" "”";padding-left:12px;border-left:2px solid var(--line);margin-top:10px}
        a.from:hover,summary:hover{text-decoration:underline;text-underline-offset:3px}
        .hero{height:min(50vw,460px);border-radius:var(--radius);object-position:50% 25%}
        #hero{margin-bottom:22px}#hero.under{margin-bottom:-58px}
        .stats{display:flex;flex-wrap:wrap;padding:12px;position:relative;margin:0 3%;box-shadow:0 6px 26px #0000000b}
        .stat{flex:1 1 30%;padding:15px clamp(16px,2.3vw,26px) 18px;min-width:0}
        .stat+.stat{border-left:1px solid var(--line)}
        .stat strong{display:block;font-size:clamp(30px,4vw,44px);line-height:1.06;letter-spacing:-.04em;overflow-wrap:normal;text-wrap:balance}
        .stat:first-child strong{color:var(--link)}
        .stat p{font-weight:500;line-height:1.32;margin-top:8px;text-wrap:pretty}
        .more{margin:0 3%;padding:4px var(--pad)}.stats+.more{margin-top:22px}
        .more li{padding:22px 0}.more li+li{border-top:1px solid var(--line)}
        .more p{font-size:clamp(18px,2vw,21px);font-weight:500;line-height:1.36;text-wrap:pretty}
        .more b{display:block;margin-bottom:3px}.more b+p{font-weight:400}
        .more .from{margin-top:7px}
        .part{font-size:22px;letter-spacing:-.025em;margin:40px 3% 14px}
        .vs{padding:10px;text-align:center;container-type:inline-size}
        .models{display:grid;grid-template-columns:1fr 1fr;gap:10px;grid-template-rows:auto auto auto auto}
        .model{grid-row:span 4;display:grid;grid-template-rows:subgrid;gap:0}
        .shown{overflow:hidden}
        .model .shown{grid-row:1;border-radius:calc(var(--radius) - 8px)}.model img{height:min(34cqw,300px)}
        .model h2{grid-row:2;font-size:clamp(20px,3.3cqw,32px);line-height:1.1;letter-spacing:-.03em;margin:22px 6px 0}
        .model h2::before{content:"";display:inline-block;width:.39em;height:.39em;border-radius:50%;background:var(--blue);margin:0 .32em .11em 0}
        .model:nth-child(even) h2::before{background:var(--teal)}
        .full{grid-row:3;font-size:clamp(14px,2cqw,17px);color:var(--soft);margin:5px 5px 0}
        .who,.model .wait{grid-row:4;margin:14px auto 25px;max-width:34ch;text-wrap:balance;padding-inline:6px;line-height:1.35}
        .row{display:grid;grid-template-columns:1fr 22% 1fr;padding:20px 0;border-top:1px solid var(--line);align-items:center}
        .row h3{grid-area:1/2;padding-inline:6px;color:var(--soft);font-size:15px;line-height:1.25;font-weight:500;text-wrap:balance}
        .value{width:82%;margin-inline:auto;font-size:clamp(17px,2.3cqw,23px);letter-spacing:-.025em;line-height:1.22;font-variant-numeric:tabular-nums;text-wrap:balance}
        .track{height:7px;border-radius:10px;background:var(--well);margin-top:11px}
        .track::before{content:"";display:block;height:100%;width:calc(1% * var(--n));background:var(--blue);border-radius:inherit}
        .value:last-child .track::before{background:var(--teal)}
        .vs>.from{width:auto;margin:0;padding:18px 0 10px;border-top:1px solid var(--line)}
        .day{container-type:inline-size;overflow:clip;margin-top:26px;--rail:clamp(88px,10vw,100px);--gap:clamp(15px,2.4vw,26px)}
        .day img{height:min(33cqw,340px)}
        .dayhead{display:flex;align-items:center;gap:var(--gap);padding:22px var(--pad);position:sticky;top:0;z-index:1;background:var(--card)}
        .dayhead h2{font-size:clamp(25px,3.6vw,36px);line-height:1.09;letter-spacing:-.03em;text-wrap:balance}
        .dayhead .k{flex:0 0 var(--rail);text-align:center;font-weight:600;font-size:16px;color:var(--link);line-height:1.12}
        .dayhead .k b{display:block;font-size:40px;font-weight:650;letter-spacing:-.045em}
        .day ol,.day>.wait{padding:0 var(--pad) 14px}
        .day li{display:grid;grid-template-columns:var(--rail) minmax(0,1fr);gap:var(--gap);position:relative}
        .day time{font-size:16px;color:var(--soft);font-variant-numeric:tabular-nums;white-space:nowrap;padding:18px 17px 0 0;text-align:right}
        .day li>div{padding:17px 0 21px;border-top:1px solid var(--line)}
        .day li b{display:block;font-size:20px;letter-spacing:-.02em;line-height:1.27}
        .day li p{margin-top:4px;color:var(--soft);text-wrap:pretty}
        .day li::before,.day li::after{content:"";position:absolute;left:var(--rail);top:30px;transform:translateX(-50%)}
        .day li:not(:last-child)::before{width:3px;height:100%;background:color-mix(in srgb,var(--blue) 38%,var(--card))}
        .day li::after{width:12px;height:12px;border-radius:50%;border:3px solid var(--blue);background:var(--card);top:24px;box-shadow:0 0 0 3px var(--card)}
        .day li:is(:first-child,:last-child)::after{background:var(--blue)}
        .items{display:flex;flex-wrap:wrap;gap:20px}
        .item{flex:1 1 270px;display:flex;flex-direction:column;overflow:hidden;min-width:0}
        .item .pic{flex:none;display:block}.item .pic img{height:220px}
        .in{padding:24px;flex:1;display:flex;flex-direction:column;align-items:flex-start}
        .in .k{font-size:14px;font-weight:600;line-height:1.3;color:var(--link);letter-spacing:-.012em;margin-bottom:7px}
        .item h2{font-size:clamp(23px,2.55vw,27px);line-height:1.1;letter-spacing:-.03em;margin-bottom:9px;text-wrap:pretty}
        .price{font-weight:550}.price+.from{padding-top:14px}
        .d{color:var(--soft);margin:12px 0 18px;text-wrap:pretty}h2+.d{margin-top:0}
        .item .from{margin-top:auto}
        .feature{flex-basis:100%}
        .feature .in{padding:clamp(24px,3.5vw,40px);justify-content:center}
        .feature h2{font-size:clamp(30px,4vw,40px);letter-spacing:-.035em}
        .feature .from{margin-top:0}.feature .k{display:flex;flex-wrap:wrap;gap:8px 10px;align-items:center;margin-bottom:12px}
        .tally{display:flex;gap:3px}.tally i{height:16px;width:6px;border-radius:3px;background:var(--line)}.tally [data-filled]{background:var(--blue)}
        .times{font-weight:550;margin-bottom:18px}
        .acts{display:flex;flex-wrap:wrap;gap:8px;margin-top:auto}
        .place .pic img{height:auto;aspect-ratio:4/3;object-position:top}
        .open{padding:8px 16px;border-radius:99px;background:var(--well);color:var(--link);font-size:15px;font-weight:550;line-height:1.3}
        .open:hover{filter:brightness(.96)}.go{background:light-dark(#0071e3,#0a6fd6);color:#fff}
        .end{text-align:center}
        .src{margin:clamp(36px,5vw,54px) auto 0;max-width:920px}
        .src h2{font-size:22px;letter-spacing:-.025em;margin-bottom:6px}
        .page{display:flex;align-items:center;gap:14px;padding:14px 0;scroll-margin:24px}
        .page+.page,.foot{border-top:1px solid var(--line)}
        .page img,.page i{width:28px;height:28px;border-radius:7px;object-fit:contain;flex:none;background:none}
        .page i{display:grid;place-items:center;background:var(--well);font:600 14px -apple-system,system-ui,sans-serif}
        .page span{flex:1;min-width:0}
        .page b{display:block;font-weight:450;line-height:1.32}
        a.page:hover b{text-decoration:underline;text-underline-offset:3px;text-decoration-thickness:1px}
        .page small,.page em,.foot{font-size:14px;color:var(--soft);font-style:normal}.page small{display:block}
        .page em{white-space:nowrap}
        .page:target{background:color-mix(in srgb,var(--blue) 9%,transparent);box-shadow:0 0 0 10px color-mix(in srgb,var(--blue) 9%,transparent);border-radius:1px}
        .foot{padding-top:16px}
        .says{padding:8px var(--pad) 20px;margin-top:16px}
        .says li{position:relative;padding:4px 0 4px 18px;margin-left:42px;color:var(--soft)}
        .says li::before{content:"";position:absolute;left:2px;top:.85em;width:5px;height:5px;border-radius:50%;background:var(--blue)}
        .wait i{display:block;height:14px;border-radius:7px;background:var(--well);margin:12px 0;width:88%}.wait i:first-child{height:22px;width:46%}.wait i:last-child{width:64%}
        .wait.item{padding:24px;min-height:210px}.model .wait{width:80%}.model .wait i{margin-inline:auto}
        @media(prefers-reduced-motion:no-preference){[data-live] [data-reveal]{transition:opacity .24s ease-out}@starting-style{[data-live] [data-reveal]{opacity:0}}.wait{animation:wait 1.6s ease-in-out infinite alternate}}
        @keyframes wait{to{opacity:.55}}
        @media(min-width:740px){.feature:has(.pic){flex-direction:row}.feature .pic{flex:0 0 44%;position:relative;min-height:300px}.feature .pic img{position:absolute;inset:0;height:100%}}
        @container(max-width:660px){.row{padding:14px 0 17px;display:flex;flex-wrap:wrap;gap:9px;align-items:start}.row h3{width:100%;font-size:14px}.value{flex:1;min-width:0;padding-inline:8px}.track{margin-top:8px;height:6px}.model h2{margin-top:16px}}
        @media(max-width:859px){#hero.under{margin-bottom:-30px}.stats,.more{margin-inline:10px}.stats{display:block;padding:2px 20px}.stat{padding:18px 0}.stat+.stat{border:0;border-top:1px solid var(--line)}}
        @media(max-width:620px){.items{gap:16px}.item{flex-basis:100%}.day{--pad:15px;--rail:75px;--gap:17px}.day img{height:54cqw}.dayhead{padding-block:17px}.day time{font-size:14px;padding-top:20px}.day li b{font-size:18px}.day li p{font-size:16px}}
        @media(max-width:560px){.ask{font-size:15px}.page{display:grid;grid-template-columns:28px 1fr;gap:2px 12px;align-items:start;font-size:16px}.page em{grid-column:2}.says li{margin-left:0}}
        @media(max-height:500px){.dayhead{position:relative}}
        """
}
