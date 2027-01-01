import Foundation
import UIKit
import ImageIO

/// Sends a fax: scales and uploads the photos, then posts the HTML. The share
/// extension and the app's FACSIMILE_SEND_TEST hook both use this.
struct Sender: Sendable {
    var config: MachineConfig
    /// Where a copy of each fax sent is kept for SENT; nil keeps none.
    var store: FaxStore? = .shared

    enum Failure: LocalizedError {
        case notRegistered
        case noRecipient
        case badServer
        case photoTooLarge

        var errorDescription: String? {
            switch self {
            case .notRegistered: "MACHINE NOT REGISTERED"
            case .noRecipient: "NO FAX NO."
            case .badServer: "BAD SERVER ADDRESS"
            case .photoTooLarge: "PHOTO OVER 2 MB"
            }
        }
    }

    /// A 403 `unverified` from the server: this machine was claimed before
    /// claims needed a code, and may receive but not send.
    static let unverifiedText = "NOT SENT. THIS MACHINE'S FAX NO. IS NOT VERIFIED. CLAIM IT AGAIN WITH A CODE TO SEND."

    static func isUnverified(_ error: Error) -> Bool {
        guard let api = error as? APIError else { return false }
        return api.status == 403 && api.message == "unverified"
    }

    /// `names` are the names picked for `numbers`, in order, for the SENT copy.
    /// `styles` are how each of `images` is dithered, in order; a photo
    /// without one is DBS with levels off. `machines`, for a fax to MYSELF,
    /// are the account's machines that alone receive it. `checks` are the
    /// form's check boxes ticked.
    func send(to numbers: [String], names: [String?] = [], machines: [String]? = nil, form: FaxForm, re: String?, message: String?,
              images: [UIImage], styles: [PhotoStyle] = [], checks: Set<String> = []) async throws -> APIClient.Sent {
        let jpegs = try Self.jpegs(images)
        let photoStyles = jpegs.indices.map { styles.indices.contains($0) ? styles[$0] : PhotoStyle() }
        let html = Payload.html(form: form, re: re, message: message, photos: photoStyles, checks: checks)
        return try await send(to: numbers, names: names, machines: machines, html: html,
                              photos: jpegs.map { FaxSource.Photo(data: $0, type: "image/jpeg") })
    }

    /// Sends a payload already made, its `photo:0` the first of `photos`: a new
    /// fax, with new IDs for it and its photos. The HTML and the photos go as
    /// they are, each photo as its own type, so a fax sent again is the same
    /// content.
    func send(to numbers: [String], names: [String?] = [], machines: [String]? = nil,
              html: String, photos: [FaxSource.Photo]) async throws -> APIClient.Sent {
        guard config.isRegistered else { throw Failure.notRegistered }
        let to = numbers.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !to.isEmpty else { throw Failure.noRecipient }
        guard let client = APIClient(config: config) else { throw Failure.badServer }

        let photoIDs = try await upload(photos, to: client)
        let faxID = UUID().uuidString.lowercased()
        let sent = try await client.sendFax(id: faxID, to: to, html: html, photos: photoIDs, machines: machines)
        Log.share.info("Sent fax \(faxID, privacy: .public) ref \(sent.ref, privacy: .public) to \(to.count) numbers")
        keep(id: faxID, sent: sent, to: to, names: names, html: html, photos: photos)
        return sent
    }

    /// Posts a fax for an iMessage, which `prints` people may print, and keeps
    /// its SENT copy.
    func post(prints: Int, html: String, photos: [FaxSource.Photo]) async throws -> FaxMessage {
        guard config.isRegistered else { throw Failure.notRegistered }
        guard let client = APIClient(config: config) else { throw Failure.badServer }
        let photoIDs = try await upload(photos, to: client)
        var fax = FaxMessage(id: UUID().uuidString.lowercased(), secret: FaxMessage.newSecret(), from: config.name.uppercased(),
                             ref: "", date: Date())
        let sent = try await client.sendFax(id: fax.id, to: [], html: html, photos: photoIDs, link: (fax.secret, prints))
        fax.ref = sent.ref
        Log.share.info("Posted fax \(fax.id, privacy: .public) ref \(sent.ref, privacy: .public) for a message, \(prints) prints")
        keep(id: fax.id, sent: sent, to: [FaxMessage.recipient], names: [nil], html: html, photos: photos)
        return fax
    }

    private func upload(_ photos: [FaxSource.Photo], to client: APIClient) async throws -> [String] {
        var photoIDs: [String] = []
        for photo in photos {
            let id = UUID().uuidString.lowercased()
            try await client.uploadPhoto(id: id, data: photo.data, type: photo.type)
            Log.share.info("Uploaded photo \(id, privacy: .public), \(photo.data.count) bytes")
            photoIDs.append(id)
        }
        return photoIDs
    }

