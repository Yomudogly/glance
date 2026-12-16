import CalendarCore
import Foundation

/// Reserve room for day labels and whole click targets before distributing spare height.
struct AgendaPlan {
  struct Row {
    var item: Item
    var heading: String?
    var next: Bool
    var height: CGFloat
    var details = false
  }

  static let headingHeight: CGFloat = 17
  var rows: [Row] = []
  let hidden: Int

  init(
    _ agenda: Agenda, large: Bool, rowHeight: CGFloat, height: CGFloat, now: Date? = nil,
    selected: Bool = false
  ) {
    let next = agenda.items.first { !$0.allDay && !$0.ongoing && $0.start > (now ?? .distantPast) }?
      .id
    var remaining = height
    for day in [agenda.today, agenda.tomorrow] where !day.isEmpty {
      let tomorrow = day[0].tomorrow
      // The medium toolbar already labels the first visible day.
      var heading: String? = large || !rows.isEmpty ? (tomorrow ? "Tomorrow" : "Today") : nil
      let titleSpace = heading == nil ? 0 : Self.headingHeight
      let timed = day.filter { !$0.allDay }
      let meetings: [Item]
      if selected, let now {
        // Put current/upcoming meetings before history when a busy day overflows.
        meetings = timed.filter { $0.end > now } + timed.filter { $0.end <= now }
      } else {
        meetings = timed
      }
      let tasks = day.filter { $0.row.isTask }
      var capacity = Int(max(0, remaining - titleSpace) / rowHeight)
      if !tomorrow, meetings.isEmpty, agenda.tomorrow.contains(where: { !$0.allDay }),
        !tasks.isEmpty || !large
      {
        // Reserve the next meeting before filling the available space with date-only items.
        capacity = max(0, Int((remaining - titleSpace - Self.headingHeight) / rowHeight) - 1)
      }
      var candidates = [Item]()
      let prioritySlots = (meetings.isEmpty ? 0 : 1) + (tasks.isEmpty ? 0 : 1)
      if capacity > prioritySlots,
        let allDay = day.first(where: { $0.allDay && !$0.row.isTask })
      {
        candidates.append(allDay)
      }
      candidates += meetings.prefix(1)
      candidates += tasks.prefix(1)
      candidates += meetings.dropFirst()
      candidates += tasks.dropFirst()
      if selected {
        candidates += day.filter { $0.allDay && !$0.row.isTask && !candidates.contains($0) }
      }
      for item in candidates.prefix(capacity) {
        let extra = heading == nil ? 0 : titleSpace
        guard remaining >= rowHeight + extra else { break }
        rows.append(Row(item: item, heading: heading, next: item.id == next, height: rowHeight))
        heading = nil
        remaining -= rowHeight + extra
      }
    }
    hidden = agenda.items.count - rows.count
    for index in rows.indices where rows[index].next || rows[index].item.ongoing {
      if remaining >= 7 {
        rows[index].details = true
        rows[index].height += 7
        remaining -= 7
      }
    }
    for index in rows.indices where !rows[index].details && rows[index].item.row.location != nil {
      if remaining >= 7 {
        rows[index].details = true
        rows[index].height += 7
        remaining -= 7
      }
    }
    if !rows.isEmpty {
      let padding = min(6, remaining / CGFloat(rows.count))
      for index in rows.indices { rows[index].height += padding }
    }
  }
}
