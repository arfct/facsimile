import SwiftUI

// A fax's Live Activity as drawn on the Lock Screen and in the expanded
// Dynamic Island (live-activities plan). Plain SwiftUI, in Shared so the
// widget draws it and the app's DEBUG preview draws the same.

enum FaxActivityStyle {
    static func tint(_ phase: FaxActivity.Phase) -> Color {
        switch phase {
        case .failed: .red
        case .unconfirmed: .orange
        case .sent, .printed: .green
        case .dialing, .waiting, .printing: .white
        }
    }

}

struct FaxActivityGlyph: View {
    var kind: FaxActivity.Kind
    var phase: FaxActivity.Phase

    var body: some View {
        Image(systemName: name)
            .foregroundStyle(FaxActivityStyle.tint(phase))
            .accessibilityHidden(true)
    }

    private var name: String {
        switch phase {
        case .failed: "exclamationmark.triangle.fill"
        case .sent, .printed: "checkmark"
        default: kind == .send ? "faxmachine" : "printer.fill"
        }
    }
}

/// The steps as segments, filled as far as it got.
struct FaxActivitySteps: View {
    var kind: FaxActivity.Kind
    var state: FaxActivity.State

    var body: some View {
        let steps = FaxActivity.steps(kind)
        HStack(spacing: 4) {
            ForEach(1...steps, id: \.self) { n in
                Capsule()
                    .fill(n <= state.step ? FaxActivityStyle.tint(state.phase) : Color.white.opacity(0.25))
                    .frame(height: 4)
            }
        }
        .accessibilityLabel("STEP \(state.step) OF \(steps)")
    }
}

struct FaxActivityLockScreen: View {
    var attributes: FaxActivityAttributes
    var state: FaxActivity.State
    var stale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                FaxActivityGlyph(kind: attributes.kind, phase: state.phase)
                Text(FaxActivity.label(attributes.kind, state.phase))
                    .font(.body.monospaced().weight(.semibold))
                Spacer()
                Text(FaxActivity.short(state.phase))
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(FaxActivityStyle.tint(state.phase))
            }
            let party = FaxActivity.party(attributes, state)
            if !party.isEmpty {
                Text(party)
                    .font(.caption.monospaced())
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
            }
            Text(FaxActivity.shownStatus(state, stale: stale))
                .font(.caption.monospaced())
                .lineLimit(2)
            FaxActivitySteps(kind: attributes.kind, state: state)
        }
        .foregroundStyle(.white)
        .padding(16)
    }
}
