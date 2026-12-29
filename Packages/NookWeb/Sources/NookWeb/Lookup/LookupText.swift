// Licensed under GPL-3.0. See LICENSE.
//
//  LookupText.swift
//  NookWeb
//
//  The text Look It Up reads from a page: from fetched HTML, and from a reader page's innerText.
//  Foundation only, so `Checks/LookupTextCheck.swift` can compile it.
//  ponytail: a scan over the source, not a parser; a page that builds its text in script comes
//  back thin and is read in a reader page instead. Every scan moves forward only, so a tag
//  that never closes costs one pass (as regular expressions these took seconds on 300 KB).
//

import Foundation

/// What a page's HTML gave.
public struct LookupPageContent: Equatable, Sendable {
    public var title: String?
    public var image: URL?
    public var text: String
    /// The name the site gives itself.
    public var site: String?
    /// The newest day the page says it was written or changed, `yyyy-MM-dd`.
    public var date: String?
    /// Every table as rows of cells.
    public var tables: [[[String]]]
    public var pictures: [LookupPicture]

    public init(title: String? = nil, image: URL? = nil, text: String = "", site: String? = nil, date: String? = nil,
                tables: [[[String]]] = [], pictures: [LookupPicture] = []) {
        self.title = title
        self.image = image
        self.text = text
        self.site = site
        self.date = date
        self.tables = tables
        self.pictures = pictures
    }
}

/// A picture in a page: what it says it shows, and the heading it is the first picture under.
public struct LookupPicture: Equatable, Sendable {
    public var url: URL
    public var alt: String
    public var heading: String

    public init(url: URL, alt: String = "", heading: String = "") {
        self.url = url
        self.alt = alt
        self.heading = heading
    }
}

public enum LookupText {
    /// Fewer characters than this and a fetched page counts as unread.
    public static let thin = 800

    private static let maxHTML = 1_500_000
    /// How far into a page its title and meta tags are looked for.
    private static let maxHead = 200_000
    private static let maxFragment = 2_000
    private static let leastArticle = 1_500
    private static let maxSite = 40
    private static let maxDates = 40
    private static let maxTables = 40
    private static let maxRows = 200
    private static let maxPictures = 200
    private static let dropped = ["head", "script", "style", "noscript", "svg", "nav", "header", "footer", "aside", "form", "iframe"]
    /// Elements that start and end on their own line.
    private static let blocks: Set<String> = ["p", "li", "h1", "h2", "h3", "h4", "h5", "h6", "div", "tr", "section", "blockquote", "dd", "dt", "ul", "ol", "table"]

    // MARK: - Fetched HTML

    public static func page(fromHTML html: String, baseURL: URL) -> LookupPageContent {
        let source = String(html.prefix(maxHTML)) as NSString
        let head = source.substring(to: min(source.length, maxHead)) as NSString
        let title = elements(["title"], in: head, first: true).first.map(plain)
        var body = source
        for tag in dropped { body = removing(tag, from: body) }
        let site = meta("og:site_name", in: head).map { String(plain($0).prefix(maxSite)) }
        return LookupPageContent(
            title: title?.isEmpty == false ? title : nil,
            image: meta("og:image", in: head).flatMap { picture($0, baseURL: baseURL) },
            text: text(in: body), site: site?.isEmpty == false ? site : nil,
            date: date(in: source, head: head), tables: tables(in: body), pictures: pictures(in: body, baseURL: baseURL))
    }

    /// The article or main element when it holds real text, else the body; lists and headings kept.
    private static func text(in source: NSString) -> String {
        var body = source
        if let main = elements(["article", "main"], in: body, first: false).max(by: { $0.count < $1.count }), main.count > 2000 {
            body = main as NSString
        }
        return withoutComments(tidy(innerText: decoded(withoutTags(body, blockBreaks: true))))
    }

