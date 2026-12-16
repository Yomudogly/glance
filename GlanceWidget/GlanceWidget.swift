import AppIntents
import CalendarCore
import DayviewUI
import OSLog
import SwiftUI
import WidgetKit

struct Entry: TimelineEntry {
  let date: Date
  let snapshot: Snapshot
  var selectedDay: CalendarDay?

  static func preview(at date: Date) -> Self {
    Entry(date: date, snapshot: .demo(at: date))
  }
}

struct Provider: TimelineProvider {
  func placeholder(in context: Context) -> Entry { .preview(at: .now) }

  func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
    let now = Date()
    completion(
      context.isPreview
        ? .preview(at: now)
        : Entry(
          date: now, snapshot: read(at: now),
          selectedDay: SelectDayIntent.selection(for: context.family).selected(at: now)))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
    let now = Date()
    let snapshot = context.isPreview ? Snapshot.demo(at: now) : read(at: now)
    // Only an isolated demo can emit a marker. Gallery examples never count as a shared read.
    if snapshot.demo && !context.isPreview {
      let marker = String(snapshot.generation.uuidString.prefix(8))
      let size = "\(Int(context.displaySize.width))×\(Int(context.displaySize.height))"
      Logger(subsystem: "Glance", category: "DemoProof").notice(
        "Timeline read demo marker \(marker, privacy: .public) at \(size, privacy: .public) pt"
      )
    }
    let selection =
      context.isPreview ? DaySelection() : SelectDayIntent.selection(for: context.family)
    let entries = snapshot.timeline(from: now).map {
      Entry(date: $0, snapshot: snapshot, selectedDay: selection.selected(at: $0))
    }
    // Precompute transitions through expiry, even when the host isn't running.
    // Ask for another read ahead of the first source's coverage boundary.
    let expiry =
      snapshot.sources.map(\.expiry).filter { $0 > now }.min() ?? now.addingTimeInterval(3600)
    let reload = max(now.addingTimeInterval(15 * 60), expiry.addingTimeInterval(-15 * 60))
    completion(Timeline(entries: entries, policy: .after(reload)))
  }

  private func read(at date: Date) -> Snapshot {
    SharedFile.read()
      ?? Snapshot(
        produced: date, zone: TimeZone.current.identifier, clock: .system, demo: false,
        state: .refresh, partial: false, sources: []
      )
  }
}

private struct WidgetContent: View {
  @Environment(\.widgetFamily) private var family
  let entry: Entry

  var body: some View {
    let content = ScheduleView(
      snapshot: entry.snapshot, date: entry.date, family: family, selectedDay: entry.selectedDay
    ) { cell in
      Button(intent: SelectDayIntent(day: cell.day, family: family)) { cell }
    }
    content
      .containerBackground(for: .widget) { Color(nsColor: .controlBackgroundColor) }
      .widgetURL(content.rootURL)
  }
}

@main
struct GlanceWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: SharedFile.kind, provider: Provider()) { entry in
      WidgetContent(entry: entry)
    }
    .configurationDisplayName("Glance")
    .description(
      "See your next item, browse dates in the medium widget, or scan the week ahead."
    )
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
  }
}
