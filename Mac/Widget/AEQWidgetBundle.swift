import AppKit
import SwiftUI
import WidgetKit

struct AEQWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> AEQWidgetEntry {
        AEQWidgetEntry(date: Date(), snapshot: .placeholder, artwork: .empty)
    }

    func getSnapshot(in context: Context, completion: @escaping (AEQWidgetEntry) -> Void) {
        if context.isPreview, WidgetStore.shared?.readSnapshot() == nil {
            completion(AEQWidgetEntry(date: Date(), snapshot: .placeholder, artwork: .empty))
            return
        }
        completion(loadCurrentEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<AEQWidgetEntry>) -> Void) {
        let entry = loadCurrentEntry()
        // AEQ pushes explicit WidgetCenter reloads on state changes; keep a calm 15-minute fallback refresh.
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 15, to: entry.date) ?? entry.date.addingTimeInterval(900)
        completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
    }

    private func loadCurrentEntry() -> AEQWidgetEntry {
        guard let store = WidgetStore.shared, let raw = store.readSnapshot() else {
            return AEQWidgetEntry(date: Date(), snapshot: .disconnected, artwork: .empty)
        }
        // Use sandbox-safe App Group flock liveness check (NSRunningApplication returns [] inside App Sandbox).
        let running = store.isHostAlive()
        let snapshot = running ? raw : raw.normalizedForOfflineHost()

        let hero = snapshot.hasArtwork ? store.loadHeroArtwork() : nil
        var rowImages = [String: NSImage]()
        for item in snapshot.upNext.prefix(4) {
            if let file = item.artworkFile, let img = store.loadRowArtwork(filename: file) {
                rowImages[file] = img
            }
        }
        return AEQWidgetEntry(date: Date(), snapshot: snapshot, artwork: WidgetArtworkImages(hero: hero, rows: rowImages))
    }
}

struct AEQNowPlayingWidget: Widget {
    let kind: String = AEQWidgetConstants.kind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: AEQWidgetProvider()) { entry in
            AEQNowPlayingWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    AEQWidgetBackground(snapshot: entry.snapshot)
                }
        }
        .configurationDisplayName("AEQ Now Playing")
        .description("Control AEQ playback, audio enhancement, and Up Next right from your Desktop or Notification Center.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

@main
struct AEQWidgetBundle: WidgetBundle {
    var body: some Widget {
        AEQNowPlayingWidget()
    }
}
