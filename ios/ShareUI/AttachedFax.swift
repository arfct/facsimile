import SwiftUI
import UIKit

/// A fax attached to the FAX sheet, locked: it is shown and sent, never
/// edited (docs/plans/2026-12-29-forward-and-resend.md). It holds what the
/// fax was drawn from, which a sent fax and a received one both keep.
struct FaxAttachment: Sendable {
    let source: FaxSource

    /// The payload as it was sent.
    var html: String { source.transmission["html"] as? String ?? "" }
    var photos: [FaxSource.Photo] { source.photos }
}

/// The attached fax as it prints now, at the paper's width, scrolled on its
/// own. Nothing on it is typed in or tapped.
struct AttachedSheet: View {
    var composer: Composer
    var previews: CoverPreviews
    let attachment: FaxAttachment
    /// The page's width, in points: the paper is centred in it.
    var pageWidth: CGFloat

    @Environment(\.displayScale) private var displayScale

    /// What the drawing depends on.
    private struct Key: Equatable {
        var input: CoverInput
        var isSelf: Bool
    }

    var body: some View {
        let width = SheetPage.paperWidth(in: pageWidth, dots: previews.dots, displayScale: displayScale)
        let key = Key(input: CoverInput(composer: composer), isSelf: composer.isSelf)
        ScrollView(.vertical) {
            sheet(width: width)
                .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
                // Centred on a whole device pixel, so each dot falls on whole pixels.
                .padding(.leading, DotScale.inset(centring: width, in: pageWidth, displayScale: displayScale))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 16)
        }
        .background(Color(.systemGroupedBackground))
        .task(id: key) { await previews.draw(attachment, input: key.input, isSelf: key.isSelf) }
    }

    @ViewBuilder private func sheet(width: CGFloat) -> some View {
        if let image = previews.attached {
            Image(uiImage: image).resizable().interpolation(.none)
                .frame(width: width, height: image.size.height * width / max(1, image.size.width))
                .accessibilityElement()
                .accessibilityLabel("ATTACHED FAX")
        } else {
            ZStack {
                Color.white
                if previews.attachedFailed {
                    Text("FAX NOT DRAWN").font(.footnote.monospaced()).foregroundStyle(.black)
                } else {
                    ProgressView().tint(.black)
                }
            }
            .frame(width: width, height: width * 1.1)
        }
    }
}
