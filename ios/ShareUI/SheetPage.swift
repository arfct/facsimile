import CoreText
import SwiftUI
import UIKit

/// A field typed in on the sheet, on the page of one form. Each page has its
/// own, so focus never lands on a page that is off screen.
enum ComposeField: Hashable {
    case re(FaxForm)
    case message(FaxForm)
}

/// The renderer's typefaces, for the fields set over a drawn sheet.
@MainActor
enum SheetFont {
    /// Registers the bundled Roboto Mono, Roboto Flex, Integer Roboto Flex and Integer
    /// Roboto Flex Compact once. False when any is missing; the fields then use the
    /// system's faces.
    static let registered: Bool = {
        guard let folder = RendererPackage.bundledFolder?.appendingPathComponent("fonts") else { return false }
        var all = true
        for name in ["RobotoMono", "RobotoFlex", "IntegerRobotoFlex-VF", "IntegerRobotoFlexCompact-VF"] {
            let url = folder.appendingPathComponent("\(name).woff2") as CFURL
            var error: Unmanaged<CFError>?
            if !CTFontManagerRegisterFontsForURL(url, .process, &error) {
                let code = error.map { CFErrorGetCode($0.takeRetainedValue()) } ?? 0
                // Registered already, by an earlier sheet of this process.
                if code != CTFontManagerError.alreadyRegistered.rawValue {
                    Log.share.error("Font \(name, privacy: .public) not registered: \(code)")
                    all = false
                }
            }
        }
        return all
    }()

    /// `style` at `scale` points a dot.
    static func font(_ style: SheetFields.TextStyle, scale: CGFloat) -> UIFont {
        let size = max(1, style.size * scale)
        let weight = UIFont.Weight(css: style.weight)
        guard registered else {
            return style.mono ? .monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
        }
        // The `wght` and `opsz` axes of the variable faces.
        let wght = 0x7767_6874
        let opsz = 0x6F70_737A
        if let px = style.pixel {
            // The drawing for a size is picked by `opsz` set to that size in
            // dots, whatever the points on screen; Bold is `wght` 700.
            let descriptor = UIFontDescriptor(fontAttributes: [
                .family: "Integer Roboto Flex",
                UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [opsz: px, wght: style.weight],
            ])
            return UIFont(descriptor: descriptor, size: size)
        }
        let descriptor = UIFontDescriptor(fontAttributes: [
            .family: style.mono ? "Roboto Mono" : "Roboto Flex",
            UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [wght: style.weight],
        ])
        return UIFont(descriptor: descriptor, size: size)
    }
}

private extension UIFont.Weight {
    init(css: Int) {
        switch css {
        case ..<350: self = .light
        case ..<450: self = .regular
        case ..<550: self = .medium
        case ..<650: self = .semibold
        case ..<750: self = .bold
        case ..<850: self = .heavy
        default: self = .black
        }
    }
}

/// One sheet as it prints, at the paper's width, with its fields in it: the
/// drawn form above the message, the message typed in place, each photo
/// under it in its printed dots, then the rest of the form. Typing and
/// attaching lengthen the paper; the form under the message moves down.
struct SheetPage: View {
    @Bindable var composer: Composer
    var previews: CoverPreviews
    var form: FaxForm
    var sheet: CoverSheet?
    var failed = false
    /// The page's width, in points: the paper is centred in it.
    var pageWidth: CGFloat
    var focus: FocusState<ComposeField?>.Binding
    var onTo: () -> Void
    var onOpenPhoto: (Int, SharedContent.Photo) -> Void
    var onCropPhoto: (Int, SharedContent.Photo) -> Void = { _, _ in }

    /// The typed and attached content's height, in points.
    @State private var contentHeight: CGFloat = 0
    @State private var scroll = ScrollPosition(edge: .top)
    /// The paper's height, and what is showing of the scrolled page, in points.
    @State private var paperHeight: CGFloat = 0
    @State private var showing = Showing()
    @Environment(\.displayScale) private var displayScale

    private struct Showing: Equatable {
        var top: CGFloat = 0
        var bottom: CGFloat = 0
    }

    /// The space over the paper and under it.
    private static let headroom: CGFloat = 16

