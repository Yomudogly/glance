import Foundation
import Testing

@testable import CalendarCore

struct ScheduleTests {
  private func zone(_ identifier: String) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: identifier)!
    return calendar
  }
  private var ny: Calendar { zone("America/New_York") }
  private var bangkok: Calendar { zone("Asia/Bangkok") }
  private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
  private var now: Date { date("2026-05-08T09:55:00-04:00") }
  private func call(_ title: String, _ start: TimeInterval, _ end: TimeInterval) -> ScheduleRow {
    ScheduleRow(
      id: UUID(), eventID: UUID(), joinID: UUID(), title: title,
      interval: .timed(now.addingTimeInterval(start), now.addingTimeInterval(end)))
  }
  private func snapshot(_ rows: [ScheduleRow], at instant: Date? = nil) -> Snapshot {
    let instant = instant ?? now
    let window = DateInterval(start: instant.addingTimeInterval(-86400), duration: 9 * 86400)
    return Snapshot(
      produced: instant, zone: ny.timeZone.identifier, state: .ready,
      sources: [ScheduleSource(success: instant, coverage: window, rows: rows)])
  }

  @Test func rankingAndDenseDays() {
    let allDay = ScheduleRow(
      id: UUID(), title: "Trip", interval: .allDay("2026-05-08", "2026-05-09"))
    let active = [call("Long", -3600, 2400), call("Short", -1200, 600)]
    let upcoming = (1...40).map { call("Meeting \($0)", 1800, 3600) }
    let input = snapshot(upcoming + active + [allDay, call("Ended", -30, 0)])
    let rows = input.agenda(at: now, calendar: ny).today
    #expect(rows.count == 43)
    #expect(rows.prefix(3).map(\.row.title) == ["Trip", "Short", "Long"])
    #expect(rows.filter(\.ongoing).count == 2)
    #expect(rows.dropFirst(3).map(\.id) == upcoming.map(\.id).sorted())
  }

  @Test func joinWindowAndCurrentStatus() {
    let meeting = call("Video", 300, 2100)
    var declined = call("Declined", 300, 3600)
    declined.declined = true
    let input = snapshot([meeting, declined, call("Later", 3900, 4500)])
    func items(_ offset: TimeInterval) -> [Item] {
      input.agenda(at: now.addingTimeInterval(offset), calendar: ny).items
    }
    #expect(items(-301).allSatisfy { $0.row.joinID == nil })
    #expect(items(-300).filter(\.canJoin).map(\.id) == [meeting.id])
    #expect(items(0).first?.ongoing == false)
    #expect(items(300).first?.ongoing == true)
    #expect(items(2100).map(\.row.title) == ["Declined", "Later"])
    #expect(items(2100).allSatisfy { !$0.canJoin })
  }

  @Test func timeZonesAndExclusiveAllDayEnd() {
    let row = ScheduleRow(
      id: UUID(), joinID: UUID(), title: "Trip",
      interval: .allDay("2026-05-08", "2026-05-10"))
    let input = snapshot([row])
    let agenda = input.agenda(at: now, calendar: ny)
    #expect(agenda.today.first?.start == date("2026-05-08T00:00:00-04:00"))
    #expect(agenda.tomorrow.first?.continuing == true)
    #expect(Set(agenda.items.map(\.id)).count == 2)
    #expect(agenda.items.allSatisfy { !$0.canJoin && !$0.ongoing })
    let abroad = input.agenda(at: now, calendar: bangkok)
    #expect(abroad.today.first?.start == date("2026-05-08T00:00:00+07:00"))
    let lastDay = input.agenda(at: date("2026-05-09T00:00:00+07:00"), calendar: bangkok)
    #expect(lastDay.today.first?.continuing == true)
    #expect(lastDay.tomorrow.isEmpty)
    let finalInstant = date("2026-05-10T00:00:00+07:00")
    #expect(
      snapshot([row], at: finalInstant).agenda(at: finalInstant, calendar: bangkok).items.isEmpty)
  }

  @Test func overnightGroupTransitions() {
    let meeting = call("Overnight", -12 * 3600, 18 * 3600)
    let input = snapshot([meeting])
    let agenda = input.agenda(at: now, calendar: ny)
    #expect(agenda.items.count == 1)
    #expect(agenda.today.first?.ongoing == true)
    #expect(agenda.today.first?.continuing == true)
    let nextDay = input.agenda(at: date("2026-05-09T00:00:00-04:00"), calendar: ny)
    #expect(nextDay.today.count == 1)
    #expect(nextDay.today.first?.continuing == true)
    #expect(nextDay.today.first?.canJoin == false)
  }

  @Test func dayLengthsHonorDST() throws {
    for (first, last, hours) in [
      ("2026-03-08", "2026-03-09", 23), ("2026-11-01", "2026-11-02", 25),
    ] {
      let start = try #require(ny.localDay(first))
      let row = ScheduleRow(id: UUID(), title: "DST", interval: .allDay(first, last))
      let input = snapshot([row], at: start)
      let item = try #require(input.agenda(at: start, calendar: ny).today.first)
      #expect(item.end.timeIntervalSince(item.start) == Double(hours * 3600))
      let tomorrow = try #require(ny.localDay(last))
      let nearMidnight = tomorrow.addingTimeInterval(-3600)
      let timeline = snapshot([row], at: nearMidnight).timeline(from: nearMidnight, calendar: ny)
      #expect(timeline.contains(tomorrow))
    }
  }

  @Test func perSourceHealth() {
    var input = snapshot([call("Stale", 0, 3600)])
    input.sources[0].success = now.addingTimeInterval(-1800)
    input.sources.append(contentsOf: snapshot([call("Fresh", 0, 3600)]).sources)
    let agenda = input.agenda(at: now, calendar: ny)
    #expect(agenda.updated == now.addingTimeInterval(-1800))
    #expect(agenda.stale)
    #expect(agenda.items.filter(\.canJoin).map(\.row.title) == ["Fresh"])
    #expect(agenda.items.allSatisfy { $0.row.eventID != nil })
    input.sources[0].success = now.addingTimeInterval(-86400)
    let partial = input.agenda(at: now, calendar: ny)
    #expect(partial.partial)
    #expect(partial.items.map(\.row.title) == ["Fresh"])
    input.sources[1].failed = true
    let failed = input.agenda(at: now, calendar: ny)
    #expect(failed.stale && failed.partial)
    #expect(failed.items.first?.row.joinID == nil)
    #expect(input.agenda(at: now.addingTimeInterval(86400), calendar: ny).state == .refresh)
  }

  @Test func emptyNeedsCompleteCoverageAndLoadingIsBounded() {
    var input = snapshot([])
    #expect(input.agenda(at: now, calendar: ny).state == .ready)
    #expect(input.agenda(at: now.addingTimeInterval(1800), calendar: ny).state == .retry)
    input.sources[0].coverage.end = now.addingTimeInterval(3600)
    #expect(input.agenda(at: now, calendar: ny).state == .retry)
    #expect(input.agenda(at: now.addingTimeInterval(3600), calendar: ny).state == .refresh)
    input.state = .loading
    #expect(input.agenda(at: now.addingTimeInterval(179), calendar: ny).state == .loading)
    #expect(input.agenda(at: now.addingTimeInterval(180), calendar: ny).state == .retry)
    for state: ScheduleState in [.connect, .choose, .retry, .reconnect, .refresh] {
      input.state = state
      #expect(input.agenda(at: now, calendar: ny).state == state)
    }
  }

  @Test func timelineIncludesBoundariesAndCoalesces() {
    let input = snapshot([call("Call", 1200, 2400), call("Same time", 1200, 2460)])
    let timeline = input.timeline(from: now, calendar: ny)
    #expect(timeline.first == now)
    #expect(timeline.contains(now.addingTimeInterval(600)))
    #expect(timeline.contains(now.addingTimeInterval(1200)))
    #expect(timeline.contains(now.addingTimeInterval(1800)))
    #expect(timeline.contains(now.addingTimeInterval(2460)))
    #expect(timeline.contains(date("2026-05-09T00:00:00-04:00")))
    #expect(timeline.last == now.addingTimeInterval(86400))
    #expect(zip(timeline, timeline.dropFirst()).allSatisfy { $1.timeIntervalSince($0) >= 300 })
  }

  @Test func meetingJustAfterStalenessStillBecomesCurrent() {
    let input = snapshot([call("Close to a change", 1801, 7200)])
    let timeline = input.timeline(from: now, calendar: ny)
    #expect(timeline.contains(now.addingTimeInterval(1800)))
    #expect(timeline.contains(now.addingTimeInterval(2100)))
    #expect(timeline.contains(now.addingTimeInterval(7200)))
    #expect(timeline == timeline.sorted())
  }

  @Test func demoAndValidation() throws {
    let demo = Snapshot.demo(at: now, calendar: ny)
    #expect(demo.demo)
    #expect(demo.validate())
    #expect(demo.agenda(at: now, calendar: ny).items.contains { $0.canJoin })
    let data = try JSONEncoder().encode(demo)
    let copy = try JSONDecoder().decode(Snapshot.self, from: data)
    #expect(copy == demo)
    var invalid = demo
    invalid.schema += 1
    #expect(!invalid.validate())
    invalid = demo
    invalid.sources.append(contentsOf: demo.sources)
    #expect(!invalid.validate())
    invalid = demo
    invalid.sources[0].rows[0].interval = .allDay("2026-02-29", "2026-03-02")
    #expect(!invalid.validate())
    invalid.sources[0].rows[0].interval = .timed(now, now)
    #expect(!invalid.validate())
    invalid.sources[0].rows[0].interval = .allDay("2024-02-29", "2024-03-01")
    #expect(invalid.validate())
    invalid.sources[0].rows[0].title = String(repeating: "a", count: 4097)
    #expect(!invalid.validate())
  }

  @Test func clockOverridesAndTravel() {
    let locale = Locale(identifier: "en_US_POSIX")
    #expect(ClockStyle.twelve.format(now, timeZone: ny.timeZone, locale: locale) == "9:55 AM")
    #expect(ClockStyle.twentyFour.format(now, timeZone: ny.timeZone, locale: locale) == "09:55")
    #expect(
      ClockStyle.twentyFour.format(now, timeZone: bangkok.timeZone, locale: locale) == "20:55")
    #expect(!ClockStyle.system.format(now, timeZone: bangkok.timeZone, locale: locale).isEmpty)
  }
}
