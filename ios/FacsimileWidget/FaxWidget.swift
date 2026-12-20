import SwiftUI
import WidgetKit

/// The latest fax, from the PNG the app rendered and saved to the app group.
/// WebKit runs in the app, never here: this only draws a picture.
struct FaxEntry: TimelineEntry {
    var date: Date
    var image: UIImage?
    var ref: String?
}

struct FaxProvider: TimelineProvider {
    func placeholder(in context: Context) -> FaxEntry {
        FaxEntry(date: Date(), image: nil, ref: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (FaxEntry) -> Void) {
        completion(load())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<FaxEntry>) -> Void) {
        // The app reloads timelines when it saves a fax; nothing changes here
        // on a schedule.
        completion(Timeline(entries: [load()], policy: .never))
    }

    private func load() -> FaxEntry {
        let store = FaxStore.shared
        guard let fax = store.latest() else {
            Log.widget.info("No fax saved; blank paper")
            return FaxEntry(date: Date(), image: nil, ref: nil)
        }
        let image = UIImage(contentsOfFile: store.imageURL(for: fax).path)
        Log.widget.info("Showing \(fax.id, privacy: .public), image \(image == nil ? "missing" : "loaded", privacy: .public)")
        return FaxEntry(date: fax.receivedAt, image: image, ref: fax.ref)
    }
}

struct FaxWidgetView: View {
    var entry: FaxEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        FaxSheetView(image: entry.image, fit: family == .systemSmall ? .smooth : .hard)
            // Nothing behind the print: the tile is the system's glass
            // (`TransparentWidgetBackground.m`).
            .containerBackground(.clear, for: .widget)
            .accessibilityLabel(entry.ref.map { "FAX \($0)" } ?? "NO FAX")
    }
}

struct FaxWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.artifact.facsimile.latest", provider: FaxProvider()) { entry in
            FaxWidgetView(entry: entry)
        }
        .configurationDisplayName("Facsimile")
        .description("The latest fax.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

@main
struct FacsimileWidgets: WidgetBundle {
    var body: some Widget {
        FaxWidget()
        FaxLiveActivity()
    }
}
