import CalendarCore
import SwiftUI
import WidgetKit

extension AgendaPlan {
  static let toolbarHeight: CGFloat = 27

  var toolbarTitle: String {
    guard let first = rows.first else { return "Agenda" }
    return first.item.tomorrow ? "Tomorrow" : "Today"
  }

  /// Reserve the time range and countdown before fitting compact cards.
  init(cardsFor agenda: Agenda, height: CGFloat, now: Date? = nil, selected: Bool = false) {
    let extra: CGFloat = agenda.items.contains(where: { !$0.allDay }) ? 18 : 0
    self.init(
      agenda, large: false, rowHeight: 28, height: max(0, height - extra), now: now,
      selected: selected)
    let lead = rows.firstIndex { !$0.item.allDay }
    let headings = CGFloat(rows.filter { $0.heading != nil }.count) * Self.headingHeight
    let spare = max(0, height - headings - CGFloat(rows.count) * 28)
    for index in rows.indices {
      rows[index].details = index == lead && spare >= extra
      rows[index].height = 28 + (index == lead ? min(rows.count == 1 ? 48 : 31, spare) : 0)
    }
  }
}

struct AgendaCard: View {
  let row: AgendaPlan.Row
  let clock: ClockStyle
  let date: Date
  let selected: Date?
  let wide: Bool
  @Environment(\.widgetRenderingMode) private var mode
  @Environment(\.colorScheme) private var appearance
  @Environment(\.colorSchemeContrast) private var contrast
  private var item: Item { row.item }
  private var fullColor: Bool { mode == .fullColor && item.row.color != nil }

  var body: some View {
    HStack(spacing: 4) {
      if let route = item.row.openRoute {
        Link(destination: route.url) { details }
          .accessibilityLabel("Open \(item.description(clock: clock, selected: selected))")
          .accessibilityHint(
            item.row.isTask ? "Open this day in Google Calendar" : "Open this event")
      } else {
        details.accessibilityElement(children: .ignore)
          .accessibilityLabel(item.description(clock: clock, selected: selected))
      }
      if let id = item.row.joinID, item.canJoin {
        Link(destination: Route.join(id).url) {
          Text("Join")
            .font(.caption.bold())
            .frame(minWidth: 36, minHeight: 24)
            .background(.white.opacity(fullColor ? 0.46 : 0.13), in: Capsule())
            .contentShape(Rectangle())
        }
        .fixedSize()
        .accessibilityLabel("Join \(item.description(clock: clock, selected: selected))")
      }
    }
    .lineLimit(1)
    .foregroundStyle(fullColor ? Color.black : .primary)
    .padding(.leading, 8)
    .padding(.trailing, item.canJoin ? 4 : 8)
    .frame(height: row.height - 4)
    .background {
      let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
      if fullColor {
        // Mix the calendar hue with white so dark source colors still support dark text.
        shape.fill(.white)
          .overlay(
            shape.fill(
              Color(calendarHex: item.row.color).opacity(
                contrast == .increased ? 0.45 : (appearance == .dark ? 0.62 : 0.42))))
      } else {
        shape.fill(.primary.opacity(0.12))
      }
    }
    .padding(.bottom, 4)
    .privacySensitive()
  }

  private var details: some View {
    Group {
      if row.details {
        VStack(alignment: .leading, spacing: row.height >= 72 ? 2 : 0) {
          title.font(.body.weight(.semibold))
            .lineLimit(row.height >= 72 ? 2 : 1)
          Text(
            verbatim: item.ongoing
              ? "Now · until " + clock.format(item.end)
              : clock.format(item.start) + "–" + clock.format(item.end)
          )
          .monospacedDigit()
          .minimumScaleFactor(0.78)
          if row.next {
            // The desktop renderer measures live timer text differently from ImageRenderer.
            // Keep it within a finite proposal even when a Link asks for its ideal width.
            Countdown(date: date, start: item.start)
              .font(.caption2)
              .frame(width: 86, alignment: .leading)
              .accessibilityHidden(true)
          } else if let location = item.row.location {
            Text(verbatim: location).font(.caption2)
          }
        }
      } else {
        HStack(spacing: 4) {
          if item.row.isTask {
            Image(systemName: "checklist")
          } else {
            Text(
              verbatim: item.allDay ? "All day" : item.ongoing ? "Now" : clock.format(item.start)
            )
            .monospacedDigit()
            .fixedSize()
          }
          title
          if wide, let location = item.row.location {
            Spacer(minLength: 2)
            Text(verbatim: location).font(.caption2).foregroundStyle(.secondary)
          }
        }
      }
    }
    .font(.caption)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .contentShape(Rectangle())
  }

  private var title: some View {
    HStack(spacing: 3) {
      if item.row.tentative {
        Image(systemName: "questionmark.circle")
      } else if item.continuing {
        Image(systemName: "arrow.turn.down.right")
      }
      Text(verbatim: item.row.title).font(row.details ? .body : (wide ? .callout : .caption))
        .fontWeight(.semibold).strikethrough(item.row.declined)
    }
  }
}
