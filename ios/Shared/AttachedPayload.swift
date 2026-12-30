import Foundation

/// The payload of a fax that carries another: a cover's `article`, or an
/// empty one, then the attached fax and whatever was attached to it
/// (docs/plans/2026-12-29-forward-and-resend.md, "The payload, exactly").
///
/// The attached HTML came from someone else. It is read tag by tag and
/// written again from the allowlist (`server/src/allow.json`), every element
/// closed in its own article, so nothing in it reaches the next one or the
/// cover. What this writes, the server's filter leaves as it is. Android
/// builds the same bytes: docs/fixtures/forward has the cases both test.
enum AttachedPayload {
    /// `data-attached`: a received fax forwarded, or one's own sent again.
    enum Kind: String, Sendable {
        case forward, again
    }

    /// The sender's own sheet: one `article` from `Payload`, and how many
    /// photos it holds, `photo:0` first.
    struct Cover: Sendable, Equatable {
        var html: String
        var photos: Int
    }

    /// Where a photo of the payload comes from, by its index there.
    enum Photo: Sendable, Equatable {
        case cover(Int)
        case attached(Int)
    }

    struct Result: Sendable, Equatable {
        var html: String
        /// What `photo:0`, `photo:1`, … are, in order.
        var photos: [Photo]
        /// The attached faxes that print, each a page.
        var pages: Int
    }

    enum Failure: LocalizedError, Equatable {
        case coverTooLarge
        case attachedTooLarge

        var errorDescription: String? {
            switch self {
            case .coverTooLarge: "COVER OVER 16 KB"
            case .attachedTooLarge: "ATTACHED FAX OVER 16 KB"
            }
        }
    }

    /// The server's limits: bytes in one article, and articles in a payload.
    static let maxBytes = 16_384
    static let maxArticles = 4

    /// `transmission` is the attached fax's, as kept (`FaxSource`), with
    /// `photos` photos. `timeZone` is for the date in the line an older
    /// renderer prints.
    static func build(_ kind: Kind, transmission: [String: Any], photos: Int, cover: Cover?,
                      timeZone: TimeZone = .current) throws -> Result {
        var reader = Reader(html: transmission["html"] as? String ?? "", photos: photos)
        var articles = reader.read()
        articles[0].fields = fields(kind, transmission)
        // The oldest is the original and stays; those just before it go first.
        while articles.count > maxArticles - 1 { articles.remove(at: articles.count - 2) }

        var order: [Photo] = (0..<(cover?.photos ?? 0)).map(Photo.cover)
        var number: [Int: Int] = [:]
        var html = cover?.html ?? "<article></article>"
        guard html.utf8.count <= maxBytes else { throw Failure.coverTooLarge }
        for article in articles {
            var out = "<article\(article.attributes)>"
            out += "<p data-fallback=\"\">\(encode(article.fallback(timeZone: timeZone)))</p>"
            for piece in article.pieces {
                switch piece {
                case .markup(let s): out += s
                case .photo(let old, let style):
                    let n = number[old] ?? order.count
                    if number[old] == nil {
                        number[old] = n
                        order.append(.attached(old))
                    }
                    out += "<img src=\"photo:\(n)\"\(style)>"
                }
            }
            out += "</article>"
            guard out.utf8.count <= maxBytes else { throw Failure.attachedTooLarge }
            html += out
        }
        return Result(html: html, photos: order, pages: articles.filter(\.prints).count)
    }

    // MARK: An article

    private struct Article {
        enum Piece {
            case markup(String)
            /// A photo by its number in the attached fax, and its other attributes.
            case photo(Int, String)
        }

        var form: String?
        var checks: [String] = []
        /// The `attached` attributes, by name.
        var fields: [String: String] = [:]
        var pieces: [Piece] = []
        /// Text or an image in it.
        var hasInk = false

        /// An article with no form and nothing in it is not drawn.
        var prints: Bool { form != nil || hasInk }

        /// In the order the server's filter writes them.
        var attributes: String {
            var out = " data-attached=\"\(fields["data-attached"] ?? "")\""
            if let form { out += " data-form=\"\(form)\"" }
            if !checks.isEmpty { out += " data-checks=\"\(checks.joined(separator: " "))\"" }
            for (name, _) in patterns.dropFirst() {
                if let value = fields[name] { out += " \(name)=\"\(encode(value))\"" }
            }
            return out
        }

