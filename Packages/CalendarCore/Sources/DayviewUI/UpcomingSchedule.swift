import CalendarCore
import Foundation

/// One occurrence per week-ahead list, even when it crosses midnight.
struct UpcomingSchedule {
  struct Day {
    let date: Date
    let offset: Int
    let items: [Item]

    var heading: String {
      switch offset {
      case 0: return "Today"
      case 1: return "Tomorrow"
      default: return date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
      }
    }
  }

  let days: [Day]
  let partial: Bool
  var first: Item? { days.first?.items.first }
  var count: Int { days.reduce(0) { $0 + $1.items.count } }

  init(snapshot: Snapshot, overview: Agenda, now: Date, calendar: Calendar = .current) {
    var results = [Day]()
    var seen = Set<UUID>()
    var incomplete = overview.partial
    let start = calendar.startOfDay(for: now)
    if overview.state == .ready || overview.state == .retry {
      for offset in 0..<7 {
        guard let date = calendar.date(byAdding: .day, value: offset, to: start) else {
          incomplete = true
          break
        }
        let rows: [Item]
        switch offset {
        case 0: rows = overview.today
        case 1: rows = overview.tomorrow
        default:
          let day = snapshot.agenda(on: date, at: now, calendar: calendar)
          if day.partial || day.state == .refresh { incomplete = true }
          rows = day.items
        }
        let unique = rows.filter { seen.insert($0.row.id).inserted }
        guard !unique.isEmpty else { continue }
        // Keep the next meeting first and give a dated task space before later meetings.
        let meetings = unique.filter { !$0.allDay }
        let tasks = unique.filter { $0.row.isTask }
        var ordered = Array(meetings.prefix(1))
        ordered += tasks.prefix(1)
        ordered += unique.filter { $0.allDay && !$0.row.isTask }
        ordered += meetings.dropFirst()
        ordered += tasks.dropFirst()
        results.append(Day(date: date, offset: offset, items: ordered))
      }
    }
    days = results
    partial = incomplete
  }
}

/// Reserve space for whole rows, day headings and the overflow link before drawing.
struct ScheduleList {
  struct Entry: Identifiable {
    var row: AgendaPlan.Row
    let day: Date
    var id: UUID { row.item.id }
  }

  static let headingHeight: CGFloat = 21
  static let overflowHeight: CGFloat = 24
  var entries = [Entry]()
  let hidden: Int

  init(schedule: UpcomingSchedule, height: CGFloat) {
    let next = schedule.days.lazy.flatMap(\.items).first { !$0.allDay && !$0.ongoing }?.id
    var available = height
    let count = schedule.count
    outer: for day in schedule.days {
      for (index, item) in day.items.enumerated() {
        let heading = index == 0 ? day.heading : nil
        let overhead: CGFloat = heading == nil ? 0 : Self.headingHeight
        let detailed = item.ongoing || item.id == next
        let rowHeight: CGFloat = detailed ? 50 : 32
        let reserve: CGFloat = entries.count + 1 < count ? Self.overflowHeight : 0
        guard available >= rowHeight + overhead + reserve else { break outer }
        let row = AgendaPlan.Row(
          item: item, heading: heading, next: item.id == next,
          height: rowHeight, details: detailed)
        entries.append(Entry(row: row, day: day.date))
        available -= rowHeight + overhead
      }
    }
    hidden = count - entries.count
    if hidden > 0 { available -= Self.overflowHeight }
    for i in entries.indices where entries[i].row.details && available >= 12 {
      entries[i].row.height += 12
      available -= 12
    }
    if !entries.isEmpty {
      let extra = min(5, max(0, floor(available / CGFloat(entries.count))))
      for i in entries.indices { entries[i].row.height += extra }
    }
  }
}
