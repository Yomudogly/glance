import CalendarCore
import SwiftUI

/// The calendar is shared. The widget wraps each cell in a native intent button,
/// and the app preview supplies an in-process button with the same behavior.
public struct DayCell: View {
  public let day: CalendarDay?
  let number: Int
  let adjacent: Bool
  let today: Bool
  let selected: Bool
  let size: CGFloat

  static let overview = DayCell(
    day: nil, number: 0, adjacent: false, today: false, selected: false, size: 24)

  public var body: some View {
    if day == nil {
      Image(systemName: "arrow.uturn.backward").font(.callout.weight(.semibold))
        .frame(width: size, height: size)
        .contentShape(Rectangle())
    } else {
      Text(number.formatted())
        .font(.caption.weight(selected || today ? .bold : .regular))
        .minimumScaleFactor(0.75)
        .foregroundStyle(selected ? Color.black : adjacent ? .secondary : .primary)
        .frame(width: size, height: size)
        .background {
          if selected {
            Circle().fill(Color(red: 0.69, green: 0.79, blue: 0.98))
          } else if today {
            Circle().strokeBorder(Color.primary.opacity(0.8), lineWidth: 1)
          }
        }
        .widgetAccentable(selected)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
  }
}

struct MonthGrid {
  private let calendar: Calendar
  private let first: Date
  private let headings: [String]
  private let offset: Int
  private let count: Int
  private let today: Int
  private let previousCount: Int
  let rowHeight: CGFloat

  init(date: Date, calendar: Calendar, rowHeight: CGFloat, fittingHeight: CGFloat? = nil) {
    // Preserve the user's first weekday while matching the Gregorian REST window.
    var civil = Calendar(identifier: .gregorian)
    civil.locale = calendar.locale ?? .current
    civil.timeZone = calendar.timeZone
    civil.firstWeekday = calendar.firstWeekday
    self.calendar = civil
    first = civil.dateInterval(of: .month, for: date)?.start ?? date
    let start = civil.firstWeekday
    offset = (civil.component(.weekday, from: first) - start + 7) % 7
    let symbols = civil.veryShortStandaloneWeekdaySymbols
    headings = (0..<7).map { symbols[($0 + start - 1) % 7] }
    count = civil.range(of: .day, in: .month, for: date)?.count ?? 0
    today = civil.component(.day, from: date)
    previousCount = civil.component(.day, from: first.addingTimeInterval(-1))
    let lines = (offset + count + 6) / 7 + 1
    self.rowHeight = min(rowHeight, (fittingHeight ?? .infinity) / CGFloat(lines))
  }

  var weeks: Int { (offset + count + 6) / 7 }
  var height: CGFloat { CGFloat(weeks + 1) * rowHeight }

  func dayNumber(at position: Int) -> Int? {
    let day = position - offset + 1
    return day > 0 && day <= count ? day : nil
  }

  func adjacentDay(at position: Int) -> Int {
    position < offset ? previousCount - offset + 1 + position : position - offset + 1 - count
  }

  func day(at position: Int) -> CalendarDay? {
    guard (0..<(weeks * 7)).contains(position),
      let date = calendar.date(byAdding: .day, value: position - offset, to: first)
    else { return nil }
    return CalendarDay(date, calendar: calendar)
  }

  @MainActor
  func grid<Control: View>(
    selected: CalendarDay?, @ViewBuilder button: @escaping (DayCell) -> Control
  ) -> some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        ForEach(0..<7, id: \.self) { column in
          Text(headings[column]).frame(maxWidth: .infinity)
        }
      }
      .font(.caption2.weight(.medium))
      .foregroundStyle(Color.scheduleSecondary)
      .frame(height: rowHeight)
      .accessibilityHidden(true)
      ForEach(0..<weeks, id: \.self) { week in
        HStack(spacing: 0) {
          ForEach(0..<7, id: \.self) { column in
            let position = week * 7 + column
            let number = dayNumber(at: position)
            if let target = day(at: position), let date = target.date(in: calendar) {
              let highlighted = selected.map { $0 == target } ?? (number == today)
              let isToday = number == today
              let cell = DayCell(
                day: target, number: number ?? adjacentDay(at: position),
                adjacent: number == nil, today: isToday, selected: highlighted,
                size: rowHeight)
              Group {
                if highlighted {
                  Link(destination: Route.day(target).url) { cell }
                    .accessibilityHint("Open this date in Google Calendar")
                } else if isToday {
                  button(cell).accessibilityHint("Return to today and tomorrow")
                } else {
                  button(cell).accessibilityHint(
                    "Show this day’s schedule.")
                }
              }
              .frame(maxWidth: .infinity)
              .frame(height: rowHeight)
              .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
              .accessibilityAddTraits(highlighted ? .isSelected : [])
            }
          }
        }
      }
    }
    .lineLimit(1)
    .monospacedDigit()
  }
}
