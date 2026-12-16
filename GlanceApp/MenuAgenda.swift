import CalendarCore
import DayviewUI
import SwiftUI

struct MenuAgenda: View {
  @ObservedObject var model: AppModel

  var body: some View {
    TimelineView(.everyMinute) { context in
      let agenda = model.snapshot.agenda(at: context.date)
      VStack(alignment: .leading, spacing: 0) {
        header
        Divider()
        if let message = model.notice {
          Text(verbatim: message).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16).padding(.top, 10)
        }
        if agenda.partial {
          Button("Some items unavailable", systemImage: "exclamationmark.triangle") {
            model.show(.calendars)
          }.buttonStyle(.link).padding(.horizontal, 16).padding(.top, 10)
        }
        if agenda.items.isEmpty {
          empty(agenda.state)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        } else {
          // Size a short popover to its rows. Only overflowing agendas need a scroll view.
          ViewThatFits(in: .vertical) {
            rows(agenda).fixedSize(horizontal: false, vertical: true)
            ScrollView { rows(agenda) }.frame(height: 352)
          }.frame(maxHeight: 352)
        }
        Divider()
        footer(agenda)
      }
      .frame(width: 350)
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var header: some View {
    HStack(spacing: 10) {
      Text("Glance").font(.headline)
      if model.snapshot.demo { Text("Demo").font(.caption).foregroundStyle(.secondary) }
      Spacer()
      Button {
        model.open(.calendar)
      } label: {
        HStack(spacing: 4) {
          Text("Calendar")
          Image(systemName: "arrow.up.right").font(.caption)
        }
      }
      .buttonStyle(.borderless)
      .accessibilityLabel("Open Google Calendar")
      .help("Open Google Calendar")
      Button("Event", systemImage: "plus") { model.open(.new) }
        .labelStyle(.titleAndIcon)
        .controlSize(.small)
        .accessibilityLabel("New event in Google Calendar")
        .help("New event in Google Calendar")
    }.padding(.horizontal, 16).padding(.vertical, 12)
  }

  private func rows(_ agenda: Agenda) -> some View {
    let next = agenda.items.first { !$0.allDay && !$0.ongoing }?.id
    return VStack(alignment: .leading, spacing: 12) {
      day("Today", items: agenda.today, next: next)
      day("Tomorrow", items: agenda.tomorrow, next: next)
    }.frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 16).padding(.vertical, 12)
  }

  private func footer(_ agenda: Agenda) -> some View {
    HStack(spacing: 10) {
      Button("Refresh now", systemImage: "arrow.clockwise", action: model.refresh)
        .disabled(model.busy).keyboardShortcut("r").help("Refresh now")
      if model.busy {
        Text("Updating…")
      } else if let date = agenda.updated {
        if agenda.stale {
          Text("Stale · Updated \(date, style: .relative) ago")
        } else {
          Text("Updated \(model.snapshot.clock.format(date))")
        }
      }
      Spacer(minLength: 0)
      Button("Settings", systemImage: "gearshape") { model.show(.general) }
        .keyboardShortcut(",").help("Settings")
      Button("Quit Glance", systemImage: "power", action: model.quit)
        .help("Quit Glance")
    }
    .buttonStyle(.borderless).labelStyle(.iconOnly)
    .foregroundStyle(.secondary).font(.callout)
    .padding(.horizontal, 16).padding(.vertical, 10)
  }

  @ViewBuilder private func empty(_ state: ScheduleState) -> some View {
    switch state {
    case .connect: Button("Connect Google") { model.show(.accounts) }
    case .choose: Button("Choose calendars") { model.show(.calendars) }
    case .loading: ProgressView("Loading schedule")
    case .ready: Label("Free through tomorrow", systemImage: "calendar.badge.checkmark")
    case .reconnect: Button("Reconnect Google") { model.show(.accounts) }
    case .retry, .refresh: Button("Retry schedule refresh", action: model.refresh)
    }
  }

  @ViewBuilder private func day(_ title: String, items: [Item], next: UUID?) -> some View {
    if !items.isEmpty {
      VStack(alignment: .leading, spacing: 8) {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
          .accessibilityAddTraits(.isHeader)
        ForEach(items) { item in
          HStack {
            if let route = item.row.openRoute {
              Button {
                model.open(route)
              } label: {
                row(item, next: next == item.id)
              }
              .buttonStyle(.plain).accessibilityHint(
                item.row.isTask
                  ? "Open this day in Google Calendar" : "Open event in Google Calendar")
            } else {
              row(item, next: next == item.id)
            }
            if let key = item.row.joinID {
              Button("Join") { model.open(.join(key)) }
                .controlSize(.small).accessibilityLabel("Join \(item.row.title)")
            }
          }.privacySensitive()
        }
      }
    }
  }

  private func row(_ item: Item, next: Bool) -> some View {
    let clock = model.snapshot.clock
    let status =
      item.ongoing
      ? "Now · until " + clock.format(item.end)
      : item.allDay
        ? "All day"
        : (next ? "Next · " : "") + clock.format(item.start) + " – " + clock.format(item.end)
    return HStack(alignment: .center, spacing: 9) {
      if item.row.isTask {
        Image(systemName: "checklist").foregroundStyle(Color.accentColor).accessibilityLabel("Task")
      } else {
        Capsule().fill(Color(calendarHex: item.row.color)).frame(width: 3, height: 32)
          .accessibilityHidden(true)
      }
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: item.row.title).font(.body.weight(.semibold)).lineLimit(2)
          .strikethrough(item.row.declined)
        if !item.row.isTask {
          HStack(spacing: 5) {
            Text(verbatim: status).monospacedDigit()
            if item.continuing { Text("Continues") }
            if item.row.tentative { Text("Tentative") }
            if item.row.declined { Text("Declined") }
          }.font(.callout).foregroundStyle(item.ongoing ? Color.accentColor : .secondary)
        }
        if let label = model.labels[item.row.id], model.snapshot.sources.count > 1,
          !label.contains("@")
        {
          Text(verbatim: label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        if let location = item.row.location {
          Label(location, systemImage: "mappin").font(.caption)
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
      .accessibilityElement(children: .combine)
  }
}
