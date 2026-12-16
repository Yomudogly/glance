import AppIntents
import AppKit
import CalendarCore
import WidgetKit

/// Scoped to the extension process. No account, event or action data is written here.
struct SelectDayIntent: AppIntent {
  static let title: LocalizedStringResource = "Show Day in Glance"
  static let isDiscoverable = false
  static let openAppWhenRun = false

  @Parameter(title: "Day") var day: String
  @Parameter(title: "Widget size") var size: String

  init() {}

  init(day: CalendarDay?, family: WidgetFamily) {
    self.day = day?.rawValue ?? "overview"
    self.size = family == .systemLarge ? "large" : "medium"
  }

  static func selection(for family: WidgetFamily) -> DaySelection {
    family == .systemMedium ? read(size: "medium") : DaySelection()
  }

  private static func read(size: String) -> DaySelection {
    guard let data = UserDefaults.standard.data(forKey: "selection." + size),
      let selection = try? JSONDecoder().decode(DaySelection.self, from: data)
    else { return DaySelection() }
    return selection
  }

  @MainActor
  func perform() async throws -> some IntentResult {
    guard size == "medium" else { return .result() }
    let target = CalendarDay(rawValue: day)
    guard target != nil || day == "overview" else { return .result() }
    var selection = Self.read(size: size)
    let route = selection.press(target, at: .now)
    UserDefaults.standard.set(try JSONEncoder().encode(selection), forKey: "selection." + size)
    // Highlighted cells are links. Handle repeated clicks delivered before the redraw, too.
    if let route { NSWorkspace.shared.open(route.url) }
    return .result()
  }
}
