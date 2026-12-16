import CalendarCore
import SwiftUI
import WidgetKit

extension Item {
  func description(clock: ClockStyle, selected: Date? = nil) -> String {
    let day =
      selected?.formatted(date: .complete, time: .omitted) ?? (tomorrow ? "Tomorrow" : "Today")
    let time =
      allDay ? (row.isTask ? "Task" : "All day") : "\(clock.format(start)) to \(clock.format(end))"
    let details = [
      day, time, ongoing ? "Now" : nil, continuing ? "Continues" : nil,
      row.declined ? "Declined" : nil, row.tentative ? "Tentative" : nil, row.title, row.location,
    ]
    return details.compactMap { $0 }.joined(separator: ", ")
  }
}

struct EventMark: View {
  let item: Item
  @Environment(\.widgetRenderingMode) private var mode

  var body: some View {
    HStack(spacing: 4) {
      if item.row.isTask {
        Image(systemName: "checklist")
      } else {
        Capsule().fill(color).frame(width: 3, height: item.allDay ? 10 : 14)
      }
      if item.row.declined {
        Image(systemName: "xmark.circle")
      } else if item.row.tentative {
        Image(systemName: "questionmark.circle")
      } else if item.continuing {
        Image(systemName: "arrow.turn.down.right")
      }
    }
    .font(.caption)
    .accessibilityHidden(true)
  }

  private var color: Color {
    mode == .fullColor ? Color(calendarHex: item.row.color) : .secondary
  }
}

extension Color {
  // On white, the system's default secondary label can be too faint for compact time digits.
  static var scheduleSecondary: Color { .primary.opacity(0.76) }
}

extension Color {
  public init(calendarHex: String?) {
    guard let hex = calendarHex, hex.count == 7,
      hex.first == "#", let value = UInt32(hex.dropFirst(), radix: 16)
    else {
      self = .secondary
      return
    }
    self.init(
      red: Double(value >> 16) / 255, green: Double((value >> 8) & 255) / 255,
      blue: Double(value & 255) / 255)
  }
}

// An interval timer stops at zero even when WidgetKit delays the next entry.
struct Countdown: View {
  let date: Date
  let start: Date

  var body: some View {
    if start > date {
      let timer = Text(timerInterval: date...start, countsDown: true)
      Text("In \(timer)")
        .monospacedDigit()
        .multilineTextAlignment(.leading)
        .lineLimit(1)
        .minimumScaleFactor(0.83)
    }
  }
}
