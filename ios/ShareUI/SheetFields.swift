import CoreGraphics
import Foundation

/// Where a drawn sheet's editable parts are, in the sheet's own dots from its
/// top left: the message, the RE line, the check boxes and the recipient.
/// The compose sheet lays its inline fields over the drawn form from these.
/// The renderer page reports them (`script`) after it has drawn a form with
/// an empty message and a blank RE line.
struct SheetFields: Codable, Equatable, Sendable {
    struct Box: Codable, Equatable, Sendable {
        var x: Double
        var y: Double
        var w: Double
        var h: Double

        var maxY: Double { y + h }
    }

    /// How a slot's text is set, from the page's computed style.
    struct TextStyle: Codable, Equatable, Sendable {
        /// Font size and line height in dots.
        var size: Double
        var line: Double
        var weight: Int
        /// Roboto Mono; otherwise Roboto Flex.
        var mono: Bool
        /// The FxTerm strike (its pixel height) when the slot is set in
        /// FxTerm; then `size` is that height times a whole number.
        var pixel: Int?
        /// White text, on a black band.
        var white: Bool
        /// `left`, `center` or `right`.
        var align: String
        var upper: Bool

        /// The style for a machine `d` times the board's 384 dots wide.
        func scaled(by d: Double) -> TextStyle {
            var s = self
            s.size *= d
            s.line = (s.line * d).rounded()
            if let px = pixel, let cap = SheetFields.strikes.first(where: { $0.px == px })?.cap {
                let st = SheetFields.strike(cap: Double(cap) * (size / Double(px)).rounded(), dots: 384 * d)
                s.pixel = st.px
                s.size = Double(st.px * st.k)
            }
            return s
        }
    }

    struct Slot: Codable, Equatable, Sendable {
        var box: Box
        var style: TextStyle
    }

    struct Check: Codable, Equatable, Sendable {
        var name: String
        var label: String
        var box: Box
        var on: Bool
    }

    var width: Double
    var height: Double
    var message: Slot?
    /// Blank space under the message that the message fills before the sheet
    /// grows (a box with a minimum height), in dots.
    var slack: Double = 0
    var re: Slot?
    var checks: [Check] = []
    /// Each place the recipient's name or number prints.
    var to: [Box] = []

    /// FxTerm's strikes: pixel height and cap height in font pixels.
    static let strikes: [(px: Int, cap: Int)] = [(12, 8), (14, 10), (18, 12), (20, 13), (24, 15)]

    /// The strike and whole multiple whose cap is nearest `cap` board dots
    /// scaled to `dots`; on a tie, the smaller. As render.js `strikeFor`.
    static func strike(cap: Double, dots: Double) -> (px: Int, k: Int) {
        let want = cap * dots / 384
        var best = (px: 12, k: 1, off: Double.infinity, cap: 0)
        for k in 1...8 {
            for s in strikes {
                let got = s.cap * k
                let off = abs(Double(got) - want)
                if off < best.off - 1e-9 || (abs(off - best.off) < 1e-9 && got < best.cap) {
                    best = (s.px, k, off, got)
                }
            }
        }
        return (best.px, best.k)
    }

    /// The message as every sheet's base stylesheet sets it: FxTerm 14 on 20.
    static let messageStyle = TextStyle(size: 14, line: 20, weight: 400, mono: true, pixel: 14, white: false, align: "left", upper: false)
    /// An RE line in a sheet with no form: the message's `h1`, Roboto Flex 20 on 24.
    static let headingStyle = TextStyle(size: 20, line: 24, weight: 800, mono: false, white: false, align: "left", upper: true)
    /// The gap under that `h1`, and around each photo, in dots.
    static let headingGap = 12.0
    static let photoGap = 20.0

    /// The bare sheet of a self send: the content alone inside the sheet's
    /// padding (12 above, 8 at the sides, 20 below), for a machine `dots` wide.
    static func bare(dots: Int = 384) -> SheetFields {
        let d = Double(dots) / 384
        let top = (12 * d).rounded(), side = (8 * d).rounded(), bottom = (20 * d).rounded()
        return SheetFields(
            width: Double(dots), height: top + bottom,
            message: Slot(box: Box(x: side, y: top, w: Double(dots) - side * 2, h: 0), style: messageStyle.scaled(by: d)))
    }

    /// The row the sheet is cut at: everything above stays above the message.
    var cut: Double { min(max(0, message?.box.y ?? height), height) }

    /// The first row drawn under the message when the content typed and
    /// attached is `content` dots tall: the drawn (empty) message is skipped,
    /// and so is as much of the slack as the content has filled.
    func resume(content: Double) -> Double {
        guard let message else { return height }
        return min(height, message.box.maxY + min(max(0, slack), max(0, content)))
    }

