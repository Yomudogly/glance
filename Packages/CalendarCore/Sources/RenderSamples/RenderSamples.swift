import AppKit
import CalendarCore
import DayviewUI
import SwiftUI
import WidgetKit

/// Off-device layout checks. These render the real SwiftUI view, without WidgetKit's desktop compositing.
@main
struct RenderSamples {
  @MainActor
  static func main() throws {
    let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "docs/screenshots")
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

    let now = Date()
    let demo = Snapshot.demo(at: now)
    var narrow = demo
    narrow.clock = .twentyFour
    if !narrow.sources.isEmpty {
      for index in narrow.sources[0].rows.indices {
        narrow.sources[0].rows[index].title = "共同制作プロジェクトの進捗報告と次期計画のレビュー · مراجعة خطة التصميم"
      }
    }

    var active = demo
    if let index = active.sources.first?.rows.firstIndex(where: { $0.joinID != nil }) {
      active.sources[0].rows[index].interval = .timed(
        now.addingTimeInterval(-300), now.addingTimeInterval(1500))
    }
    var stale = narrow
    if !stale.sources.isEmpty {
      stale.sources[0].success = now.addingTimeInterval(-1860)
      stale.sources[0].failed = true
    }

    for (family, name, regular, compact) in [
      (
        WidgetFamily.systemSmall, "small", CGSize(width: 170, height: 170),
        CGSize(width: 150, height: 150)
      ),
      (.systemMedium, "medium", CGSize(width: 364, height: 170), CGSize(width: 320, height: 150)),
      (.systemLarge, "large", CGSize(width: 364, height: 382), CGSize(width: 320, height: 320)),
    ] {
      // This Mac reported a 344 pt large widget. Include narrower half-grid cases too.
      let desktop = CGSize(
        width: family == .systemSmall ? 164 : 344,
        height: family == .systemLarge ? 344 : 164)
      var samples = [
        ("desktop", demo, desktop, ColorScheme.dark, false),
        ("light", demo, regular, ColorScheme.light, false),
        ("dark", active, regular, .dark, false),
        ("stale", stale, compact, ColorScheme.dark, false),
        ("compact-rtl", narrow, compact, .light, true),
      ]
      if let events = demo.sources.first?.rows {
        var split = demo
        split.sources[0].rows = Array(events.suffix(1))
        samples.append(("sparse", split, desktop, .dark, false))
        split.sources[0].rows = events.filter { $0.joinID != nil } + events.suffix(2)
        samples.append(("tomorrow", split, regular, .dark, false))
        if let day = events.first(where: {
          if case .allDay = $0.interval { return true }
          return false
        }) {
          split.sources[0].rows.append(
            ScheduleRow(
              id: UUID(), title: "Order samples", color: "#4285F4", interval: day.interval,
              isTask: true))
          samples.append(("tasks", split, desktop, .light, false))
          if family != .systemMedium {
            split.sources[0].rows = split.sources[0].rows.filter { $0.isTask }
            samples.append(("task-only", split, desktop, .dark, false))
            split.sources[0].rows = []
            samples.append(("empty", split, desktop, .light, false))
          }
        }
      }
      if family == .systemMedium,
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: now)
      {
        var selected = Snapshot.demo(at: now)
        let day = CalendarDay(tomorrow)
        if let interval = Interval.taskDay(day.rawValue) {
          selected.sources[0].rows.append(
            ScheduleRow(
              id: UUID(), title: "Confirm lunch order", color: "#4285F4", interval: interval,
              isTask: true))
        }
        samples.append(("selected", selected, desktop, .dark, false))
        selected.sources[0].rows = []
        samples.append(("selected-empty", selected, compact, .light, false))
      }
      for (suffix, snapshot, size, scheme, rtl) in samples {
        let picked =
          suffix.hasPrefix("selected")
          ? Calendar.current.date(byAdding: .day, value: 1, to: now).map { CalendarDay($0) } : nil
        let sample = ScheduleView(
          snapshot: snapshot, date: now, family: family, selectedDay: picked
        )
        .padding(16)
        .frame(width: size.width, height: size.height)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .environment(\.colorScheme, scheme)
        .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
        let renderer = ImageRenderer(content: sample)
        renderer.scale = 2
        guard let image = renderer.cgImage,
          image.width == Int(size.width * 2), image.height == Int(size.height * 2),
          let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: output.appendingPathComponent("\(name)-\(suffix).png"), options: .atomic)
      }
    }
  }
}
