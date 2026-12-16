import CalendarCore
import SwiftUI
import WidgetKit

public struct ScheduleView<Control: View>: View {
  let snapshot: Snapshot
  let date: Date
  let family: WidgetFamily
  private let selectedDay: CalendarDay?
  private let agenda: Agenda
  private let upcoming: UpcomingSchedule?
  private let button: (DayCell) -> Control
  @Environment(\.calendar) private var calendar

  public init(
    snapshot: Snapshot, date: Date, family: WidgetFamily, selectedDay: CalendarDay? = nil,
    @ViewBuilder button: @escaping (DayCell) -> Control
  ) {
    self.snapshot = snapshot
    self.date = date
    self.family = family
    self.button = button
    let day = family == .systemMedium ? selectedDay : nil
    self.selectedDay = day
    if let selected = day?.date() {
      agenda = snapshot.agenda(on: selected, at: date)
      upcoming = nil
    } else {
      let overview = snapshot.agenda(at: date)
      agenda = overview
      upcoming =
        family == .systemMedium
        ? nil : UpcomingSchedule(snapshot: snapshot, overview: overview, now: date)
    }
  }

  public init(snapshot: Snapshot, date: Date, family: WidgetFamily, selectedDay: CalendarDay? = nil)
  where Control == DayCell {
    self.init(snapshot: snapshot, date: date, family: family, selectedDay: selectedDay) { $0 }
  }

  public var rootURL: URL {
    if family == .systemSmall, upcoming?.first == nil, let route = agenda.state.message.route {
      return route.url
    }
    return Route.calendar.url
  }

  public var body: some View {
    GeometryReader { geometry in
      if family == .systemSmall, let upcoming {
        small(upcoming, height: geometry.size.height)
      } else if family == .systemMedium {
        medium(size: geometry.size)
      } else if let upcoming {
        large(upcoming, size: geometry.size)
      }
    }
    .buttonStyle(.plain)
  }

  // Give WidgetKit concrete, nonoverlapping bounds for each panel when it archives the view.
  private func medium(size: CGSize) -> some View {
    let gap: CGFloat = 14
    let monthWidth = floor(size.width * 0.45)
    let agendaWidth = max(0, size.width - monthWidth - gap)
    let grid = MonthGrid(
      date: date, calendar: calendar, rowHeight: min(20, monthWidth / 7 - 1),
      fittingHeight: max(0, size.height - AgendaPlan.toolbarHeight))
    let plan = AgendaPlan(
      cardsFor: agenda, height: size.height - AgendaPlan.toolbarHeight - (healthVisible ? 32 : 0),
      now: date, selected: selectedDay != nil)
    return HStack(alignment: .top, spacing: gap) {
      month(grid: grid, hidden: plan.hidden)
        .frame(width: monthWidth, height: size.height, alignment: .topLeading)
      cards(plan: plan)
        .frame(width: agendaWidth, height: size.height, alignment: .topLeading)
    }.frame(width: size.width, height: size.height, alignment: .topLeading)
  }

