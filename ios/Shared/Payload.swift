import Foundation

/// Builds the HTML fragment a fax carries (plan, "The payload"):
///
///     <article data-form="stamp" data-checks="reply">
///       <h1>Noodles</h1>
///       <p>Thursday at 12:30?</p>
///       <img src="photo:0" data-dither="atkinson" data-levels>
///     </article>
///
/// Each photo names its dithering method, and `data-levels` when its levels
/// are stretched (photo-dithering plan, "The payload").
/// Text is escaped. Blank lines split paragraphs; a single line break is a
/// `<br>`. A link goes in as text, since a payload may hold no URL attribute.
enum Payload {
    /// Stands for a line with nothing typed on it, so it still takes its place
    /// on the sheet: a word joiner, which has no width and is not trimmed as a space.
    static let blank = "\u{2060}"

    /// `photoCount` photos, each in the default style (Von B, options off).
    static func html(form: FaxForm, re: String?, message: String?, photoCount: Int) -> String {
        html(form: form, re: re, message: message, photos: Array(repeating: PhotoStyle(), count: max(0, photoCount)))
    }

    /// One `img` per entry of `photos`, `photo:0` first. `checks` are the
    /// check boxes ticked; only those the form has are written, in the
    /// form's order, as `data-checks="urgent reply"`. With `layer`, the photo
    /// after them is the drawing and stickers over the sheet, written last
    /// (docs/plans/2026-12-30-draw-and-stickers.md). The RE line and the
    /// message then take their place even with nothing typed, as they do where
    /// the fax is written: without them what is under the marks would move up.
    static func html(form: FaxForm, re: String?, message: String?, photos: [PhotoStyle], checks: Set<String> = [],
                     layer: Bool = false) -> String {
        var parts: [String] = []
        if let dataForm = form.dataForm {
            let on = form.checks.filter(checks.contains)
            let ticked = on.isEmpty ? "" : " data-checks=\"\(escape(on.joined(separator: " ")))\""
            parts.append("<article data-form=\"\(escape(dataForm))\"\(ticked)>")
        } else {
            parts.append("<article>")
        }
        let re = re?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !re.isEmpty {
            parts.append("<h1>\(escape(re))</h1>")
        } else if layer, form == .none || form.printsRE {
            parts.append("<h1>\(blank)</h1>")
        }
        let typed = paragraphs(message ?? "")
        for paragraph in typed.isEmpty && layer ? [blank] : typed {
            let lines = paragraph.components(separatedBy: "\n").map(escape)
            parts.append("<p>\(lines.joined(separator: "<br>"))</p>")
        }
        for (n, style) in photos.enumerated() {
            parts.append("<img src=\"photo:\(n)\"\(style.attributes)>")
        }
        if layer { parts.append("<img src=\"photo:\(photos.count)\" data-layer=\"\">") }
        parts.append("</article>")
        return parts.joined(separator: "\n")
    }

    static func paragraphs(_ text: String) -> [String] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var result: [String] = []
        var current: [String] = []
        for line in normalized.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if !current.isEmpty { result.append(current.joined(separator: "\n")) }
                current = []
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty { result.append(current.joined(separator: "\n")) }
        return result
    }

    /// Escapes text for an HTML element's content or a quoted attribute.
    static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for ch in s {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(ch)
            }
        }
        return out
    }

    /// Joins shared text and a shared URL into one message.
    static func message(text: String?, url: URL?) -> String {
        var pieces: [String] = []
        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pieces.append(text)
        }
        if let url {
            let s = url.absoluteString
            if !pieces.contains(where: { $0.contains(s) }) { pieces.append(s) }
        }
        return pieces.joined(separator: "\n\n")
    }
}
