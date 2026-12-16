import CalendarCore
import Foundation
import Testing

struct RouteTests {
  @Test func roundTrip() {
    for route in [
      Route.calendar, .new, .refresh, .accounts, .calendars, .event(UUID()), .join(UUID()),
    ] {
      #expect(Route(route.url) == route)
    }
  }

  @Test func exactGrammar() throws {
    let key = UUID().uuidString
    for remainder in [
      "calendar/", "calendar?x=1", "calendar#", "calendar:80", "me@calendar", "CALENDAR",
      "settings", "settings/accounts/", "settings/remove", "refresh/now", "new?email=secret",
      "event/" + key + "/more", "join/" + key + "?url=https://example.invalid",
      "join/" + key + "#", "join/%41" + key.dropFirst(), "join/" + key + "/",
      "event/https://example.invalid", "event/email@example.invalid",
      "event/" + String(repeating: "a", count: 1024),
    ] {
      let url = try #require(URL(string: "dayview-local://" + remainder))
      #expect(Route(url) == nil)
    }
    #expect(Route(try #require(URL(string: "https://calendar"))) == nil)
  }

  @Test func corruptAndOversizedSnapshots() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    #expect(SharedFile.read(from: file) == nil)
    var sample = Snapshot.demo(at: Date())
    try JSONEncoder().encode(sample).write(to: file)
    #expect(SharedFile.read(from: file) == sample)
    sample.schema += 1
    try JSONEncoder().encode(sample).write(to: file)
    #expect(SharedFile.read(from: file) == nil)
    try Data("truncated".utf8).write(to: file)
    #expect(SharedFile.read(from: file) == nil)
    sample.schema -= 1
    var data = try JSONEncoder().encode(sample)
    data.append(Data(repeating: 32, count: SharedFile.limit))
    try data.write(to: file)
    #expect(SharedFile.read(from: file) == nil)
  }
}