  private func large(_ schedule: UpcomingSchedule, size: CGSize) -> some View {
    let showHealth = schedule.first != nil && (agenda.stale || schedule.partial)
    let headerHeight: CGFloat = 53
    let layout = ScheduleList(
      schedule: schedule, height: size.height - headerHeight - (showHealth ? 24 : 0))
    return VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .top, spacing: 6) {
        Link(destination: Route.day(CalendarDay(date)).url) {
          HStack(spacing: 9) {
            Text(date, format: .dateTime.day())
              .font(.system(size: 38, weight: .semibold, design: .rounded))
              .monospacedDigit()
              .widgetAccentable()
            VStack(alignment: .leading, spacing: 1) {
              Text(date, format: .dateTime.weekday(.wide)).font(.headline)
              Text(date, format: .dateTime.month(.wide).year())
                .font(.callout).foregroundStyle(Color.scheduleSecondary)
            }
          }.lineLimit(1).minimumScaleFactor(0.8).contentShape(Rectangle())
        }.accessibilityLabel(
          "Open \(date.formatted(date: .complete, time: .omitted)) in Google Calendar")
        Spacer(minLength: 0)
        demo.padding(.top, 5)
        addEvent
      }
      .font(.callout.weight(.semibold))
      .frame(height: headerHeight, alignment: .top)
      if schedule.first == nil {
        recovery
      } else {
        ForEach(layout.entries) { entry in
          if let title = entry.row.heading {
            Link(destination: Route.day(CalendarDay(entry.day)).url) {
              Text(title).font(.callout.weight(.semibold))
                .foregroundStyle(Color.scheduleSecondary)
                .frame(height: ScheduleList.headingHeight)
                .contentShape(Rectangle())
            }.accessibilityAddTraits(.isHeader)
          }
          AgendaCard(
            row: entry.row, clock: snapshot.clock, date: date, selected: entry.day, wide: true)
        }
        if layout.hidden > 0 {
          Link(destination: Route.calendar.url) {
            Text("+\(layout.hidden) more").font(.callout.weight(.medium))
              .frame(height: ScheduleList.overflowHeight)
              .contentShape(Rectangle())
          }
          .accessibilityLabel("Open Calendar for \(layout.hidden) more items")
        }
        if showHealth {
          Link(destination: Route.refresh.url) { health(compact: false) }
            .frame(height: 24).accessibilityHint("Refresh schedule")
        }
      }
    }.frame(width: size.width, height: size.height, alignment: .topLeading)
  }

  private var healthVisible: Bool {
    !agenda.items.isEmpty && (agenda.stale || agenda.partial)
  }

  private func month(grid: MonthGrid, hidden: Int) -> some View {
    VStack(spacing: 0) {
      monthHeader(hidden: hidden)
      grid.grid(selected: selectedDay, button: button)
    }
  }

  private func cards(plan: AgendaPlan) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      dayHeader(plan: plan)
      if agenda.items.isEmpty {
        recovery
      } else {
        ForEach(plan.rows, id: \.item.id) { row in
          if let heading = row.heading {
            Text(heading).font(.callout.weight(.semibold))
              .frame(height: AgendaPlan.headingHeight)
              .accessibilityAddTraits(.isHeader)
          }
          AgendaCard(
            row: row, clock: snapshot.clock, date: date,
            selected: selectedDay?.date(), wide: false)
        }
        if healthVisible {
          Link(destination: Route.refresh.url) { health(compact: true) }
            .frame(height: 32)
            .accessibilityHint("Refresh schedule")
        }
      }
    }.frame(maxWidth: .infinity, alignment: .topLeading)
  }

  private func monthHeader(hidden: Int) -> some View {
    HStack(spacing: 3) {
      ViewThatFits(in: .horizontal) {
        Text(date, format: .dateTime.month(.wide)).fixedSize()
        Text(date, format: .dateTime.month(.abbreviated))
      }
      .textCase(.uppercase).tracking(0.6).lineLimit(1)
      .accessibilityLabel("Open Calendar, \(date.formatted(date: .complete, time: .omitted))")
      Spacer(minLength: 0)
      demo
      if hidden > 0 {
        Link(destination: selectedDay.map { Route.day($0).url } ?? Route.calendar.url) {
          Text("+\(hidden)").font(.caption.bold())
            .frame(minWidth: 24, minHeight: 24).contentShape(Rectangle())
        }
        .accessibilityLabel("Open Calendar for \(hidden) more items")
        .fixedSize()
      }
      if selectedDay != nil {
        button(.overview).accessibilityLabel("Return to today and tomorrow")
      }
    }
    .font(.callout.weight(.semibold))
    .frame(height: AgendaPlan.toolbarHeight)
  }

  private func dayHeader(plan: AgendaPlan) -> some View {
    // Use plain text and a common center line so the two links share a
    // single font metric when the system renders the archived widget.
    HStack(spacing: 3) {
      if let selectedDay, let selected = selectedDay.date() {
        Link(destination: Route.day(selectedDay).url) {
          Text(selected, format: .dateTime.month(.abbreviated).day())
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(
          "Open \(selected.formatted(date: .complete, time: .omitted)) in Google Calendar")
      } else {
        Text(plan.toolbarTitle)
          .frame(minHeight: 24)
          .accessibilityAddTraits(.isHeader)
      }
      Spacer(minLength: 0)
      addEvent
    }
    .font(.callout.weight(.semibold))
    .lineLimit(1)
    .minimumScaleFactor(0.8)
    .frame(height: AgendaPlan.toolbarHeight)
  }

  private var addEvent: some View {
    Link(destination: Route.new.url) {
      Text("+ Event")
        .foregroundStyle(Color.scheduleSecondary)
        .frame(minHeight: 24)
        .contentShape(Rectangle())
    }
    .fixedSize()
    .accessibilityLabel("New event in Google Calendar")
  }

  private func small(_ schedule: UpcomingSchedule, height: CGFloat) -> some View {
    let degraded = agenda.stale || schedule.partial
    let daySize = min(62, max(32, (height - (degraded ? 43 : 0)) * 0.44))
    return VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 3) {
        Text(
          verbatim: date.formatted(.dateTime.weekday(.abbreviated)) + " · "
            + date.formatted(.dateTime.month(.abbreviated))
        )
        .textCase(.uppercase)
        .font(.caption.weight(.bold))
        .tracking(0.6)
        .foregroundStyle(Color.scheduleSecondary)
        Spacer(minLength: 0)
        demo
      }.lineLimit(1).minimumScaleFactor(0.8)
      Text(date, format: .dateTime.day())
        .font(.system(size: daySize, weight: .semibold, design: .rounded))
        .monospacedDigit()
        .widgetAccentable()
        .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
      if let item = schedule.first, let day = schedule.days.first {
        Spacer(minLength: 2)
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 4) {
            EventMark(item: item)
            Text(verbatim: item.row.title).font(.callout.weight(.semibold))
              .lineLimit(height >= 128 && !degraded ? 2 : 1)
              .strikethrough(item.row.declined)
          }
          smallTime(item, day: day)
        }
        .privacySensitive()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
          "Open Calendar, \(item.description(clock: snapshot.clock, selected: day.date))")
        if degraded { health(compact: true).padding(.top, 2) }
      } else {
        recovery
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private func smallTime(_ item: Item, day: UpcomingSchedule.Day) -> some View {
    let clock = snapshot.clock
    let prefix =
      day.offset == 0
      ? ""
      : (day.offset == 1 ? "Tomorrow" : day.date.formatted(.dateTime.weekday(.abbreviated))) + " · "
    return Group {
      if item.allDay {
        Text(verbatim: prefix + (item.row.isTask ? "Task" : "All day"))
      } else if item.ongoing {
        Text("Now · until \(clock.format(item.end))")
      } else if day.offset > 0 {
        Text(verbatim: prefix + clock.format(item.start))
      } else {
        HStack(spacing: 4) {
          Text(verbatim: clock.format(item.start))
          Countdown(date: date, start: item.start)
            .frame(maxWidth: 66, alignment: .leading)
        }
      }
    }
    .font(.caption).monospacedDigit()
    .foregroundStyle(Color.scheduleSecondary)
    .lineLimit(1).minimumScaleFactor(0.78)
  }

  @ViewBuilder private var demo: some View {
    if snapshot.demo {
      Text("Demo").font(.caption.bold()).foregroundStyle(Color.scheduleSecondary).fixedSize()
    }
  }

  private func health(compact: Bool) -> some View {
    Group {
      if compact {
        VStack(alignment: .leading, spacing: 1) { healthLabels }
      } else {
        HStack(spacing: 5) { healthLabels }
      }
    }
    .font(.caption)
    .minimumScaleFactor(0.82)
    .foregroundStyle(Color.scheduleSecondary)
  }

  @ViewBuilder private var healthLabels: some View {
    if upcoming?.partial ?? agenda.partial {
      Label(
        family == .systemSmall ? "Partial schedule" : "Some calendars unavailable",
        systemImage: "exclamationmark.triangle"
      )
      .labelStyle(.titleAndIcon)
      .lineLimit(1)
    }
    if let updated = agenda.updated {
      Text("Updated \(updated, style: .relative) ago").lineLimit(1)
    }
  }

  private var emptyTitle: String {
    guard agenda.state == .ready else { return agenda.state.message.title }
    if let upcoming { return upcoming.partial ? "Open Calendar" : "Free for 7 days" }
    return selectedDay != nil ? "No events or tasks" : agenda.state.message.title
  }

  @ViewBuilder private var recovery: some View {
    let message = agenda.state.message
    VStack(alignment: .leading, spacing: 4) {
      Spacer(minLength: 0)
      if upcoming?.partial ?? agenda.partial {
        Text(family == .systemSmall ? "Partial schedule" : "Some calendars unavailable").font(
          .caption)
      }
      if let route = message.route, family != .systemSmall {
        Link(destination: route.url) {
          HStack(spacing: 4) {
            Text(message.title)
            Image(systemName: "chevron.forward").font(.caption.bold())
          }
          .frame(minHeight: 24)
          .contentShape(Rectangle())
        }
        .widgetAccentable()
      } else {
        Text(emptyTitle)
          .foregroundStyle(Color.scheduleSecondary)
      }
      if agenda.stale, let updated = agenda.updated {
        Text("Updated \(updated, style: .relative) ago")
          .font(.caption)
          .foregroundStyle(Color.scheduleSecondary)
      }
      Spacer(minLength: 0)
    }
    .font(.headline)
  }
}

extension ScheduleState {
  fileprivate var message: (title: String, route: Route?) {
    switch self {
    case .connect: ("Connect Google", .accounts)
    case .choose: ("Choose calendars", .calendars)
    case .loading: ("Loading schedule", nil)
    case .retry: ("Retry", .refresh)
    case .reconnect: ("Reconnect Google", .accounts)
    case .refresh: ("Open Glance to refresh", .refresh)
    case .ready: ("Free through tomorrow", nil)
    }
  }
}