    /// Each image as the JPEG that is uploaded.
    static func jpegs(_ images: [UIImage]) throws -> [Data] {
        try images.map {
            guard let jpeg = ImageScaler.jpeg($0) else { throw Failure.photoTooLarge }
            return jpeg
        }
    }

    /// Writes the SENT copy. A failure here is logged; the fax is sent.
    private func keep(id: String, sent: APIClient.Sent, to: [String], names: [String?], html: String, photos: [FaxSource.Photo]) {
        guard let store else { return }
        let types = photos.map(\.type)
        let fax = SentFax(
            id: id, ref: sent.ref, sentAt: Date(),
            from: Party(name: config.name.uppercased(), number: SentStatus.mask(config.fromNumber), handle: config.fromHandle),
            photos: photos.count,
            recipients: SentStatus.initial(addresses: to, names: names, response: sent.recipients),
            isSelf: to.allSatisfy(config.isOwn),
            photoTypes: types.allSatisfy { $0 == "image/jpeg" } ? nil : types)
        do {
            try store.saveSent(fax, html: html, jpegs: photos.map(\.data))
            Log.share.info("Kept fax \(id, privacy: .public) for SENT")
        } catch {
            Log.share.error("Could not keep fax \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// Scales a photo to 576 pixels wide at most and encodes it as a JPEG under
/// 2 MB (plan, "The wire": photos are 2 MB at most).
enum ImageScaler {
    static let maxWidth: CGFloat = 576
    static let maxBytes = 2_000_000

    static func scaled(_ image: UIImage, maxWidth: CGFloat = maxWidth) -> UIImage {
        let size = image.size
        let pixelWidth = size.width * image.scale
        let targetWidth = min(maxWidth, pixelWidth)
        let factor = targetWidth / max(size.width, 1)
        let target = CGSize(width: (size.width * factor).rounded(), height: max(1, (size.height * factor).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: target))
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    /// Decodes an image from its file data at no more than `maxWidth` pixels
    /// wide, upright. ImageIO decodes straight to the small size. Decoding a
    /// 48 MP HEIC photo with `UIImage(data:)` and redrawing it peaked at
    /// 394 MB in the Simulator against 3.6 MB this way, and iOS ends a share
    /// extension that runs out of memory without an error on screen.
    static func thumbnail(_ data: Data, maxWidth: CGFloat = maxWidth) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        var w = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        var h = (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        if let o = (props?[kCGImagePropertyOrientation] as? NSNumber)?.intValue, o >= 5 { swap(&w, &h) }
        guard w > 0, h > 0 else { return nil }
        let width = min(Double(maxWidth), w)
        let longest = max(width, (h * width / w).rounded(.up))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: longest,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// How wide a photo's source is decoded: 576 × 3, so a crop zoomed in 3
    /// times still has 576 pixels across (photo-crop plan, "Resolution").
    static let sourceWidth: CGFloat = maxWidth * 3
    /// At most this many pixels in a source, 1728 × 2304 (16 MB decoded),
    /// so a tall screenshot is not decoded at 1728 wide; never below 576 wide.
    static let sourcePixels: CGFloat = sourceWidth * sourceWidth * 4 / 3

    /// Decodes a photo's source: `thumbnail` at up to `sourceWidth` wide,
    /// narrower for a photo taller than 3:4 so it stays under `sourcePixels`,
    /// but never narrower than the photo printed (`maxWidth`).
    static func source(_ data: Data) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
        var w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        var h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        if let o = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue, o >= 5 { swap(&w, &h) }
        guard w > 0, h > 0 else { return nil }
        return thumbnail(data, maxWidth: sourceWidth(width: w, height: h))
    }

    /// The width `source` decodes a photo of `width` × `height` pixels at.
    static func sourceWidth(width w: CGFloat, height h: CGFloat) -> CGFloat {
        let capped = (sourcePixels * w / max(h, 1)).squareRoot().rounded(.down)
        return max(min(maxWidth, w), min(sourceWidth, w, capped))
    }

    /// The part of `image` inside `crop`, scaled to `maxWidth` pixels wide
    /// at most, upright and opaque.
    static func cropped(_ image: UIImage, to crop: PhotoCrop, maxWidth: CGFloat = maxWidth) -> UIImage {
        let size = image.size
        let cut = crop.rect(in: size)
        let pixelWidth = cut.width * image.scale
        let targetWidth = max(1, min(maxWidth, pixelWidth).rounded())
        let factor = targetWidth / max(cut.width, .leastNonzeroMagnitude)
        let target = CGSize(width: targetWidth, height: max(1, (cut.height * factor).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: target))
            image.draw(in: CGRect(x: -cut.minX * factor, y: -cut.minY * factor,
                                  width: size.width * factor, height: size.height * factor))
        }
    }

    static func jpeg(_ image: UIImage) -> Data? {
        let small = scaled(image)
        for quality in [0.85, 0.7, 0.55, 0.4, 0.25] {
            if let data = small.jpegData(compressionQuality: quality), data.count <= maxBytes {
                return data
            }
        }
        return nil
    }
}
