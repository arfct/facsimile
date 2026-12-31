import SwiftUI

/// PROTOTYPE: stands where the cover tray goes. A tap stages that fax's bubble.
struct SampleTray: View {
    var images: [String: UIImage]
    var problem: String?
    @Binding var still: Bool
    var onSend: (FaxMessage) -> Void
    private let samples = FaxMessage.samples()

    var body: some View {
        VStack(spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(samples, id: \.label) { sample in
                    Button { send(sample) } label: {
                        VStack(spacing: 8) {
                            ZStack(alignment: .top) {
                                Palette.paper
                                if let image = images[sample.label] { Image(uiImage: image).resizable().scaledToFit().padding(6) }
                            }
                            .frame(height: 150, alignment: .top).clipped()
                            Text(sample.label)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(images[sample.label] == nil)
                    .accessibilityIdentifier("SEND \(sample.label)")
                }
            }
            Toggle("AS SEEN WITHOUT THE APP", isOn: $still)
            Text(problem ?? "PROTOTYPE. A TAP ADDS THE BUBBLE. NOTHING IS FAXED.")
                .font(.caption2.monospaced()).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .font(.footnote.monospaced())
        .padding(16)
        .background(Palette.ground)
    }

    private func send(_ sample: (label: String, fax: FaxMessage)) {
        guard let image = images[sample.label] else { return }
        var fax = sample.fax
        fax.rows = Int(image.size.height * image.scale)
        fax.date = Date()
        onSend(fax)
    }
}

/// The whole fax, opened from its bubble.
struct FullFax: View {
    var image: UIImage?

    var body: some View {
        ScrollView {
            if let image {
                Image(uiImage: image).resizable().interpolation(.high).scaledToFit()
                    .padding(.vertical, 16)
                    .background(Palette.paper, in: TornPaper())
                    .padding(8)
                    .accessibilityIdentifier("WHOLE FAX")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.ground)
    }
}
