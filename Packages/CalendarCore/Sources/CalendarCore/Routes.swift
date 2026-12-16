import Foundation

public enum Route: Sendable, Equatable {
  case calendar, new, accounts, calendars, refresh
  case day(CalendarDay)
  case task(UUID)
  case event(UUID)
  case join(UUID)

  public init?(_ url: URL) {
    let raw = url.absoluteString
    guard raw.utf8.count <= 96, raw.hasPrefix(Self.prefix), url.baseURL == nil else { return nil }
    switch raw.dropFirst(Self.prefix.count) {
    case "calendar": self = .calendar
    case "new": self = .new
    case "settings/accounts": self = .accounts
    case "settings/calendars": self = .calendars
    case "refresh": self = .refresh
    default:
      let parts = raw.dropFirst(Self.prefix.count).split(
        separator: "/", omittingEmptySubsequences: false)
      guard parts.count == 2 else { return nil }
      if parts[0] == "day" {
        guard let date = CalendarDay(rawValue: String(parts[1])) else { return nil }
        self = .day(date)
        return
      }
      guard parts[1].utf8.count == 36,
        let id = UUID(uuidString: String(parts[1])),
        parts[1].uppercased() == id.uuidString
      else { return nil }
      switch parts[0] {
      case "task": self = .task(id)
      case "event": self = .event(id)
      case "join": self = .join(id)
      default: return nil
      }
    }
  }

  private static let prefix = "dayview-local://"
  public var url: URL {
    let path =
      switch self {
      case .calendar: "calendar"
      case .new: "new"
      case .accounts: "settings/accounts"
      case .calendars: "settings/calendars"
      case .refresh: "refresh"
      case .day(let date): "day/" + date.rawValue
      case .task(let id): "task/" + id.uuidString
      case .event(let id): "event/" + id.uuidString
      case .join(let id): "join/" + id.uuidString
      }
    return URL(string: Self.prefix + path)!
  }
}

extension ScheduleRow {
  public var openRoute: Route? {
    if isTask { return .task(id) }
    return eventID.map(Route.event)
  }
}
