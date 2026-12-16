import WidgetKit
import SwiftUI
import AppIntents

// MARK: - Einstellungen des Widgets (nur für den Fallback „Widget-Code“)

struct LyricsWidgetConfig: WidgetConfigurationIntent {
    static var title: LocalizedStringResource { "CarLyrics" }
    static var description: IntentDescription { "Zeigt die Lyrics zum aktuellen Spotify-Song." }

    @Parameter(title: "Widget-Code (nur falls die App es sagt)")
    var code: String?
}

// MARK: - ↻-Knopf im Widget

struct RefreshLyricsIntent: AppIntent {
    static var title: LocalizedStringResource { "Lyrics aktualisieren" }

    func perform() async throws -> some IntentResult {
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

// MARK: - Zeitleiste

struct LyricsEntry: TimelineEntry {
    let date: Date
    let frame: LyricsFrame
}

struct LyricsProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> LyricsEntry {
        LyricsEntry(date: Date(), frame: LyricsFrame(
            date: Date(), kind: .lyrics, title: "Songtitel", artist: "Künstler",
            previous: "Vorherige Zeile", current: "Hier steht die aktuelle Zeile", next: "Nächste Zeile"))
    }

    func snapshot(for configuration: LyricsWidgetConfig, in context: Context) async -> LyricsEntry {
        if context.isPreview {
            return placeholder(in: context)
        }
        WidgetCode.importIfNew(configuration.code, into: Store.shared)
        let plan = await LyricsPlanner.makePlan()
        let frame = plan.frames.first ?? placeholder(in: context).frame
        return LyricsEntry(date: Date(), frame: frame)
    }

    func timeline(for configuration: LyricsWidgetConfig, in context: Context) async -> Timeline<LyricsEntry> {
        WidgetCode.importIfNew(configuration.code, into: Store.shared)
        let plan = await LyricsPlanner.makePlan()
        let entries = plan.frames.map { LyricsEntry(date: $0.date, frame: $0) }
        return Timeline(entries: entries, policy: .after(plan.reloadAt))
    }
}

// MARK: - Aussehen

struct LyricsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: LyricsEntry

    private var frame: LyricsFrame { entry.frame }
    private var isSmall: Bool { family == .systemSmall }

    var body: some View {
        VStack(alignment: .leading, spacing: isSmall ? 3 : 5) {
            header

            Spacer(minLength: 0)

            if !isSmall, let previous = frame.previous {
                Text(previous)
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.4))
                    .lineLimit(1)
            }

            Text(frame.current)
                .font(.system(size: currentFontSize, weight: .heavy, design: .rounded))
                .foregroundStyle(currentColor)
                .lineLimit(isSmall ? 4 : 3)
                .minimumScaleFactor(0.55)
                .fixedSize(horizontal: false, vertical: true)

            if let next = frame.next {
                Text(next)
                    .font(.system(size: isSmall ? 12 : 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(isSmall ? 2 : 1)
                    .minimumScaleFactor(0.8)
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .containerBackground(for: .widget) {
            LinearGradient(
                colors: [Color(red: 0.10, green: 0.05, blue: 0.20), Color(red: 0.02, green: 0.02, blue: 0.06)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 4) {
            Text(headerText)
                .font(.system(size: isSmall ? 10 : 12, weight: .semibold))
                .foregroundStyle(Color(red: 0.11, green: 0.84, blue: 0.38))
                .lineLimit(1)
            Spacer(minLength: 2)
            Button(intent: RefreshLyricsIntent()) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: isSmall ? 11 : 13, weight: .bold))
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(isSmall ? 3 : 4)
            }
            .buttonStyle(.plain)
        }
    }

    private var headerText: String {
        if frame.artist.isEmpty { return frame.title }
        return isSmall ? frame.title : "\(frame.title) · \(frame.artist)"
    }

    private var currentFontSize: CGFloat {
        switch frame.kind {
        case .lyrics, .intro: return isSmall ? 19 : 24
        default: return isSmall ? 15 : 18
        }
    }

    private var currentColor: Color {
        switch frame.kind {
        case .needsLogin, .error: return Color(red: 1.0, green: 0.55, blue: 0.45)
        case .lyrics, .intro: return .white
        default: return .white.opacity(0.8)
        }
    }
}

// MARK: - Widget

struct CarLyricsWidget: Widget {
    let kind = "CarLyricsWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: kind, intent: LyricsWidgetConfig.self, provider: LyricsProvider()) { entry in
            LyricsWidgetView(entry: entry)
        }
        .configurationDisplayName("CarLyrics")
        .description("Lyrics zum aktuellen Spotify-Song – auch auf CarPlay.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct CarLyricsWidgetBundle: WidgetBundle {
    var body: some Widget {
        CarLyricsWidget()
    }
}