        /// What a renderer from before attached faxes prints over this one.
        func fallback(timeZone: TimeZone) -> String {
            let from = (fields["data-from"]?.uppercased() ?? fields["data-from-number"]).map { "FROM \($0)" }
            let date = fields["data-date"].flatMap { AttachedPayload.printed($0, timeZone: timeZone) }
            let said = [from, date, fields["data-ref"]].compactMap { $0 }
            let what = fields["data-attached"] == Kind.again.rawValue ? "FAX SENT AGAIN." : "FORWARDED FAX."
            return said.isEmpty ? what : "\(what) \(said.joined(separator: ", "))."
        }
    }

    // MARK: Fields

    /// `attached` in allow.json: a value that does not match is left out.
    /// The number's takes masked ones only.
    static let patterns: [(String, String)] = [
        ("data-attached", #"^(?:forward|again)$"#),
        ("data-from", name),
        ("data-from-number", number),
        ("data-from-handle", handle),
        ("data-to", name),
        ("data-to-number", number),
        ("data-to-handle", handle),
        ("data-date", #"^[0-9]{4}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12][0-9]|3[01])T(?:[01][0-9]|2[0-3]):[0-5][0-9](?::[0-5][0-9](?:\.[0-9]{1,9})?)?(?:Z|[+-][0-9]{2}:[0-9]{2})$"#),
        ("data-ref", #"^FX-[0-9]{6,12}$"#),
        ("data-self", "^$"),
    ]
    private static let name = #"^(?=\S)(?=.*\S$)[^\u0000-\u001f\u007f]{1,96}$"#
    private static let number = #"^(?:\+[1-9][0-9]{2}\*{1,8}[0-9]{4}|\+[1-9][0-9]{6}|[^@\s]\*{3}@[a-z0-9.-]{1,253}|~[0-9A-HJKMNP-TV-Z]{10}|FACSIMILE\.FYI)$"#
    private static let handle = "^[0-9A-HJKMNP-TV-Z]{10}$"
    private static let namePattern = "^[a-z0-9][a-z0-9-]{0,31}$"
    private static let maxChecks = 16

    /// The whole of `value` matches: `$` alone also matches before a last line break.
    private static func matches(_ value: String, _ pattern: String) -> Bool {
        guard let r = value.range(of: pattern, options: .regularExpression) else { return false }
        return r == value.startIndex..<value.endIndex
    }

    /// The attached fax's own fields, from its transmission.
    private static func fields(_ kind: Kind, _ t: [String: Any]) -> [String: String] {
        let from = t["from"] as? [String: Any] ?? [:], to = t["to"] as? [String: Any] ?? [:]
        var all: [String: String] = ["data-attached": kind.rawValue]
        all["data-from"] = (from["name"] as? String).map(line)
        all["data-from-number"] = from["number"] as? String
        all["data-from-handle"] = from["handle"] as? String
        all["data-to"] = (to["name"] as? String).map(line)
        all["data-to-number"] = to["number"] as? String
        all["data-to-handle"] = to["handle"] as? String
        all["data-date"] = t["date"] as? String
        all["data-ref"] = t["ref"] as? String
        if t["self"] as? Bool == true { all["data-self"] = "" }
        return valid(all)
    }

    private static func valid(_ all: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for (name, pattern) in patterns {
            if let value = all[name], matches(value, pattern) { out[name] = value }
        }
        return out
    }

    /// A name on one line, 96 characters (code points) at most, so a long
    /// contact's name is cut and not lost.
    private static func line(_ name: String) -> String {
        let flat = String(String.UnicodeScalarView(name.unicodeScalars.map { $0.value < 0x20 || $0.value == 0x7F ? " " : $0 }))
        let cut = flat.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.prefix(96)
        return String(String.UnicodeScalarView(cut)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let months = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]

    /// `data-date` as a sheet prints it, `12 DEC 2026 09:14`; nil for a day
    /// that does not exist.
    private static func printed(_ date: String, timeZone: TimeZone) -> String? {
        let digits = date.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard digits.count >= 5 else { return nil }
        var seconds = 0
        if !date.hasSuffix("Z") {
            let zone = date.suffix(6)
            let parts = zone.dropFirst().split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2 else { return nil }
            seconds = (parts[0] * 60 + parts[1]) * 60 * (zone.hasPrefix("-") ? -1 : 1)
        }
        guard let zone = TimeZone(secondsFromGMT: seconds) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = DateComponents(year: digits[0], month: digits[1], day: digits[2], hour: digits[3], minute: digits[4])
        guard parts.isValidDate(in: calendar), let at = calendar.date(from: parts) else { return nil }
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: at)
        guard let y = c.year, let m = c.month, let d = c.day, let h = c.hour, let n = c.minute else { return nil }
        func two(_ v: Int) -> String { v < 10 ? "0\(v)" : "\(v)" }
        return "\(two(d)) \(months[m - 1]) \(y) \(two(h)):\(two(n))"
    }

    // MARK: Text

    /// As the server's filter writes a value back.
    private static func encode(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static let entities: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}"]

    /// The references the server's filter knows; any other stays as written.
    private static func decode(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = "", rest = Substring(s)
        while let r = rest.range(of: #"&(?:#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z]+);"#, options: .regularExpression) {
            out += rest[..<r.lowerBound]
            let whole = String(rest[r]), ref = whole.dropFirst().dropLast()
            if ref.hasPrefix("#") {
                let hex = ref.dropFirst().first == "x" || ref.dropFirst().first == "X"
                let n = hex ? UInt32(ref.dropFirst(2), radix: 16) : UInt32(ref.dropFirst())
                let scalar = n.flatMap { $0 == 0 ? nil : Unicode.Scalar($0) } ?? "\u{FFFD}"
                out.unicodeScalars.append(scalar)
            } else {
                out += entities[String(ref)] ?? whole
            }
            rest = rest[r.upperBound...]
        }
        return out + rest
    }

    // MARK: Reading

    /// Reads a payload into its articles: the sender's own sheet, then each
    /// attached one. It keeps an open-element stack as an HTML parser does,
    /// far enough that what it writes parses back to the same sheet:
    ///
    /// - A block closes an open `p`; an `li`, `tr`, `td` or `th` the one before it.
    /// - An end tag closes what is open inside its element, and is dropped
    ///   when there is none. A table's cell is not closed from inside.
    /// - An `article` counts when nothing is open around it. Any other is
    ///   unwrapped, and what is outside the attached ones is the first's.
    private struct Reader {
        private struct Open {
            var tag: String
            /// False for an article: its tags are written by `build`.
            var written = true
            /// The line for an older renderer: left out with what is in it.
            var muted = false
        }

        private static let elements: Set<String> = [
            "article", "h1", "h2", "h3", "p", "br", "hr", "b", "strong", "i", "em", "u", "s", "small", "ul", "ol", "li",
            "blockquote", "pre", "code", "table", "tr", "th", "td", "img",
        ]
        private static let void: Set<String> = ["br", "hr", "img"]
        /// Left out with their content.
        private static let dropped: Set<String> = [
            "script", "style", "template", "svg", "math", "iframe", "frameset", "object", "applet", "noscript", "noembed",
            "noframes", "xmp", "plaintext", "textarea", "title", "head", "select", "option", "video", "audio", "canvas", "map",
            "button", "form",
        ]
        private static let closesP: Set<String> = ["article", "h1", "h2", "h3", "p", "hr", "ul", "ol", "li", "blockquote", "pre"]
        private static let headings: Set<String> = ["h1", "h2", "h3"]
        private static let cells: Set<String> = ["td", "th"]
        private static let scope: Set<String> = ["table", "td", "th"]
        private static let dither: Set<String> = Set(["atkinson", "dbs", "floyd-steinberg", "bayer", "halftone", "threshold", "von-b"])

        private let bytes: [UInt8]
        private let photos: Int
        private var at = 0
        private var articles = [Article()]
        /// The article being read, and whether the first has been met.
        private var current = 0
        private var seen = false
        private var stack: [Open] = []

        init(html: String, photos: Int) {
            bytes = Array(html.utf8)
            self.photos = photos
        }

        mutating func read() -> [Article] {
            var text = at
            while at < bytes.count {
                guard bytes[at] == UInt8(ascii: "<"), at + 1 < bytes.count else { at += 1; continue }
                let next = bytes[at + 1]
                let closes = next == UInt8(ascii: "/")
                let letter = closes ? at + 2 : at + 1
                if letter < bytes.count, Self.isLetter(bytes[letter]) {
                    write(text: text..<at)
                    at = letter
                    guard let tag = tag() else { text = bytes.count; at = text; break }
                    if closes { end(tag.name) } else { start(tag.name, tag.attributes) }
                    text = at
                } else if closes && letter < bytes.count || next == UInt8(ascii: "!") || next == UInt8(ascii: "?") {
                    write(text: text..<at)
                    skipComment()
                    text = at
                } else {
                    at += 1
                }
            }
            write(text: text..<bytes.count)
            close(to: 0)
            return articles
        }

        // MARK: Tags

        private mutating func start(_ tag: String, _ attributes: [String: String]) {
            if Self.dropped.contains(tag) { return skip(past: tag) }
            guard Self.elements.contains(tag) else { return }
            if Self.closesP.contains(tag) { close(["p"], within: Self.scope) }
            if Self.headings.contains(tag), let top = stack.last, Self.headings.contains(top.tag) { close(to: stack.count - 1) }
            if tag == "li" { close(["li"], within: Self.scope.union(["ul", "ol", "blockquote"])) }
            if tag == "tr" { close(["tr"], within: ["table"]) }
            if Self.cells.contains(tag) { close(Self.cells, within: ["table", "tr"]) }

            switch tag {
            case "article":
                if stack.isEmpty { open(attributes) }
                stack.append(Open(tag: tag, written: false))
            case "img":
                guard !isMuted, let n = photo(attributes["src"] ?? "") else { return }
                var style = ""
                if let d = attributes["data-dither"], Self.dither.contains(d) { style += " data-dither=\"\(d)\"" }
                for flag in ["data-levels", "data-contrast", "data-layer"] where attributes[flag] != nil { style += " \(flag)=\"\"" }
                articles[current].pieces.append(.photo(n, style))
                articles[current].hasInk = true
            default:
                let line = tag == "p" && attributes["data-fallback"] != nil && current > 0 && stack.count == 1
                if !line { write(markup: "<\(tag)\(Self.classes(attributes))>") }
                if !Self.void.contains(tag) { stack.append(Open(tag: tag, written: !line, muted: line)) }
            }
        }

        private mutating func end(_ tag: String) {
            guard Self.elements.contains(tag), !Self.void.contains(tag) else { return }
            close([tag], within: Self.scope.contains(tag) || tag == "tr" ? ["table"] : Self.scope)
        }

        /// An `article` with nothing open around it: the first is the
        /// sender's own sheet; a later one is attached when it says so.
        private mutating func open(_ attributes: [String: String]) {
            if seen {
                let fields = valid(attributes.mapValues(decode))
                guard fields["data-attached"] != nil, articles.count < maxArticles else { return }
                articles.append(Article(fields: fields))
                current = articles.count - 1
            }
            seen = true
            if let form = attributes["data-form"], matches(form, namePattern) { articles[current].form = form }
            articles[current].checks = Array((attributes["data-checks"] ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
                .filter { matches($0, namePattern) }.prefix(maxChecks))
        }

        /// Closes the innermost open element of `tags`, and what is in it,
        /// unless one of `barriers` is met first.
        private mutating func close(_ tags: Set<String>, within barriers: Set<String>) {
            for i in stack.indices.reversed() {
                if tags.contains(stack[i].tag) { return close(to: i) }
                if barriers.contains(stack[i].tag) { return }
            }
        }

        private mutating func close(to depth: Int) {
            while stack.count > depth {
                let e = stack.removeLast()
                if e.written { write(markup: "</\(e.tag)>") }
            }
            // Outside an attached fax is the sender's own sheet again.
            if stack.isEmpty { current = 0 }
        }

        // MARK: Writing

        private var isMuted: Bool { stack.contains(where: \.muted) }

        private mutating func write(markup: String) {
            if !isMuted { articles[current].pieces.append(.markup(markup)) }
        }

        /// Text as it was, but for a `<` that began no tag: with something
        /// left out beside it, it could begin one.
        private mutating func write(text range: Range<Int>) {
            guard !range.isEmpty, !isMuted else { return }
            let text = String(decoding: bytes[range], as: UTF8.self)
            write(markup: text.replacingOccurrences(of: "<", with: "&lt;"))
            if !decode(text).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { articles[current].hasInk = true }
        }

        private static func classes(_ attributes: [String: String]) -> String {
            var kept: [Substring] = []
            for c in (attributes["class"] ?? "").split(whereSeparator: \.isWhitespace)
                where (c == "center" || c == "right") && !kept.contains(c) { kept.append(c) }
            return kept.isEmpty ? "" : " class=\"\(kept.joined(separator: " "))\""
        }

        /// `photo:3`'s 3, when the fax has it.
        private func photo(_ src: String) -> Int? {
            guard matches(src, "^photo:[0-9]{1,2}$"), let n = Int(src.dropFirst(6)), n < photos else { return nil }
            return n
        }

        // MARK: Tokens

        private static func isLetter(_ b: UInt8) -> Bool { (b | 0x20) >= 0x61 && (b | 0x20) <= 0x7A }
        private static func isSpace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0C || b == 0x0D }

        /// The tag whose name starts at `at`, which moves past its `>`; nil
        /// when the text ends first.
        private mutating func tag() -> (name: String, attributes: [String: String])? {
            let slash = UInt8(ascii: "/"), gt = UInt8(ascii: ">"), equals = UInt8(ascii: "=")
            func string(_ r: Range<Int>) -> String { String(decoding: bytes[r], as: UTF8.self) }
            var from = at
            while at < bytes.count, !Self.isSpace(bytes[at]), bytes[at] != slash, bytes[at] != gt { at += 1 }
            let name = string(from..<at).lowercased()
            var attributes: [String: String] = [:]
            while true {
                while at < bytes.count, Self.isSpace(bytes[at]) || bytes[at] == slash { at += 1 }
                guard at < bytes.count else { return nil }
                if bytes[at] == gt { at += 1; return (name, attributes) }
                from = at
                at += 1 // A name may begin with `=`.
                while at < bytes.count, !Self.isSpace(bytes[at]), bytes[at] != slash, bytes[at] != gt, bytes[at] != equals { at += 1 }
                let key = string(from..<at).lowercased()
                while at < bytes.count, Self.isSpace(bytes[at]) { at += 1 }
                var value = ""
                if at < bytes.count, bytes[at] == equals {
                    at += 1
                    while at < bytes.count, Self.isSpace(bytes[at]) { at += 1 }
                    guard at < bytes.count else { return nil }
                    let quote = bytes[at]
                    if quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") {
                        at += 1
                        from = at
                        while at < bytes.count, bytes[at] != quote { at += 1 }
                        guard at < bytes.count else { return nil }
                        value = string(from..<at)
                        at += 1
                    } else {
                        from = at
                        while at < bytes.count, !Self.isSpace(bytes[at]), bytes[at] != gt { at += 1 }
                        value = string(from..<at)
                    }
                }
                if attributes[key] == nil { attributes[key] = value }
            }
        }

        /// Past a comment, or anything else that starts `<!`, `<?` or `</`.
        private mutating func skipComment() {
            let rest = bytes[at...]
            if rest.starts(with: Array("<!--".utf8)) {
                // `<!-->` and `<!--->` are whole comments.
                at += 2
                let end = Array("-->".utf8)
                while at < bytes.count, !bytes[at...].starts(with: end) { at += 1 }
                at = min(bytes.count, at + 3)
            } else {
                while at < bytes.count, bytes[at] != UInt8(ascii: ">") { at += 1 }
                at = min(bytes.count, at + 1)
            }
        }

        /// Past the end tag of a dropped element, or to the end without one.
        private mutating func skip(past tag: String) {
            let name = Array(tag.utf8)
            while at < bytes.count {
                let after = at + 2 + name.count
                if bytes[at] == UInt8(ascii: "<"), after <= bytes.count, bytes[at + 1] == UInt8(ascii: "/"),
                   zip(bytes[(at + 2)..<after], name).allSatisfy({ $0 | 0x20 == $1 }),
                   after == bytes.count || !Self.isLetter(bytes[after]) {
                    while at < bytes.count, bytes[at] != UInt8(ascii: ">") { at += 1 }
                    at = min(bytes.count, at + 1)
                    return
                }
                at += 1
            }
        }
    }
}