    /// `text` up to the count that opens its visitors' comments. A count near the top is a byline's.
    private static func withoutComments(_ text: String) -> String {
        let from = text.index(text.startIndex, offsetBy: leastArticle, limitedBy: text.endIndex) ?? text.endIndex
        guard let count = text.range(of: #"(?im)^(there (are|is) )?\d+ (comments?|responses|replies|thoughts)\b.{0,80}$|^leave a (comment|reply)\b.{0,30}$"#,
                                     options: .regularExpression, range: from..<text.endIndex) else { return text }
        return text[..<count.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The content of the first `<meta property="name">`.
    private static func meta(_ name: String, in head: NSString) -> String? {
        var cursor = 0
        while let open = find("<meta", in: head, from: cursor), let close = find(">", in: head, from: open.upperBound) {
            cursor = close.upperBound
            let tag = head.substring(with: NSRange(location: open.lowerBound, length: min(close.upperBound - open.lowerBound, maxFragment)))
            guard attribute("property", in: tag)?.lowercased() == name, let content = attribute("content", in: tag) else { continue }
            return decoded(content)
        }
        return nil
    }

    /// The value of a quoted attribute in one tag.
    private static func attribute(_ name: String, in tag: String) -> String? {
        guard let found = tag.range(of: "[\\s\"']\(name)\\s*=\\s*(\"[^\"]*\"|'[^']*')", options: [.regularExpression, .caseInsensitive]),
              // By scalar: an accent right after the quote makes one character of the two.
              case let part = tag[found].unicodeScalars.dropFirst(), let quote = part.firstIndex(where: { $0 == "\"" || $0 == "'" }) else { return nil }
        return String(String.UnicodeScalarView(part[part.index(after: quote)...].dropLast()))
    }

    /// `address` made whole, https only.
    private static func picture(_ address: String, baseURL: URL) -> URL? {
        guard let url = URL(string: address, relativeTo: baseURL)?.absoluteURL, url.scheme?.lowercased() == "https" else { return nil }
        return url
    }

    /// The newest day named by the page's own date fields that is not still to come.
    private static func date(in source: NSString, head: NSString) -> String? {
        var found = ["article:modified_time", "article:published_time", "og:updated_time"].compactMap { meta($0, in: head) }
        for key in ["\"dateModified\"", "\"datePublished\""] {
            var cursor = 0
            while found.count < maxDates, let at = find(key, in: source, from: cursor) {
                cursor = at.upperBound
                let near = source.substring(with: NSRange(location: cursor, length: min(40, source.length - cursor)))
                if let day = near.range(of: #"^\s*:\s*"20\d\d-\d\d-\d\d"#, options: .regularExpression) { found.append(String(near[day].suffix(10))) }
            }
        }
        let today = String(ISO8601DateFormatter().string(from: Date()).prefix(10))
        return found.map { String($0.prefix(10)) }
            .filter { $0.range(of: #"^20\d\d-\d\d-\d\d$"#, options: .regularExpression) != nil && $0 <= today }.max()
    }

    /// The page's tables with two rows or more.
    private static func tables(in body: NSString) -> [[[String]]] {
        elements(["table"], in: body, first: false).prefix(maxTables).compactMap { table in
            let rows = elements(["tr"], in: table as NSString, first: false).prefix(maxRows).map { row in
                elements(["td", "th"], in: row as NSString, first: false).map { cell in
                    // Tags become spaces: a cell's lines are only a `<br>` apart.
                    decoded(withoutTags(String(cell.prefix(maxFragment)) as NSString, blockBreaks: true)).replacingOccurrences(of: "\u{200C}", with: "")
                        .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
                }
            }
            return rows.count > 1 ? Array(rows) : nil
        }
    }

    /// The page's pictures in order. Only the first one after a heading carries that heading.
    private static func pictures(in body: NSString, baseURL: URL) -> [LookupPicture] {
        var found: [LookupPicture] = []
        var heading = ""
        var cursor = 0
        while found.count < maxPictures, let open = find("<", in: body, from: cursor), let close = find(">", in: body, from: open.upperBound) {
            cursor = close.upperBound
            let tag = body.substring(with: NSRange(location: open.lowerBound, length: min(close.upperBound - open.lowerBound, maxFragment)))
            let name = String(tag.dropFirst().prefix { $0.isLetter || $0.isNumber }).lowercased()
            if ["h1", "h2", "h3", "h4"].contains(name), let end = find("</\(name)>", in: body, from: cursor, within: maxFragment) {
                heading = plain(body.substring(with: NSRange(location: cursor, length: end.lowerBound - cursor)))
            } else if name == "img" {
                let sets = ["data-srcset", "srcset"].compactMap { attribute($0, in: tag)?.split(separator: " ").first.map(String.init) }
                let address = (["data-src", "data-lazy-src", "src"].compactMap { attribute($0, in: tag) } + sets).first { !$0.isEmpty && !$0.hasPrefix("data:") }
                guard let address, let url = picture(decoded(address), baseURL: baseURL), !isMark(url, tag: tag) else { continue }
                found.append(LookupPicture(url: url, alt: attribute("alt", in: tag).map(plain) ?? "", heading: heading))
                heading = ""
            }
        }
        return found
    }

    /// A logo, an icon or a tracking pixel.
    private static func isMark(_ url: URL, tag: String) -> Bool {
        let path = url.path.lowercased()
        if ["logo", "icon", "avatar", "pixel", "sprite", ".svg", ".gif"].contains(where: path.contains) { return true }
        return attribute("width", in: tag).flatMap(Int.init).map { $0 < 200 } ?? false
    }

    /// A fetched page's bytes as text: in the encoding its response named, else the one its own
    /// `<meta>` names, else UTF-8, with bytes that fit none replaced rather than the page lost.
    public static func text(of data: Data, encodingName: String?) -> String {
        if let name = encodingName, let text = decode(data, as: name) { return text }
        if let name = metaCharset(in: data), let text = decode(data, as: name) { return text }
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    private static func decode(_ data: Data, as name: String) -> String? {
        let known = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard known != kCFStringEncodingInvalidId else { return nil }
        let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(known))
        // The web reads a Latin-1 label as windows-1252, which leaves a few bytes undefined.
        if encoding == .isoLatin1 { return String(data: data, encoding: .windowsCP1252) ?? String(data: data, encoding: .isoLatin1) }
        return String(data: data, encoding: encoding)
    }

    /// The charset a page declares in its first 2 KB.
    private static func metaCharset(in data: Data) -> String? {
        let head = String(decoding: data.prefix(2048), as: UTF8.self)
        guard let re = try? NSRegularExpression(pattern: #"<meta[^>]*charset\s*=\s*["']?([A-Za-z0-9_:.\-]+)"#, options: .caseInsensitive),
              let match = re.firstMatch(in: head, range: NSRange(head.startIndex..., in: head)),
              let name = Range(match.range(at: 1), in: head) else { return nil }
        return String(head[name])
    }

    // MARK: - Fragments

    /// A title or snippet as one line of plain text.
    public static func plain(_ fragment: String) -> String {
        let text = decoded(withoutTags(String(fragment.prefix(maxFragment * 4)) as NSString, blockBreaks: false))
        return String(text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ").prefix(maxFragment))
    }

    /// A web view's innerText with its line breaks kept: a list of times stays a list.
    public static func tidy(innerText: String) -> String {
        innerText.components(separatedBy: .newlines)
            .map { $0.components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: " ") }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    public static func excerpt(_ text: String, characters: Int) -> String {
        String(text.prefix(characters))
    }

    /// `texts` cut to fit `characters` between them: a short one whole, and what it leaves
    /// shared evenly by the longer ones.
    public static func excerpts(_ texts: [String], characters: Int) -> [String] {
        var left = max(0, characters)
        var cut = texts
        let lengths = texts.map(\.count)
        for (done, index) in texts.indices.sorted(by: { lengths[$0] < lengths[$1] }).enumerated() {
            cut[index] = String(texts[index].prefix(left / (texts.count - done)))
            left -= cut[index].count
        }
        return cut
    }

    /// `text` with every straight double quote made a curly one. The system model, writing JSON,
    /// copied an inch mark (48" TV) unescaped: that ended its string and the whole answer.
    public static func curlyQuotes(_ text: String) -> String {
        guard text.contains("\"") else { return text }
        var out = ""
        var previous: Character = " "
        for character in text {
            let opens = previous.isWhitespace || "([{".contains(previous)
            out.append(character == "\"" ? (opens ? "\u{201C}" : "\u{201D}") : character)
            previous = character
        }
        return out
    }

    /// `text` with curly double quotes made straight, undoing `curlyQuotes` on what the model wrote.
    public static func straightQuotes(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{201C}", with: "\"").replacingOccurrences(of: "\u{201D}", with: "\"")
    }

    // MARK: - Scanning

    /// Where `needle` next occurs at or after `from`, case-insensitive.
    private static func find(_ needle: String, in text: NSString, from: Int, within: Int = .max) -> Range<Int>? {
        guard from < text.length else { return nil }
        let found = text.range(of: needle, options: .caseInsensitive, range: NSRange(location: from, length: min(within, text.length - from)))
        return found.location == NSNotFound ? nil : found.location..<(found.location + found.length)
    }

    /// The next opening tag of `name` at or after `from`: `<name` followed by a space, `>` or `/`.
    private static func opening(_ name: String, in text: NSString, from: Int) -> Range<Int>? {
        var cursor = from
        while let found = find("<" + name, in: text, from: cursor) {
            guard found.upperBound < text.length else { return nil }
            let next = text.character(at: found.upperBound)
            if next == 0x3E || next == 0x2F || next == 0x20 || next == 0x0A || next == 0x09 || next == 0x0D { return found }
            cursor = found.upperBound
        }
        return nil
    }

    /// `text` without every closed `name` element. One left open stays, as text.
    private static func removing(_ name: String, from text: NSString) -> NSString {
        let out = NSMutableString()
        var cursor = 0
        while let open = opening(name, in: text, from: cursor), let close = find("</\(name)>", in: text, from: open.upperBound) {
            out.append(text.substring(with: NSRange(location: cursor, length: open.lowerBound - cursor)))
            out.append(" ")
            cursor = close.upperBound
        }
        guard cursor > 0 else { return text }
        out.append(text.substring(from: cursor))
        return out
    }

    /// What sits inside each closed element named in `names`, in page order. An element ends at
    /// its own closing tag, and one left open is skipped. A name with nothing left ahead is never searched for again.
    private static func elements(_ names: [String], in text: NSString, first: Bool) -> [String] {
        var found: [String] = []
        var cursor = 0
        var ahead: [String: Range<Int>] = [:]
        var live = names
        while cursor < text.length {
            for name in live where ahead[name].map({ $0.lowerBound < cursor }) ?? true {
                ahead[name] = opening(name, in: text, from: cursor)
            }
            live.removeAll { ahead[$0] == nil }
            guard let (name, open) = live.compactMap({ name in ahead[name].map { (name, $0) } }).min(by: { $0.1.lowerBound < $1.1.lowerBound }),
                  let start = find(">", in: text, from: open.upperBound) else { break }
            guard let close = find("</\(name)>", in: text, from: start.upperBound) else {
                live.removeAll { $0 == name }
                continue
            }
            found.append(text.substring(with: NSRange(location: start.upperBound, length: close.lowerBound - start.upperBound)))
            if first { break }
            cursor = close.upperBound
        }
        return found
    }

    /// `text` with its tags gone. With `blockBreaks`, a block element's tags and a `<br>` become
    /// a line break and any other tag a space.
    private static func withoutTags(_ text: NSString, blockBreaks: Bool) -> String {
        let out = NSMutableString()
        var cursor = 0
        while let open = find("<", in: text, from: cursor) {
            guard let close = find(">", in: text, from: open.upperBound) else { break }
            out.append(text.substring(with: NSRange(location: cursor, length: open.lowerBound - cursor)))
            if blockBreaks {
                let inside = text.substring(with: NSRange(location: open.upperBound, length: min(close.lowerBound - open.upperBound, 12))).lowercased()
                let name = String(inside.drop { $0 == "/" }.prefix { $0.isLetter || $0.isNumber })
                out.append(name == "br" || blocks.contains(name) ? "\n" : " ")
            }
            cursor = close.upperBound
        }
        out.append(text.substring(from: cursor))
        return out as String
    }

    // MARK: - Character References

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "rsquo": "\u{2019}", "lsquo": "\u{2018}",
        "ldquo": "\u{201C}", "rdquo": "\u{201D}", "ndash": "\u{2013}", "mdash": "\u{2014}", "hellip": "\u{2026}",
        "copy": "\u{A9}", "reg": "\u{AE}", "trade": "\u{2122}", "middot": "\u{B7}", "bull": "\u{2022}", "deg": "\u{B0}",
        "zwnj": "", "euro": "\u{20AC}", "OElig": "\u{152}", "oelig": "\u{153}", "Scaron": "\u{160}", "scaron": "\u{161}",
    ].merging(latin) { first, _ in first }

    /// HTML's names for U+00C0 to U+00FF, in order.
    private static let latin = Dictionary(uniqueKeysWithValues: """
        Agrave Aacute Acirc Atilde Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml \
        ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN szlig \
        agrave aacute acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave iacute icirc iuml \
        eth ntilde ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc uuml yacute thorn yuml
        """.split(separator: " ").enumerated().map { (String($1), String(Unicode.Scalar(UInt8(0xC0 + $0)))) })

    /// Named and numeric character references; one it does not know is left as written.
    static func decoded(_ text: String) -> String {
        guard text.contains("&"), let re = try? NSRegularExpression(pattern: "&(#[xX][0-9a-fA-F]{1,6}|#[0-9]{1,7}|[a-zA-Z]{2,8});") else { return text }
        var out = ""
        var last = text.startIndex
        for match in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let whole = Range(match.range, in: text), let inner = Range(match.range(at: 1), in: text) else { continue }
            let name = String(text[inner])
            let value: String?
            if name.hasPrefix("#") {
                let digits = name.dropFirst()
                let code = digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
                value = code.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else {
                value = named[name]
            }
            out += text[last..<whole.lowerBound]
            out += value ?? String(text[whole])
            last = whole.upperBound
        }
        return out + text[last...]
    }
}
