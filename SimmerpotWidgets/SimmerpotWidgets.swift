import SwiftUI
import WidgetKit

@main
struct SimmerpotWidgetsBundle: WidgetBundle {
    var body: some Widget {
        SimmerpotStatusWidget()
        SimmerpotLiveActivity()
    }
}

/// One Home Screen widget timeline entry. A nil status means no cooker has
/// been connected yet.
struct StatusEntry: TimelineEntry {
    let date: Date
    let status: CookerStatus?
}

struct StatusProvider: TimelineProvider {
    func placeholder(in context: Context) -> StatusEntry {
        StatusEntry(date: .now, status: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (StatusEntry) -> Void) {
        completion(StatusEntry(date: .now, status: StatusStore().load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<StatusEntry>) -> Void) {
        let status = StatusStore().load()
        let now = Date()

        var entries: [StatusEntry] = [StatusEntry(date: now, status: status)]
        if let status {
            // Switch to the honest "should have ended" text at the expected end.
            if let timerEnd = status.timerEnd, timerEnd > now {
                entries.append(StatusEntry(date: timerEnd, status: status))
            }
            // After an hour, ask the user to open the app to refresh.
            let stale = status.readDate.addingTimeInterval(CookerStatus.oldReadingThreshold)
            if stale > now {
                entries.append(StatusEntry(date: stale, status: status))
            }
        }
        entries.sort { $0.date < $1.date }

        let lastEntry = entries.map(\.date).max() ?? now
        let refresh = max(now.addingTimeInterval(15 * 60), lastEntry)
        completion(Timeline(entries: entries, policy: .after(refresh)))
    }
}

struct SimmerpotStatusWidget: Widget {
    private let kind = "SimmerpotStatusWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: StatusProvider()) { entry in
            SimmerpotWidgetView(entry: entry)
        }
        .configurationDisplayName("Simmerpot")
        .description("Shows your slow cooker's mode and timer.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular])
    }
}

struct SimmerpotWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: StatusEntry

    var body: some View {
        switch family {
        case .systemSmall, .systemMedium:
            systemView
        case .accessoryRectangular:
            rectangularView
        case .accessoryCircular:
            circularView
        default:
            systemView
        }
    }

    // MARK: - System widget

    private var systemView: some View {
        Group {
            if let status = entry.status {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(status.modeName)
                            .font(.title2.bold())
                            .widgetAccentable()
                        Spacer(minLength: 4)
                        cooker
                    }

                    if hasEnded(status) {
                        Text("Timer should have ended. Check your cooker.")
                            .font(.callout.weight(.semibold))
                    } else if let timerEnd = status.timerEnd {
                        Text("Until about \(Self.time(timerEnd))")
                            .font(.callout)
                    }

                    Text("Checked \(Self.time(status.readDate))")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if isStale(status) {
                        Text("Open the app to refresh")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    cooker
                    Text("Open Simmerpot to connect")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
        .accessibilityElement(children: .combine)
    }

    private var cooker: some View {
        Image("Cooker")
            .resizable()
            .widgetAccentedRenderingMode(.fullColor)
            .scaledToFit()
            .frame(width: 44, height: 44)
            .accessibilityHidden(true)
    }

    // MARK: - Accessory widget

    private var rectangularView: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let status = entry.status {
                Text(status.modeName)
                    .font(.headline)
                if hasEnded(status) {
                    Text("Timer should have ended")
                } else if let timerEnd = status.timerEnd {
                    Text("Until \(Self.time(timerEnd))")
                }
                Text("Checked \(Self.time(status.readDate))")
            } else {
                Text("Open Simmerpot to connect")
            }
        }
        .containerBackground(.clear, for: .widget)
        .accessibilityElement(children: .combine)
    }

    private var circularView: some View {
        Group {
            if let status = entry.status, let timerEnd = status.timerEnd, !hasEnded(status) {
                ProgressView(timerInterval: status.readDate...timerEnd, countsDown: true) {
                    Text(status.modeName)
                } currentValueLabel: {
                    EmptyView()
                }
                .progressViewStyle(.circular)
            } else if let status = entry.status, hasEnded(status) {
                Image(systemName: "exclamationmark.circle")
                    .accessibilityLabel("Timer should have ended. Check your cooker.")
            } else if let status = entry.status {
                Text(status.modeName)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
            } else {
                Image(systemName: "frying.pan")
            }
        }
        .containerBackground(.clear, for: .widget)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Helpers

    private func hasEnded(_ status: CookerStatus) -> Bool {
        status.timerHasEnded(at: entry.date)
    }

    private func isStale(_ status: CookerStatus) -> Bool {
        status.isReadingOld(at: entry.date)
    }

    private static func time(_ date: Date) -> String {
        // Name the day unless it's today, so yesterday's reading can't look fresh.
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
}