    /// The least space either side of the paper, in points.
    static let margin: CGFloat = 8

    /// The paper's width in a page `width` wide, whatever its dots: the room
    /// inside a margin either side, from 160 to 768 points, in whole device
    /// pixels.
    static func paperWidth(in width: CGFloat, displayScale: CGFloat) -> CGFloat {
        max(160, DotScale.whole(min(width - 2 * margin, 768), displayScale: displayScale))
    }

    private var paperWidth: CGFloat {
        Self.paperWidth(in: pageWidth, displayScale: displayScale)
    }

    private var isCurrent: Bool { composer.isSelf || composer.form == form }
    private var editable: Bool { composer.state == .editing || isFailed }
    private var isFailed: Bool {
        if case .failed = composer.state { return true }
        return false
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: 0) {
                MarkedPaper(composer: composer, width: paperWidth, enabled: isCurrent && editable) {
                    if let sheet {
                        paper(sheet)
                    } else {
                        placeholder
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { paperHeight = $0; keepMiddle() }
                // The attached fax prints on under the cover, locked.
                if composer.attachment != nil {
                    AttachedPaper(previews: previews, width: paperWidth)
                }
            }
            .compositingGroup()
            .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
            // Centred on a whole device pixel.
            .padding(.leading, DotScale.inset(centring: paperWidth, in: pageWidth, displayScale: displayScale))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, Self.headroom)
        }
        .scrollPosition($scroll)
        .onScrollGeometryChange(for: Showing.self) { g in
            // The container is what is left inside the insets.
            Showing(top: g.contentOffset.y + g.contentInsets.top, bottom: g.contentOffset.y + g.contentInsets.top + g.containerSize.height)
        } action: { _, new in
            showing = new
            keepMiddle()
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color(.systemGroupedBackground))
        // Only the page shown is read out and reached by its labels.
        .accessibilityHidden(!isCurrent)
        #if DEBUG
        .task { await debugScroll() }
        #endif
    }

    /// Where a sticker is put on: the middle of the paper showing.
    private func keepMiddle() {
        let top = min(max(0, showing.top - Self.headroom), paperHeight)
        let bottom = max(top, min(showing.bottom - Self.headroom, paperHeight))
        composer.middles[form] = CGPoint(x: 0.5, y: (top + bottom) / 2 / paperWidth)
    }

    #if DEBUG
    /// `FACSIMILE_COMPOSE_SCROLL=bottom` scrolls the page shown to its end,
    /// for a screenshot of what is appended.
    private func debugScroll() async {
        guard isCurrent, ProcessInfo.processInfo.environment["FACSIMILE_COMPOSE_SCROLL"] == "bottom" else { return }
        try? await Task.sleep(for: .seconds(4))
        scroll.scrollTo(edge: .bottom)
    }
    #endif

    private var placeholder: some View {
        ZStack {
            Color.white
            if failed {
                Text("FORM NOT DRAWN").font(.footnote.monospaced()).foregroundStyle(.black)
            } else {
                ProgressView().tint(.black)
            }
        }
        .frame(width: paperWidth, height: paperWidth * 1.1)
    }

    private func paper(_ sheet: CoverSheet) -> some View {
        let fields = sheet.fields
        let s = paperWidth / max(1, fields.width)
        let content = Double(contentHeight / s)
        let resume = fields.resume(content: content)
        let below = fields.height - (fields.message?.box.maxY ?? fields.height)
        return VStack(spacing: 0) {
            if fields.cut > 0 {
                drawn(sheet.top, height: fields.cut * s)
                    .overlay(alignment: .topLeading) { overlays(fields, part: .top, scale: s) }
            }
            if let message = fields.message {
                contentColumn(message, scale: s)
                    .background(alignment: .top) {
                        if let beside = sheet.beside { drawn(beside, height: message.box.h * s) }
                    }
                    .background { fill(sheet) }
            }
            if below > 0 {
                drawn(sheet.bottom, height: below * s)
                    .overlay(alignment: .topLeading) { overlays(fields, part: .bottom, scale: s) }
                    .frame(height: max(0, (fields.height - resume) * s), alignment: .bottom)
                    .clipped()
            }
        }
        .frame(width: paperWidth)
        .background(Color.white)
        .environment(\.colorScheme, .light)
    }

    /// A drawn part of the form, `height` points tall; a bitmap is as tall as
    /// its rows, so each of its dots stays square.
    @ViewBuilder private func drawn(_ image: UIImage?, height: CGFloat) -> some View {
        if let image {
            let rows = image.size.height * image.scale
            let width = image.size.width * image.scale
            Image(uiImage: image).resizable().interpolation(.high)
                .frame(width: paperWidth, height: width > 0 ? rows * paperWidth / width : height)
                .accessibilityHidden(true)
        } else {
            Color.white.frame(width: paperWidth, height: height)
        }
    }

    @ViewBuilder private func fill(_ sheet: CoverSheet) -> some View {
        if let fill = sheet.fill {
            Image(uiImage: fill).resizable().interpolation(.high).accessibilityHidden(true)
        } else {
            Color.white
        }
    }

    // MARK: The message, and what is appended under it

    private func contentColumn(_ message: SheetFields.Slot, scale s: CGFloat) -> some View {
        let fields = sheet?.fields
        // A sheet with no form prints the RE line as the message's heading.
        let heading = fields?.re == nil && (form == .none || composer.isSelf)
        let width = fields?.width ?? Double(previews.dots)
        let gap = SheetFields.photoGap * width / 384 * s
        return VStack(alignment: .leading, spacing: gap) {
            if heading {
                reField(SheetFields.headingStyle.scaled(by: width / 384), scale: s)
            }
            SheetText(placeholder: "MESSAGE", text: $composer.typed, style: message.style, scale: s, multiline: true)
                .focused(focus, equals: .message(form))
                .disabled(!editable)
                .accessibilityLabel("MESSAGE")
                .clipped()
            ForEach(Array(composer.content.photos.enumerated()), id: \.element.id) { index, photo in
                // A photo prints the sheet's full width, outside the message's indent.
                SheetPhoto(photo: photo, index: index, dots: previews.dots(of: photo), width: Int(width.rounded()), scale: s,
                           onOpen: { onOpenPhoto(index, photo) }, onCrop: { onCropPhoto(index, photo) },
                           onRemove: { composer.removePhoto(at: index) })
                    .padding(.leading, -message.box.x * s)
            }
        }
        .frame(width: message.box.w * s, alignment: .leading)
        // The gap under the last photo prints too.
        .padding(.bottom, composer.content.photos.isEmpty ? 0 : gap)
        .padding(.leading, message.box.x * s)
        .frame(width: paperWidth, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { if editable { focus.wrappedValue = .message(form) } }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
    }

    private func reField(_ style: SheetFields.TextStyle, scale s: CGFloat) -> some View {
        SheetText(placeholder: "RE", text: $composer.re, style: style, scale: s, multiline: false)
            .textInputAutocapitalization(.characters)
            // A hardware keyboard and a paste ignore the capitals asked for.
            // The line is set in capitals once typing in it ends: changing
            // it under the keyboard loses keystrokes.
            .onChange(of: focus.wrappedValue) { old, new in
                if old == .re(form), new != old, composer.re != composer.re.uppercased() {
                    composer.re = composer.re.uppercased()
                }
            }
            .focused(focus, equals: .re(form))
            .disabled(!editable)
            .accessibilityLabel("RE")
    }

    // MARK: What is set over the drawn form

    @ViewBuilder private func overlays(_ fields: SheetFields, part: SheetFields.Part, scale s: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(Array(fields.to.enumerated()), id: \.offset) { i, box in
                let at = fields.place(box)
                if at.part == part {
                    Button(action: onTo) {
                        ZStack(alignment: .trailing) {
                            Color.clear
                            if composer.recipient == nil, i == 0 {
                                Text("CHOOSE")
                                    .font(.system(size: max(9, 11 * s), weight: .semibold, design: .monospaced))
                                    .padding(.horizontal, 4 * s)
                                    .foregroundStyle(.tint)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(width: box.w * s, height: max(box.h * s, 28))
                    .offset(x: box.x * s, y: at.y * s - max(0, 28 - box.h * s) / 2)
                    .disabled(!editable)
                    // The TO row above the sheet is the one read out.
                    .accessibilityHidden(true)
                }
            }
            if let re = fields.re, fields.place(re.box).part == part {
                let at = fields.place(re.box)
                let height = max(re.box.h, re.style.line) * s
                reField(re.style, scale: s)
                    .frame(width: max(40, re.box.w * s), height: height)
                    .offset(x: re.box.x * s, y: at.y * s)
            }
            ForEach(fields.checks, id: \.name) { check in
                let at = fields.place(check.box)
                if at.part == part {
                    let on = composer.checks.contains(check.name)
                    // The hit area is at least 30 points tall, around the printed box and its label.
                    let height = max(check.box.h * s, 30)
                    Button { composer.toggle(check: check.name) } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(width: check.box.w * s, height: height)
                    .offset(x: check.box.x * s, y: at.y * s - (height - check.box.h * s) / 2)
                    .disabled(!editable)
                    .accessibilityLabel(check.label.isEmpty ? check.name.uppercased() : check.label)
                    .accessibilityValue(on ? "TICKED" : "NOT TICKED")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
    }
}

/// A text field set as the sheet prints it: the slot's face, size, weight
/// and line height, black on the paper (white on a black band).
private struct SheetText: View {
    var placeholder: String
    @Binding var text: String
    var style: SheetFields.TextStyle
    var scale: CGFloat
    var multiline: Bool

    var body: some View {
        let font = SheetFont.font(style, scale: scale)
        // A line box centres its text: half the leading goes above the first line.
        let leading = max(0, style.line * scale - font.lineHeight)
        let ink: Color = style.white ? .white : .black
        Group {
            if multiline {
                TextField("", text: $text, prompt: prompt(ink), axis: .vertical)
                    .lineSpacing(leading)
                    .padding(.top, leading / 2)
                    .padding(.bottom, leading / 2)
            } else {
                TextField("", text: $text, prompt: prompt(ink))
            }
        }
        .font(Font(font))
        .foregroundStyle(ink)
        .tint(ink)
        .multilineTextAlignment(style.align == "center" ? .center : style.align == "right" ? .trailing : .leading)
        .autocorrectionDisabled(!multiline)
    }

    private func prompt(_ ink: Color) -> Text {
        Text(placeholder).foregroundStyle(ink.opacity(0.35))
    }
}

/// An attached photo in the sheet, in the dots it prints in, at its printed
/// width. A tap opens it large; a long press offers EDIT, CROP and REMOVE.
struct SheetPhoto: View {
    let photo: SharedContent.Photo
    let index: Int
    let dots: UIImage?
    /// The sheet's width in dots: the photo's printed width.
    let width: Int
    let scale: CGFloat
    let onOpen: () -> Void
    let onCrop: () -> Void
    let onRemove: () -> Void

    /// The method and the options on, as the preview's switches name them.
    static func spoken(_ style: PhotoStyle) -> String {
        let options = [style.levels ? "AUTO LEVELS" : nil, style.contrast ? "HIGH CONTRAST" : nil].compactMap { $0 }
        return ([style.method.displayName] + options).joined(separator: ", ")
    }

    /// The photo's printed size in dots: `width` wide, the whole sheet.
    static func size(of image: UIImage, width: Int) -> CGSize {
        let w = max(1, image.size.width)
        return CGSize(width: CGFloat(width), height: max(1, (image.size.height * CGFloat(width) / w).rounded()))
    }

    var body: some View {
        let size = dots.map { CGSize(width: $0.size.width * $0.scale, height: $0.size.height * $0.scale) } ?? Self.size(of: photo.image, width: width)
        Button(action: onOpen) {
            Group {
                if let dots {
                    Image(uiImage: dots).resizable().interpolation(.high)
                } else {
                    Color(white: 0.92).overlay { ProgressView().tint(.black) }
                }
            }
            .frame(width: size.width * scale, height: size.height * scale)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("EDIT", systemImage: "circle.lefthalf.filled", action: onOpen)
            Button("CROP", systemImage: "crop", action: onCrop)
            Button("REMOVE", systemImage: "trash", role: .destructive, action: onRemove)
        }
        .accessibilityLabel("PHOTO \(index + 1)")
        .accessibilityValue(Self.spoken(photo.style))
    }
}
