import CalendarCore
import Foundation
import Testing

@testable import DayviewServices

struct ProjectionTests {
  let now = Date(timeIntervalSince1970: 1_799_999_000)
  let eventURL = URL(
    string: "https://calendar.google.com/calendar/event?eid=ZHVtbXk%3D&ctz=Asia%2FBangkok")!
  let room = URL(string: "https://example.zoom.us/j/123456789?pwd=synthetic")!

  func event() -> GoogleEvent {
    GoogleEvent(
      id: "provider-id", start: .timed(now.addingTimeInterval(300), zone: "UTC"),
      end: .timed(now.addingTimeInterval(2100), zone: "UTC"),
      summary: "Quarterly draft", location: "West wing", eventURL: eventURL, meetingURL: room)
  }

  func saved(_ events: [GoogleEvent]) -> Library {
    var library = Library()
    library.add(Identity(subject: "subject-id", email: "synthetic@example.invalid"))
    library.accounts[0].reconcile(
      [
        GoogleCalendar(
          id: "primary-id", label: "Engineering", role: "owner",
          primary: true, backgroundColor: "#aaaaaa")
      ], now: now)
    library.accounts[0].replace(
      "primary-id", events: events,
      coverage: DateInterval(start: now.addingTimeInterval(-86400), duration: 7 * 86400), at: now,
      location: true)
    return library
  }

