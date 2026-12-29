import SwiftUI
import UIKit

/// A fax attached to the FAX sheet, locked: it is shown and sent, never
/// edited (docs/plans/2026-12-29-forward-and-resend.md). It holds what the
/// fax was drawn from, which a sent fax and a received one both keep.
struct FaxAttachment: Sendable {
    /// FORWARD of a received fax, or SEND AGAIN of a sent one.
    let kind: AttachedPayload.Kind
    let source: FaxSource
    /// The pages it prints: its own, and one for each fax attached to it.
    let pages: Int

    init(_ kind: AttachedPayload.Kind = .again, source: FaxSource) {
        self.kind = kind
        self.source = source
        let alone = try? AttachedPayload.build(kind, transmission: source.transmission, photos: source.photos.count, cover: nil)
        pages = max(1, alone?.pages ?? 1)
    }

    /// The payload as it was sent.
    var html: String { source.transmission["html"] as? String ?? "" }
    var photos: [FaxSource.Photo] { source.photos }

    /// What is posted: with no cover a fax sent again is the stored payload,
    /// byte for byte; otherwise it goes attached, under `cover` or an empty
    /// first `article`. `coverPhotos` are the cover's.
    func content(cover: AttachedPayload.Cover? = nil, coverPhotos: [FaxSource.Photo] = []) throws -> FaxContent {
        if kind == .again, cover == nil { return FaxContent(html: html, photos: photos) }
        let built = try AttachedPayload.build(kind, transmission: source.transmission, photos: photos.count, cover: cover)
        return FaxContent(html: built.html, photos: built.photos.map {
            switch $0 {
            case .cover(let n): coverPhotos[n]
            case .attached(let n): photos[n]
            }
        })
    }
}

/// A payload and its photos, `photo:0` first.
struct FaxContent: Sendable {
    var html: String
    var photos: [FaxSource.Photo]

    var dataURLs: [String] { FaxSource(transmission: [:], photos: photos).dataURLs }
}

/// What the attached fax's drawing depends on.
struct AttachedKey: Equatable, Sendable {
    var input: CoverInput
    var isSelf: Bool
    /// A cover prints over it, so its pages count from two.
    var covered: Bool

    @MainActor
    init(composer: Composer) {
        input = CoverInput(composer: composer)
        // The cover's check boxes do not change it.
        input.checks = []
        isSelf = composer.isSelf
        covered = composer.hasCover && !composer.coverIsEmpty
    }
}

/// The attached fax with no cover, as it prints now, at the paper's width,
/// scrolled on its own. Nothing on it is typed in or tapped.
struct AttachedSheet: View {
    var previews: CoverPreviews
    /// The page's width, in points: the paper is centred in it.
    var pageWidth: CGFloat

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let width = SheetPage.paperWidth(in: pageWidth, dots: previews.dots, displayScale: displayScale)
        ScrollView(.vertical) {
            AttachedPaper(previews: previews, width: width)
                .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
                // Centred on a whole device pixel, so each dot falls on whole pixels.
                .padding(.leading, DotScale.inset(centring: width, in: pageWidth, displayScale: displayScale))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 16)
        }
        .background(Color(.systemGroupedBackground))
    }
}

/// The attached fax's own paper: alone on the sheet, or under the cover on
/// each form page, as one strip prints.
struct AttachedPaper: View {
    var previews: CoverPreviews
    var width: CGFloat

    var body: some View {
        if let image = previews.attached {
            Image(uiImage: image).resizable().interpolation(.none)
                .frame(width: width, height: image.size.height * width / max(1, image.size.width))
                .accessibilityElement()
                .accessibilityLabel("ATTACHED FAX")
        } else {
            ZStack {
                Color.white
                if let problem = previews.attachedProblem {
                    Text(problem).font(.footnote.monospaced()).foregroundStyle(.black)
                } else {
                    ProgressView().tint(.black)
                }
            }
            .frame(width: width, height: width * 1.1)
        }
    }
}
