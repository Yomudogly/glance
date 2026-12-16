import CalendarCore
import Foundation

public struct Preferences: Codable, Sendable, Equatable {
  public var clock = ClockStyle.system
  public var showAllDay = true
  public var showDeclined = false
  public var showTentative = true
  public var showLocation = false
  public var privacy = false
  public var redactPrivate = true
  public var showMenu = true
  public var countdown = false
  public var hideCountdown = true
  public var defaultAccount: UUID?
  public init() {}
}

public struct Account: Identifiable, Codable, Sendable, Equatable {
  public let id: UUID
  let issuer: String
  public let subject: String
  public var email: String
  public var calendars: [GoogleCalendar] = []
  public var selected = Set<String>()
  public var problem: String?
  public var lastAttempt: Date?
  public var lastComplete: Date?
  public var reconnect = false
  public var palette = GooglePalette()
  var didSelectPrimary = false
  var listed: Date?
  var colored: Date?
  var cooldown: Date?
  var sourceCooldowns = [String: Date]()
  var windows: [String: Window] = [:]
  public var denied = Set<String>()
  public var pendingRemoval = false
  var taskFeed: TaskFeed?
  public var tasksEnabled: Bool { taskFeed != nil }
  public var tasksNeedConsent: Bool { taskFeed?.needsConsent == true }
  public var tasksProblem: String? { taskFeed?.problem }

  init(_ identity: Identity) {
    id = UUID()
    issuer = identity.issuer
    subject = identity.subject
    email = identity.email
    taskFeed = identity.tasksGranted ? TaskFeed() : nil
  }

  mutating func reconcile(_ list: [GoogleCalendar], now: Date) {
    let permitted = Set(list.filter(\.readable).map(\.id))
    if !didSelectPrimary {
      selected = Set(list.filter { $0.primary && $0.readable }.prefix(1).map(\.id))
      didSelectPrimary = true
    }
    calendars = list
    listed = now
    denied.formIntersection(permitted)
    select(selected.intersection(permitted))
  }

  mutating func select(_ ids: Set<String>) {
    selected = ids.intersection(calendars.filter(\.readable).map(\.id))
    windows = windows.filter { selected.contains($0.key) }
    denied.formIntersection(selected)
    sourceCooldowns = sourceCooldowns.filter { selected.contains($0.key) }
  }

  mutating func replace(
    _ calendar: String, events: [GoogleEvent], coverage: DateInterval,
    at date: Date, location: Bool
  ) {
    let prior = windows[calendar]?.entries ?? [:]
    var entries: [String: Occurrence] = [:]
    for var event in events
    where event.status != "cancelled" && event.eventType != "workingLocation" {
      if !location { event.location = nil }
      entries[event.id] = Occurrence(event, prior: prior[event.id])
    }
    denied.remove(calendar)
    sourceCooldowns[calendar] = nil
    windows[calendar] = Window(coverage: coverage, success: date, entries: entries)
  }
}

struct Window: Codable, Sendable, Equatable {
  var coverage: DateInterval
  var success: Date
  var failed = false
  var entries: [String: Occurrence]

  var emptySource: ScheduleSource {
    ScheduleSource(success: success, coverage: coverage, failed: failed, rows: [])
  }
}

/// The app-only occurrence is also the action index. Keys are unrelated to provider identifiers.
struct Occurrence: Codable, Sendable, Equatable {
  var id: UUID
  var eventKey: UUID
  var joinKey: UUID
  var previousJoins: [UUID]
  var event: GoogleEvent

  init(_ event: GoogleEvent, prior: Occurrence? = nil) {
    self.event = event
    id = prior?.id ?? UUID()
    eventKey = prior?.eventURL == event.eventURL ? prior?.eventKey ?? UUID() : UUID()
    joinKey = prior?.event.meetingURL == event.meetingURL ? prior?.joinKey ?? UUID() : UUID()
    previousJoins = prior?.previousJoins ?? []
    if let prior, prior.joinKey != joinKey {
      previousJoins = Array(([prior.joinKey] + previousJoins).prefix(4))
    }
  }

  var eventURL: URL? { GoogleLinks.event(event.eventURL?.absoluteString) }

  func row(_ prefs: Preferences, color: String) -> ScheduleRow? {
    let declined = event.response == "declined"
    let tentative = event.response == "tentative" || event.status == "tentative"
    guard !declined || prefs.showDeclined, !tentative || prefs.showTentative,
      event.status != "cancelled", event.eventType != "workingLocation"
    else { return nil }
    let interval: Interval
    let timed: Bool
    switch (event.start, event.end) {
    case (.timed(let a, _), .timed(let b, _)) where a < b:
      interval = .timed(a, b)
      timed = true
    case (.day(let a), .day(let b)) where prefs.showAllDay && a < b:
      interval = .allDay(a, b)
      timed = false
    default: return nil
    }
    let raw = GoogleLinks.summary(event.summary) ?? ""
    let restricted = !["default", "public"].contains(event.visibility)
    let hidden =
      prefs.privacy || (prefs.redactPrivate && restricted)
      || raw.isEmpty || raw.utf8.count > 4096 || raw.lowercased() == "busy"
    guard !hidden else { return ScheduleRow(id: id, title: "Busy", interval: interval) }
    let meeting = GoogleLinks.meeting(event.meetingURL?.absoluteString)
    return ScheduleRow(
      id: id, eventID: eventURL == nil ? nil : eventKey,
      joinID: timed && !declined && meeting != nil ? joinKey : nil, title: raw,
      location: prefs.showLocation ? GoogleLinks.location(event.location) : nil,
      color: color, interval: interval, declined: declined, tentative: tentative)
  }
}

struct Library: Codable, Equatable, Sendable {
  var schema = 1
  var preferences = Preferences()
  var accounts: [Account] = []
  var demo = false

  mutating func add(_ identity: Identity) {
    demo = false
    if let index = accounts.firstIndex(where: {
      $0.issuer == identity.issuer && $0.subject == identity.subject
    }) {
      accounts[index].email = identity.email
      accounts[index].reconnect = false
      accounts[index].problem = nil
      accounts[index].listed = nil
      accounts[index].taskFeed = identity.tasksGranted ? TaskFeed() : nil
    } else {
      accounts.append(Account(identity))
    }
  }

  mutating func purge(at now: Date) {
    for index in accounts.indices {
      if var feed = accounts[index].taskFeed {
        feed.lists = feed.lists.filter { !$0.value.health.expired(at: now) }
        if feed.emptyCoverage?.expired(at: now) == true { feed.emptyCoverage = nil }
        accounts[index].taskFeed = feed
      }
      accounts[index].windows = accounts[index].windows.filter {
        !$0.value.emptySource.expired(at: now)
      }
    }
  }

  mutating func change(_ next: Preferences) {
    let old = preferences
    preferences = next
    for i in accounts.indices {
      if old.privacy != next.privacy { accounts[i].taskFeed?.retireActions() }
      for key in accounts[i].windows.keys {
        guard var window = accounts[i].windows[key] else { continue }
        for (id, var entry) in window.entries {
          if !next.showLocation { entry.event.location = nil }
          // A once-hidden route must never become valid again after privacy is turned off.
          if entry.row(old, color: "")?.eventID != entry.row(next, color: "")?.eventID
            || entry.row(old, color: "")?.joinID != entry.row(next, color: "")?.joinID
          {
            entry.eventKey = UUID()
            entry.joinKey = UUID()
            entry.previousJoins = []
          }
          window.entries[id] = entry
        }
        accounts[i].windows[key] = window
      }
    }
  }
}