  func first(_ library: Library) throws -> ScheduleRow {
    try #require(
      library.project(at: now, fixture: nil, syncing: false).snapshot.sources.first?.rows.first)
  }

  @Test func changedRoomFallbackAndStableKeys() throws {
    var record = event()
    var library = saved([record])
    let original = try first(library)
    let open = Route.event(try #require(original.eventID))
    let join = Route.join(try #require(original.joinID))
    #expect(library.resolve(open, now: now)?.url == eventURL)
    #expect(library.resolve(join, now: now)?.url == room)
    #expect(library.resolve(join, now: now.addingTimeInterval(-301))?.url == eventURL)
    #expect(library.resolve(join, now: now.addingTimeInterval(1800))?.url == eventURL)
    #expect(library.resolve(join, now: now.addingTimeInterval(2100))?.url == eventURL)
    #expect(library.resolve(open, now: now.addingTimeInterval(86400))?.url == Destination.calendar)
    let coverage = try #require(library.accounts.first?.windows["primary-id"]?.coverage)
    library.accounts[0].replace(
      "primary-id", events: [record], coverage: coverage, at: now, location: true)
    #expect(try first(library) == original)
    record.meetingURL = URL(string: "https://meet.google.com/abc-defg-hij")
    library.accounts[0].replace(
      "primary-id", events: [record], coverage: coverage, at: now, location: true)
    let changed = try first(library)
    #expect(changed.joinID != original.joinID)
    #expect(changed.eventID == original.eventID)
    #expect(library.resolve(join, now: now)?.url == eventURL)
    #expect(
      library.resolve(.join(try #require(changed.joinID)), now: now)?.url == record.meetingURL)
    library.accounts[0].select([])
    #expect(library.resolve(open, now: now)?.url == Destination.calendar)
    #expect(library.resolve(join, now: now)?.url == Destination.calendar)
  }

  @Test func privacyStripsFieldsAndRetiresActions() throws {
    var library = saved([event()])
    let original = try first(library)
    let open = Route.event(try #require(original.eventID))
    let join = Route.join(try #require(original.joinID))
    var prefs = Preferences()
    prefs.privacy = true
    prefs.showLocation = true
    library.change(prefs)
    let result = library.project(at: now, fixture: nil, syncing: false)
    let bytes = try JSONEncoder().encode(result.snapshot)
    let text = String(decoding: bytes, as: UTF8.self)
    for key in [
      "Quarterly", "West wing", "provider-id", "subject-id", "primary-id", "Engineering",
      "synthetic",
      "@", "zoom.us", "eid=", "aaaaaa", "pwd", "joinID", "eventID",
    ] {
      #expect(!text.contains(key))
    }
    #expect(result.labels.isEmpty)
    #expect(try first(library).title == "Busy")
    #expect(library.resolve(open, now: now)?.url == Destination.calendar)
    #expect(library.resolve(join, now: now)?.url == Destination.calendar)
    library.change(Preferences())
    #expect(library.resolve(join, now: now)?.url == Destination.calendar)
    #expect(try first(library).eventID != original.eventID)
  }

  @Test func preferencesProtectPrivateAndRestrictedSummaries() throws {
    var record = event()
    for visibility in ["confidential", "private"] {
      record.visibility = visibility
      let row = try first(saved([record]))
      #expect(row.title == "Busy")
      #expect(row.color == nil && row.location == nil)
      #expect(row.eventID == nil && row.joinID == nil)
    }
    record.visibility = "default"
    for title in [
      nil, "Busy", "https://example.invalid", "Call person@example.invalid", "Passcode 1234",
    ] {
      record.summary = title
      #expect(try first(saved([record])).title == "Busy")
    }
    record = event()
    record.response = "declined"
    var library = saved([record])
    #expect(
      library.project(at: now, fixture: nil, syncing: false).snapshot.sources.first?.rows.isEmpty
        == true)
    library.preferences.showDeclined = true
    #expect(try first(library).joinID == nil)
    record.response = "tentative"
    library = saved([record])
    #expect(try first(library).tentative)
    library.preferences.showTentative = false
    #expect(
      library.project(at: now, fixture: nil, syncing: false).snapshot.sources.first?.rows.isEmpty
        == true)
  }

  @Test func noProviderFieldsAndOnlyTypedShortcuts() throws {
    let library = saved([event()])
    let text = String(
      decoding: try JSONEncoder().encode(
        library.project(at: now, fixture: nil, syncing: false).snapshot), as: UTF8.self)
    for key in [
      "provider-id", "primary-id", "Engineering", "synthetic", "subject-id", "example.invalid",
      "https:", "pwd",
    ] {
      #expect(!text.contains(key))
    }
    #expect(
      library.resolve(.new, now: now)?.url.absoluteString
        == "https://calendar.google.com/calendar/r/eventedit?action=TEMPLATE")
    #expect(
      library.resolve(.calendar, now: now)?.url.absoluteString
        == "https://calendar.google.com/calendar/")
    #expect(library.resolve(.refresh, now: now) == nil)
  }
}

extension ProjectionTests {
  @Test func taskClicksOpenOnlyTheirValidatedCalendarDay() throws {
    var library = saved([])
    let window = FetchWindow(at: now)
    let day = CalendarDay(now)
    let tomorrow = CalendarDay(now.addingTimeInterval(86400))
    let url = URL(
      string: "https://calendar.google.com/calendar/r/day/"
        + day.rawValue.split(separator: "-").map { String(Int($0)!) }.joined(separator: "/"))!
    #expect(library.resolve(.day(day), now: now)?.url == url)
    #expect(
      library.resolve(.day(try #require(CalendarDay(rawValue: "2028-02-29"))), now: now)?.url
        .absoluteString == "https://calendar.google.com/calendar/r/day/2028/2/29")
    var feed = TaskFeed()
    try feed.replace(
      "list", tasks: [GoogleTask(id: "secret-id", title: "Task", day: day.rawValue)],
      window: window, at: now)
    library.accounts[0].taskFeed = feed
    let key = try #require(feed.lists["list"]?.rows["secret-id"]?.id)
    let route = try #require(feed.lists["list"]?.rows["secret-id"]?.openRoute)
    #expect(route == .task(key))
    #expect(library.resolve(route, now: now)?.url == url)
    #expect(library.resolve(.event(key), now: now)?.url == Destination.calendar)
    #expect(library.resolve(route, now: now.addingTimeInterval(86400))?.url == Destination.calendar)
    var hidden = Preferences()
    hidden.privacy = true
    library.change(hidden)
    #expect(library.resolve(route, now: now)?.url == Destination.calendar)
    library.change(Preferences())
    #expect(library.resolve(route, now: now)?.url == Destination.calendar)
    try feed.replace(
      "list", tasks: [GoogleTask(id: "secret-id", title: "Task", day: tomorrow.rawValue)],
      window: window, at: now)
    library.accounts[0].taskFeed = feed
    #expect(library.resolve(route, now: now)?.url == Destination.calendar)
    let moved = try #require(feed.lists["list"]?.rows["secret-id"]?.openRoute)
    #expect(library.resolve(moved, now: now) == library.resolve(.day(tomorrow), now: now))
    library.accounts[0].taskFeed = nil
    #expect(library.resolve(moved, now: now)?.url == Destination.calendar)
  }
}
