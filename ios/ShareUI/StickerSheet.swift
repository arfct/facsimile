import SwiftUI

/// STICKERS: a tap puts one on the sheet.
struct StickerSheet: View {
    let stickers: [Sticker]
    let onPick: (Sticker) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 16)], spacing: 16) {
                    ForEach(stickers) { sticker in
                        Button { onPick(sticker) } label: {
                            Image(decorative: sticker.image, scale: 1)
                                .resizable()
                                .interpolation(.none)
                                .scaledToFit()
                                .frame(width: 80, height: 80)
                                .padding(8)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(sticker.name)
                    }
                }
                .padding(16)
            }
            // The paper they go on, in either appearance.
            .background(Color.white)
            .navigationTitle("STICKERS")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("CANCEL") { dismiss() } }
            }
            .font(.body.monospaced())
        }
        .presentationDetents([.medium, .large])
    }
}
