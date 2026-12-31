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

    /// The sheet if it has been drawn, with no wait.
    static func kept(_ fax: FaxMessage) -> UIImage? {
        let key = fax.key
        if let image = memory.object(forKey: key as NSString) { return image }
        guard let image = UIImage(contentsOfFile: file(key).path) else { return nil }
        memory.setObject(image, forKey: key as NSString)
        return image
    }

    static func image(_ fax: FaxMessage, in window: UIWindow) async throws -> UIImage {
        if let image = kept(fax) { return image }
        let key = fax.key
        if let task = drawing[key] { return try await task.value }
        let task = Task { () throws -> UIImage in
            let started = Date()
            let result = try await FaxRenderer.shared.render(transmission: fax.transmission, photos: fax.photoURLs,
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
