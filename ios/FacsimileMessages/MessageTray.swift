import SwiftUI

/// The drawer over Messages' keyboard. The fax is written in the whole screen,
/// which WRITE A FAX opens.
struct MessageTray: View {
    /// A fax is in the message field, for the person to send.
    var isStaged: Bool
    var isRegistered: Bool
    var onWrite: () -> Void

    private var note: String {
        if !isRegistered { return "THIS PHONE IS NOT SET UP. OPEN FACSIMILE FIRST." }
        if isStaged { return "THE FAX IS IN YOUR MESSAGE. SEND IT FROM THERE." }
        return "EVERYONE IN THIS THREAD CAN PRINT IT ONCE, FOR 99 HOURS."
    }

    var body: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 0)
            if !isStaged {
                Button("WRITE A FAX", action: onWrite)
                    .font(.body.monospaced().weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!isRegistered)
            }
            Text(note)
                .font(.footnote.monospaced()).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.ground)
    }
}

/// The whole fax, opened from its bubble.
struct FullFax: View {
    var image: UIImage?
    var problem: String?

    var body: some View {
        ScrollView {
            if let image {
                Image(uiImage: image).resizable().interpolation(.high).scaledToFit()
                    .padding(.vertical, 16)
                    .background(Palette.paper, in: TornPaper())
                    .padding(8)
                    .accessibilityIdentifier("WHOLE FAX")
            } else if let problem {
                Text(problem).font(.footnote.monospaced()).padding(40)
            } else {
                ProgressView().padding(40)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.ground)
    }
}