    /// The sheet's height with `content` dots of message and photos in it.
    func height(content: Double) -> Double {
        cut + max(0, content) + (height - resume(content: content))
    }

    enum Part: Equatable, Sendable { case top, bottom }

    /// Which side of the message `box` is on, and its top within that part.
    /// A box under the message moves down with the content.
    func place(_ box: Box) -> (part: Part, y: Double) {
        guard let message, box.y >= message.box.maxY, box.y >= cut else { return (.top, box.y) }
        return (.bottom, box.y - message.box.maxY)
    }

    /// The row of dots drawn behind the message as it grows: black where the
    /// rows just above and just under the message are both black, so a box's
    /// side borders and a black band carry on down and lettering does not.
    /// `pixels` is the drawn sheet, a byte a dot, 0 for black.
    func fillRow(pixels: [UInt8], width: Int, height: Int) -> [UInt8]? {
        guard let message, width > 0, pixels.count >= width * height else { return nil }
        let above = Int(message.box.y.rounded()) - 1, under = Int(message.box.maxY.rounded())
        guard above >= 0, under < height else { return nil }
        var row = [UInt8](repeating: 255, count: width)
        var any = false
        for x in 0..<width where pixels[above * width + x] == 0 && pixels[under * width + x] == 0 {
            row[x] = 0
            any = true
        }
        return any ? row : nil
    }

    /// Reads what `script` returned.
    static func decode(_ json: String) -> SheetFields? {
        try? JSONDecoder().decode(SheetFields.self, from: Data(json.utf8))
    }

    /// Run in the renderer page after `render()`: the slots of the sheet just
    /// drawn, as JSON. An RE slot in a row is given the row's free width, and
    /// reads from the right when the row pushes its value there.
    static let script = """
    const sheet = document.getElementById("sheet");
    const box = (r) => ({ x: r.left, y: r.top, w: r.width, h: r.height });
    const style = (el) => {
      const s = getComputedStyle(el);
      const size = parseFloat(s.fontSize) || 13;
      return {
        size, line: parseFloat(s.lineHeight) || size * 1.2,
        weight: parseInt(s.fontWeight, 10) || 400,
        mono: /mono/i.test(s.fontFamily),
        pixel: Number((/FxTerm (\\d+)/.exec(s.fontFamily) || [])[1]) || undefined,
        white: /^rgba?\\(\\s*255,\\s*255,\\s*255/.test(s.color),
        align: ["center", "right", "end"].includes(s.textAlign) ? (s.textAlign === "center" ? "center" : "right") : "left",
        upper: s.textTransform === "uppercase",
      };
    };
    const inner = (el) => {
      const r = el.getBoundingClientRect(), s = getComputedStyle(el);
      return {
        left: r.left + parseFloat(s.borderLeftWidth) + parseFloat(s.paddingLeft),
        right: r.right - parseFloat(s.borderRightWidth) - parseFloat(s.paddingRight),
        bottom: r.bottom - parseFloat(s.borderBottomWidth) - parseFloat(s.paddingBottom),
      };
    };
    const out = { width: sheet.clientWidth, height: Math.ceil(sheet.getBoundingClientRect().height), slack: 0, checks: [], to: [] };
    const m = sheet.querySelector('[data-slot="message"]');
    if (m) {
      const r = m.getBoundingClientRect();
      out.message = { box: box(r), style: style(m) };
      const p = m.parentElement;
      if (p && p !== sheet && parseFloat(getComputedStyle(p).minHeight) > 0) out.slack = Math.max(0, inner(p).bottom - r.bottom);
    }
    const re = sheet.querySelector('[data-slot="re"]');
    if (re) {
      const r = re.getBoundingClientRect(), st = style(re);
      const p = re.parentElement, ps = getComputedStyle(p);
      let b = box(r);
      if (ps.display === "flex" && !ps.flexDirection.startsWith("column")) {
        const edge = inner(p), prev = re.previousElementSibling;
        const left = prev ? prev.getBoundingClientRect().right + (parseFloat(ps.columnGap) || 0) : edge.left;
        b = { x: left, y: r.top, w: Math.max(0, edge.right - left), h: r.height };
        if (ps.justifyContent === "space-between" && prev) st.align = "right";
      }
      out.re = { box: b, style: st };
    }
    for (const c of sheet.querySelectorAll("[data-check]")) {
      out.checks.push({ name: c.getAttribute("data-check"), label: c.textContent.trim().toUpperCase(),
        box: box(c.getBoundingClientRect()), on: c.classList.contains("on") });
    }
    for (const t of sheet.querySelectorAll('[data-text*="{to."], [data-fit*="{to."]')) {
      out.to.push(box((t.closest(".field, .trow, .row, .cell") || t).getBoundingClientRect()));
    }
    return JSON.stringify(out);
    """
}
