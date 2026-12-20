import SwiftUI
import UIKit

/// CROP (docs/plans/2026-12-19-photo-crop.md, "The crop screen"): the photo
/// in colour under a frame of the ratio, the outside dimmed. A pinch zooms,
/// a drag moves the photo under the frame, never past its edges. The ratios
/// are a row under the photo. RESET goes back to ORIGINAL at zoom 1; DONE
/// keeps the crop. Opened from the photo preview's toolbar (pushed) and the
/// sheet photo's menu (in a sheet of its own, with CANCEL).
struct PhotoCropView: View {
    let photo: SharedContent.Photo
    /// In a sheet of its own: CANCEL closes it without keeping the crop.
    var onCancel: (() -> Void)?
    let onDone: (PhotoCrop) -> Void

    @State private var crop: PhotoCrop
    /// The last drag and pinch values seen, so each change moves by its
    /// difference and a crop pulled back inside never jumps.
    @State private var lastDrag: CGSize?
    @State private var lastScale: CGFloat?

    init(photo: SharedContent.Photo, onCancel: (() -> Void)? = nil, onDone: @escaping (PhotoCrop) -> Void) {
        self.photo = photo
        self.onCancel = onCancel
        self.onDone = onDone
        _crop = State(initialValue: photo.crop)
    }

    private var aspect: Double { photo.aspect }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                canvas(in: geo.size)
            }
            .padding(20)
            // Not under the navigation bar, whose title is black.
            .background(Color.black, ignoresSafeAreaEdges: [])
            ratioRow
        }
        .font(.body.monospaced())
        .navigationTitle("CROP")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let onCancel {
                ToolbarItem(placement: .cancellationAction) {
                    Button("CANCEL", action: onCancel)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("RESET") { crop = .none }
                    .disabled(crop.isNone)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("DONE") { onDone(crop) }
            }
        }
    }

    /// The frame's size in `size`: the ratio's shape, as large as fits.
    private func frameSize(in size: CGSize) -> CGSize {
        let r = crop.ratio.aspect(source: aspect)
        guard size.width > 0, size.height > 0 else { return .zero }
        return size.width / size.height > r
            ? CGSize(width: size.height * r, height: size.height)
            : CGSize(width: size.width, height: size.width / r)
    }

    @ViewBuilder private func canvas(in size: CGSize) -> some View {
        let frame = frameSize(in: size)
        let origin = CGPoint(x: (size.width - frame.width) / 2, y: (size.height - frame.height) / 2)
        // The whole photo at the scale that puts the crop in the frame.
        let photoSize = CGSize(width: frame.width / max(crop.width, 0.0001),
                               height: frame.height / max(crop.height, 0.0001))
        let at = CGPoint(x: origin.x - crop.x * photoSize.width, y: origin.y - crop.y * photoSize.height)
        ZStack(alignment: .topLeading) {
            Image(uiImage: photo.source)
                .resizable()
                .frame(width: photoSize.width, height: photoSize.height)
                .offset(x: at.x, y: at.y)
            Path { p in
                p.addRect(CGRect(origin: .zero, size: size))
                p.addRect(CGRect(origin: origin, size: frame))
            }
            .fill(Color.black.opacity(0.6), style: FillStyle(eoFill: true))
            Rectangle()
                .stroke(Color.white, lineWidth: 1)
                .frame(width: frame.width, height: frame.height)
                .offset(x: origin.x, y: origin.y)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
        .contentShape(Rectangle())
        .gesture(drag(photoSize: photoSize).simultaneously(with: pinch))
        .accessibilityElement()
        .accessibilityLabel("PHOTO \(crop.ratio.displayName)")
        .accessibilityValue(String(format: "ZOOM %.1f", crop.zoom(source: aspect)))
        .accessibilityAdjustableAction { direction in
            let z = crop.zoom(source: aspect)
            crop = crop.zoomed(to: direction == .increment ? z + 0.5 : z - 0.5, source: aspect)
        }
    }

    /// Moving the photo right moves the crop left, by the photo's fraction.
    private func drag(photoSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let last = lastDrag ?? .zero
                let dx = value.translation.width - last.width
                let dy = value.translation.height - last.height
                lastDrag = value.translation
                crop = crop.moved(by: -dx / max(photoSize.width, 1), -dy / max(photoSize.height, 1), source: aspect)
            }
            .onEnded { _ in lastDrag = nil }
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let last = lastScale ?? 1
                lastScale = value.magnification
                guard last > 0 else { return }
                crop = crop.zoomed(to: crop.zoom(source: aspect) * value.magnification / last, source: aspect)
            }
            .onEnded { _ in lastScale = nil }
    }

    private var ratioRow: some View {
        VStack(spacing: 10) {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(PhotoCrop.Ratio.allCases) { r in
                        let chosen = r == crop.ratio
                        Button {
                            crop = crop.with(r, source: aspect)
                        } label: {
                            Text(r.displayName)
                                .font(.footnote.monospaced().weight(chosen ? .bold : .regular))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .foregroundStyle(chosen ? Color(.systemBackground) : Color.primary)
                                .background(chosen ? Color.primary : Color.clear)
                                .overlay(Rectangle().stroke(Color.primary, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 1)
            }
            .scrollIndicators(.hidden)
            Text(String(format: "ZOOM %.1f×", crop.zoom(source: aspect)))
                .font(.footnote.monospaced())
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(Color(.systemBackground))
    }
}
