import OSLog
import UIKit

extension Log {
    static let messages = Logger(subsystem: subsystem, category: "messages")
}

/// Draws a message's sheet once and keeps it in the app group's caches: the
/// transcript makes a controller for each bubble, and again on each scroll
/// back to it.
@MainActor
enum FaxDrawing {
    private static let memory = NSCache<NSString, UIImage>()
    private static var drawing: [String: Task<UIImage, Error>] = [:]

    private static func file(_ key: String) -> URL {
        FaxStore.shared.root.appendingPathComponent("Library/Caches/bubbles/\(key).png")
    }

    private static func statusFile(_ key: String) -> URL { file(key).deletingPathExtension().appendingPathExtension("json") }

    /// What the server last said of it, to show before it is asked again and
    /// after it has forgotten the fax.
    static func status(_ fax: FaxMessage) -> FaxMessageStatus? {
        (try? Data(contentsOf: statusFile(fax.key))).flatMap { try? JSONDecoder().decode(FaxMessageStatus.self, from: $0) }
    }

    static func keep(_ status: FaxMessageStatus, of fax: FaxMessage) {
        let file = statusFile(fax.key)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(status).write(to: file, options: .atomic)
    }

    /// The sheet if it has been drawn, with no wait.
    static func kept(_ fax: FaxMessage) -> UIImage? {
        let key = fax.key
        if let image = memory.object(forKey: key as NSString) { return image }
        guard let image = UIImage(contentsOfFile: file(key).path) else { return nil }
        memory.setObject(image, forKey: key as NSString)
        return image
    }

    /// Draws it from `source`, or from what the server holds.
    static func image(_ fax: FaxMessage, source: FaxSource? = nil, client: APIClient, in window: UIWindow) async throws -> UIImage {
        if let image = kept(fax) { return image }
        let key = fax.key
        if let task = drawing[key] { return try await task.value }
        let task = Task { () throws -> UIImage in
            let started = Date()
            let source = if let source { source } else { try await fetch(fax, from: client) }
            let result = try await FaxRenderer.shared.render(transmission: source.transmission, photos: source.dataURLs,
                                                             dots: FaxMessage.dots, in: window)
            guard let image = UIImage(data: result.png) else { throw FaxRenderer.Failure.encode }
            let file = file(key)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try result.png.write(to: file, options: .atomic)
            memory.setObject(image, forKey: key as NSString)
            Log.messages.info("Drew \(result.bitmap.height) rows in \(Int(Date().timeIntervalSince(started) * 1000)) ms, \(footprintMB()) MB")
            return image
        }
        drawing[key] = task
        defer { drawing[key] = nil }
        return try await task.value
    }

    private static func fetch(_ fax: FaxMessage, from client: APIClient) async throws -> FaxSource {
        guard var source = try await client.linkedFax(fax).source else { throw APIError(status: 410, message: "gone") }
        // 8 is the most the server takes in one fax.
        for n in 0..<min(8, max(0, source.transmission["photos"] as? Int ?? 0)) {
            source.photos.append(try await client.linkedPhoto(fax, index: n))
        }
        return source
    }

    /// The extension's memory, as iOS counts it against its limit.
    static func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
    }
}
