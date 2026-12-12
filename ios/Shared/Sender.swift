import Foundation
import UIKit

/// Sends a fax: scales and uploads the photos, then posts the HTML. The share
/// extension and the app's FACSIMILE_SEND_TEST hook both use this.
struct Sender: Sendable {
    var config: StationConfig

    enum Failure: LocalizedError {
        case notRegistered
        case noRecipient
        case badServer
        case photoTooLarge

        var errorDescription: String? {
            switch self {
            case .notRegistered: "STATION NOT REGISTERED"
            case .noRecipient: "NO FAX NO."
            case .badServer: "BAD SERVER ADDRESS"
            case .photoTooLarge: "PHOTO OVER 2 MB"
            }
        }
    }

    /// A 403 `unverified` from the server: this station was claimed before
    /// claims needed a code, and may receive but not send.
    static let unverifiedText = "NOT SENT. THIS STATION'S FAX NO. IS NOT VERIFIED. CLAIM IT AGAIN WITH A CODE TO SEND."

    static func isUnverified(_ error: Error) -> Bool {
        guard let api = error as? APIError else { return false }
        return api.status == 403 && api.message == "unverified"
    }

    func send(to numbers: [String], form: FaxForm, re: String?, message: String?, images: [UIImage]) async throws -> APIClient.Sent {
        guard config.isRegistered else { throw Failure.notRegistered }
        let to = numbers.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !to.isEmpty else { throw Failure.noRecipient }
        guard let client = APIClient(config: config) else { throw Failure.badServer }

        var photoIDs: [String] = []
        for image in images {
            guard let jpeg = ImageScaler.jpeg(image) else { throw Failure.photoTooLarge }
            let id = UUID().uuidString.lowercased()
            try await client.uploadPhoto(id: id, jpeg: jpeg)
            Log.share.info("Uploaded photo \(id, privacy: .public), \(jpeg.count) bytes")
            photoIDs.append(id)
        }
        let html = Payload.html(form: form, re: re, message: message, photoCount: photoIDs.count)
        let faxID = UUID().uuidString.lowercased()
        let sent = try await client.sendFax(id: faxID, to: to, html: html, photos: photoIDs)
        Log.share.info("Sent fax \(faxID, privacy: .public) ref \(sent.ref, privacy: .public) to \(to.count) numbers")
        return sent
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
