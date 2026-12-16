import CalendarCore
import DayviewServices
import DayviewUI
import ServiceManagement
import SwiftUI
import WidgetKit

extension SectionPage {
  fileprivate var symbol: String {
    switch self {
    case .setup: "calendar"
    case .accounts: "person.crop.circle"
    case .calendars: "calendar.badge.checkmark"
    case .display: "textformat"
    case .privacy: "hand.raised"
    case .general: "gearshape"
    case .diagnostics: "waveform.path.ecg"
    }
  }
}

struct SettingsView: View {
  private static let canConnect = GoogleAuth.isConfigured
  @ObservedObject var model: AppModel
  @State private var confirmation: Removal?
  @State private var daySelection = DaySelection()
  @State private var previewFamily: WidgetFamily = .systemMedium

  var body: some View {
    HStack(spacing: 0) {
      VStack(spacing: 0) {
        List(SectionPage.allCases, id: \.self, selection: $model.page) { page in
          Label(page.rawValue.capitalized, systemImage: page.symbol)
            .padding(.vertical, 3)
            .tag(page)
        }
        .listStyle(.sidebar)
        .accessibilityLabel("Settings sections")
        Divider()
        Button("Quit Glance", action: model.quit)
          .keyboardShortcut("q")
          .padding()
          .disabled(model.mutating)
      }
      .frame(width: 170)
      Divider()
      VStack(spacing: 0) {
        header
        Divider()
        if model.page == .setup {
          setup
        } else {
          Form {
            switch model.page {
            case .setup: EmptyView()
            case .accounts: accounts
            case .calendars: calendars
            case .display: display
            case .privacy: privacy
            case .general: general
            case .diagnostics: diagnostics
            }
          }
          .formStyle(.grouped)
          .id(model.page)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .disabled(model.mutating)
    }
    .frame(minWidth: 680, idealWidth: 760, minHeight: 460, idealHeight: 580)
    .alert(
      confirmation?.title ?? "",
      isPresented: Binding(
        get: { confirmation != nil },
        set: { if !$0 { confirmation = nil } }
      ), presenting: confirmation
    ) { action in
      Button(action.button, role: .destructive) {
        switch action {
        case .account(let id, _, let revoke): model.remove(id, revoke: revoke)
        case .cache: model.clearCache()
        case .everything: model.removeAll()
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: { action in
      Text(verbatim: action.message)
    }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(model.page.rawValue.capitalized)
          .font(.title2.bold())
          .accessibilityAddTraits(.isHeader)
        Spacer()
        if model.snapshot.demo {
          Text("Demo").fontWeight(.medium)
          if !model.connecting { Button("Exit demo") { model.setDemo(false) } }
        }
        if model.mutating || model.busy || model.connecting {
          ProgressView().controlSize(.small).accessibilityLabel("Working")
        }
        if model.mutating {
          Text("Removing data…")
        } else if model.connecting {
          Text("Continue in your browser")
          Button("Cancel", action: model.cancelConnect).keyboardShortcut(.cancelAction)
        } else if !model.accounts.isEmpty || model.snapshot.demo {
          Button(model.busy ? "Refreshing…" : "Refresh now", action: model.refresh)
            .keyboardShortcut("r")
            .disabled(model.busy)
        }
      }
      if let message = model.notice {
        HStack(alignment: .top) {
          Text(verbatim: message).fixedSize(horizontal: false, vertical: true)
          Spacer()
          Button("Dismiss", systemImage: "xmark") { model.notice = nil }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
        }
      }
      if model.browserFailed {
        HStack {
          Button("Retry in browser", action: model.retryBrowser)
          Button("Copy Calendar URL", action: model.copyCalendarURL)
        }
      }
    }
    .padding(.horizontal, 22)
    .padding(.vertical, 14)
  }

  private var setup: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        if model.accounts.isEmpty && !model.snapshot.demo {
          VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "calendar")
              .font(.system(size: 42, weight: .medium))
              .foregroundStyle(.red)
              .accessibilityHidden(true)
            Text("Google Calendar on your desktop")
              .font(.largeTitle.bold())
              .accessibilityAddTraits(.isHeader)
            Text(
              "See meeting times, titles and Join buttons on your desktop. Glance stays open in the background to keep the widget up to date."
            )
            consent
          }
          HStack(spacing: 12) {
            connect
            Button("Try demo") { model.setDemo(true) }
              .disabled(model.connecting)
            Button("Settings") { model.page = .general }
          }
          .controlSize(.large)
          configurationHelp
        } else {
          preview
          HStack {
            if model.snapshot.demo {
              connect
            } else {
              Button("Choose calendars") { model.page = .calendars }
              Button("Manage accounts") { model.page = .accounts }
            }
            Button("Display settings") { model.page = .display }
          }
          if model.snapshot.demo {
            configurationHelp
            consent
          }
        }
        Divider()
        VStack(alignment: .leading, spacing: 10) {
          hideDetails
          login
        }
        widgetHelp
      }
      .frame(maxWidth: 520, alignment: .leading)
      .padding(28)
      .frame(maxWidth: .infinity)
    }
  }

  private var consent: some View {
    Text(
      "Glance reads your email address, calendar list and events. Google’s permission can cover all calendars. Glance fetches events only from those you select and never writes to them."
    )
    .foregroundStyle(.secondary)
    .fixedSize(horizontal: false, vertical: true)
  }

  private var connect: some View {
    Button(model.accounts.isEmpty ? "Connect Google" : "Add Google Account") { model.connect() }
      .buttonStyle(.borderedProminent)
      .disabled(model.connecting || !Self.canConnect)
  }

  @ViewBuilder private var configurationHelp: some View {
    if !Self.canConnect {
      Label {
        Text(
          "To connect, save your Google Desktop app client as Config/GoogleClient.json and rebuild Glance. Demo works offline."
        )
        .textSelection(.enabled)
      } icon: {
        Image(systemName: "info.circle")
      }
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var preview: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(model.snapshot.demo ? "Demo preview" : "Widget preview").font(.headline)
        Spacer()
        Picker("Preview size", selection: $previewFamily) {
          Text("Small").tag(WidgetFamily.systemSmall)
          Text("Medium").tag(WidgetFamily.systemMedium)
          Text("Large").tag(WidgetFamily.systemLarge)
        }.labelsHidden().pickerStyle(.segmented).fixedSize()
      }
      TimelineView(.everyMinute) { context in
        ScheduleView(
          snapshot: model.snapshot, date: context.date, family: previewFamily,
          selectedDay: daySelection.selected(at: context.date)
        ) { cell in
          Button {
            if let route = daySelection.press(cell.day, at: .now) {
              model.open(route)
            }
          } label: {
            cell
          }
        }
        .padding(18)
        .frame(
          width: previewFamily == .systemSmall ? 164 : 344,
          height: previewFamily == .systemLarge ? 344 : 164
        )
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 22))
        .privacySensitive()
      }
    }
  }

  private var widgetHelp: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Add the widget").font(.headline)
      Text(
        "Control-click the desktop, choose Edit Widgets, search for Glance, then add a size. All copies share these settings."
      )
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  @ViewBuilder private var accounts: some View {
    Section {
      connect
      configurationHelp
      consent
    }
    ForEach(model.accounts) { account in
      Section {
        status(for: account)
        ViewThatFits(in: .horizontal) {
          HStack { accountActions(account) }
          VStack(alignment: .leading, spacing: 8) { accountActions(account) }
        }
        .disabled(model.connecting)
      } header: {
        Text(verbatim: account.email).privacySensitive()
      }
    }
    Section("Browser") {
      Picker("Default account", selection: model.option(\.defaultAccount)) {
        Text("Browser default").tag(UUID?.none)
        ForEach(model.accounts) { account in
          Text(verbatim: account.email).tag(Optional(account.id))
        }
      }
      .disabled(true)
      Text(
        "Account selection is unavailable until Google’s browser shortcut is verified. Your browser signs in separately. Use the profile menu in Google Calendar to switch accounts."
      )
      .foregroundStyle(.secondary)
    }
  }

  @ViewBuilder private func accountActions(_ account: Account) -> some View {
    if !account.pendingRemoval {
      Button("Reconnect") { model.connect(account.subject, includeTasks: account.tasksEnabled) }
        .disabled(!Self.canConnect)
      Button("Revoke Google access…", role: .destructive) {
        confirmation = .account(account.id, account.email, revoke: true)
      }
    }
    Button("Remove from this Mac…", role: .destructive) {
      confirmation = .account(account.id, account.email, revoke: false)
    }
  }

  private func status(for account: Account) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      if account.pendingRemoval {
        Text("Unlock Keychain, then try Remove from this Mac again.")
      } else if account.reconnect {
        Text("Reconnect to resume updates.").fontWeight(.medium)
      }
      if let problem = account.problem {
        Label(problem, systemImage: "exclamationmark.triangle")
      }
      if let problem = account.tasksProblem {
        Label(problem, systemImage: "checklist")
      }
      if let date = account.lastComplete {
        Text("Last complete sync \(date.formatted(date: .abbreviated, time: .shortened))")
          .foregroundStyle(.secondary)
      } else if let date = account.lastAttempt {
        Text("Last attempt \(date.formatted(date: .abbreviated, time: .shortened))")
          .foregroundStyle(.secondary)
      } else if account.problem == nil && !account.pendingRemoval {
        Text(model.busy ? "Loading schedule…" : "Waiting for first sync")
      }
    }
    .fixedSize(horizontal: false, vertical: true)
  }

  @ViewBuilder private var calendars: some View {
    if model.accounts.isEmpty {
      Section {
        Text(
          model.snapshot.demo
            ? "Demo uses sample calendars." : "Connect Google to choose calendars.")
        Button("Go to Accounts") { model.page = .accounts }
      }
    }
    ForEach(model.accounts) { account in
      if !account.pendingRemoval && !account.reconnect {
        Section {
          if account.tasksEnabled {
            LabeledContent(
              "Google Tasks", value: account.tasksNeedConsent ? "Access needed" : "Connected")
            if account.tasksNeedConsent {
              Button("Reconnect Google Tasks") {
                model.connect(account.subject, includeTasks: true)
              }
            }
            Button("Stop syncing tasks") { model.stopTasks(account.id) }
          } else {
            Button("Connect Google Tasks", systemImage: "checklist") {
              model.connect(account.subject, includeTasks: true)
            }.disabled(!Self.canConnect)
          }
          Text(
            "Read-only access to all task lists. Incomplete tasks appear by scheduled day, or by deadline if unscheduled. Google doesn’t supply scheduled times. Stopping sync clears local tasks and keeps the Google grant."
          )
          .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } header: {
          Text(model.accounts.count > 1 ? "Tasks · " + account.email : "Tasks").privacySensitive()
        }.disabled(model.connecting)
      }
      let readable = Set(account.calendars.filter(\.readable).map(\.id))
      let byName = Dictionary(grouping: account.calendars, by: \.label)
      Section {
        if account.pendingRemoval || account.reconnect {
          status(for: account)
          Button("Manage account") { model.page = .accounts }
        } else if account.calendars.isEmpty {
          status(for: account)
          if !model.busy && account.problem == nil { Text("No calendars available.") }
        } else {
          HStack {
            Text("\(account.selected.count) selected").monospacedDigit()
            Spacer()
            Button("Select all") { model.select(account.id, calendars: readable) }
              .disabled(readable == account.selected)
            Button("Select none") { model.select(account.id, calendars: []) }
              .disabled(account.selected.isEmpty)
          }
          ForEach(account.calendars, id: \.id) { calendar in
            calendarRow(
              calendar, account: account, duplicate: (byName[calendar.label]?.count ?? 0) > 1)
          }
        }
      } header: {
        Text(verbatim: account.email).privacySensitive()
      }
    }
  }

  private func calendarRow(_ calendar: GoogleCalendar, account: Account, duplicate: Bool)
    -> some View
  {
    let denied = account.denied.contains(calendar.id)
    return Toggle(
      isOn: Binding(
        get: { account.selected.contains(calendar.id) },
        set: { enabled in
          guard var ids = model.accounts.first(where: { $0.id == account.id })?.selected else {
            return
          }
          if enabled { ids.insert(calendar.id) } else { ids.remove(calendar.id) }
          model.select(account.id, calendars: ids)
        }
      )
    ) {
      HStack {
        Circle()
          .fill(Color(calendarHex: account.palette.color(for: nil, calendar: calendar)))
          .frame(width: 10, height: 10)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 3) {
          Text(verbatim: calendar.label)
          if duplicate { Text(verbatim: calendar.id).font(.caption) }
          if denied {
            Text("Access denied. Check sharing permissions and refresh.")
          } else if !calendar.readable {
            Text("This calendar doesn’t share event details.")
          }
        }
        .fixedSize(horizontal: false, vertical: true)
        Spacer()
        Text(calendar.primary ? "Primary · \(calendar.role)" : calendar.role)
          .foregroundStyle(.secondary)
      }
    }
    .disabled(!calendar.readable)
    .privacySensitive()
  }

  @ViewBuilder private var display: some View {
    Section {
      Picker("Time format", selection: model.option(\.clock)) {
        Text("System").tag(ClockStyle.system)
        Text("12-hour").tag(ClockStyle.twelve)
        Text("24-hour").tag(ClockStyle.twentyFour)
      }
      .pickerStyle(.segmented)
    }
    Section("Events") {
      Toggle("Show all-day events", isOn: model.option(\.showAllDay))
      Toggle("Show tentative invitations", isOn: model.option(\.showTentative))
      Toggle("Show declined invitations", isOn: model.option(\.showDeclined))
      Toggle("Show location when space permits", isOn: model.option(\.showLocation))
        .disabled(model.preferences.privacy)
    }
    if model.snapshot.demo || !model.snapshot.sources.isEmpty {
      Section { preview }
    }
  }

  private var hideDetails: some View {
    Toggle("Hide event details on the desktop and in the menu bar", isOn: model.option(\.privacy))
  }

  @ViewBuilder private var privacy: some View {
    Section {
      hideDetails
      Toggle("Hide private and confidential event details", isOn: model.option(\.redactPrivate))
        .disabled(model.preferences.privacy)
      Text(
        "Hidden events show Busy and times. Event links, locations, calendar colors and Join buttons disappear. You can still open Google Calendar."
      )
      .foregroundStyle(.secondary)
      Toggle("Hide the menu bar countdown", isOn: model.option(\.hideCountdown))
    }
    Section("On this Mac") {
      Text(
        "Glance keeps a local event cache and stores sign-in credentials in Keychain. macOS may display an earlier widget until it redraws."
      )
      Button("Manage local data") { model.page = .general }
    }
  }

  @ViewBuilder private var login: some View {
    Toggle(
      "Launch Glance at login",
      isOn: Binding(
        get: { model.login == .enabled },
        set: { model.setLogin($0) }
      ))
    if model.login == .requiresApproval {
      Text("macOS requires approval before Glance can launch at login.")
      Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
    } else if model.login == .notFound {
      Text("Glance isn’t registered for startup. Turn this on to register the installed app.")
    }
  }

  @ViewBuilder private var general: some View {
    Section("Startup and menu bar") {
      login
      Toggle("Show menu bar icon", isOn: model.option(\.showMenu))
      if model.preferences.showMenu {
        Toggle("Show time until the next meeting", isOn: model.option(\.countdown))
        if model.preferences.countdown && model.preferences.hideCountdown {
          Button("Privacy hides the countdown. Review Privacy") { model.page = .privacy }
        }
      } else {
        Text("Open Glance from Applications to return to Settings or quit.")
      }
    }
    Section {
      widgetHelp
      Button("Open Google Calendar") { model.open(.calendar) }
    }
    if !model.accounts.isEmpty {
      Section("Sync status") {
        ForEach(model.accounts) { account in
          VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: account.email).fontWeight(.medium).privacySensitive()
            status(for: account)
          }
        }
        Button("Manage accounts") { model.page = .accounts }
      }
    }
    Section("Local data") {
      Text(
        "Deleting Glance alone can leave credentials in Keychain. Remove local data before uninstalling."
      )
      .foregroundStyle(.secondary)
      HStack {
        Button("Clear cache…") { confirmation = .cache }
        Button("Remove all local data…", role: .destructive) { confirmation = .everything }
      }
      .disabled(model.connecting)
    }
  }

  @ViewBuilder private var diagnostics: some View {
    Section("Sync report") {
      Text(verbatim: model.diagnostics)
        .monospacedDigit()
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
      if model.snapshot.demo {
        LabeledContent("Demo marker", value: String(model.snapshot.generation.uuidString.prefix(8)))
          .monospacedDigit()
      }
      Button("Copy diagnostics", action: model.copyDiagnostics)
    }.onAppear { model.checkWidgets() }
    Section {
      Button("Check widget placement", action: model.checkWidgets)
      Text("The report excludes account identifiers, event details and links.")
        .foregroundStyle(.secondary)
    }
  }
}

private enum Removal {
  case account(UUID, String, revoke: Bool)
  case cache, everything

  var title: String {
    switch self {
    case .account(_, _, true): "Revoke Google access?"
    case .account(_, _, false): "Remove account from this Mac?"
    case .cache: "Clear the event cache?"
    case .everything: "Remove all local data?"
    }
  }

  var button: String {
    switch self {
    case .account(_, _, true): "Revoke and remove"
    case .account(_, _, false): "Remove from this Mac"
    case .cache: "Clear cache"
    case .everything: "Remove all local data"
    }
  }

  var message: String {
    switch self {
    case .account(_, let email, true):
      "Revoking access for \(email) may disconnect other apps in the same Google project. Glance will remove this account locally even if Google is unreachable."
    case .account(_, let email, false):
      "Glance will delete the credentials, selections and local events for \(email). Google access will remain authorized and your calendars will stay unchanged."
    case .cache:
      "Glance will remove cached events and links, then refresh connected calendars. You’ll stay signed in and keep your selections."
    case .everything:
      "Glance will remove accounts, Keychain credentials, settings and events from this Mac, stop syncing and turn off launch at login. Your Google calendars and grants will stay unchanged."
    }
  }
}
