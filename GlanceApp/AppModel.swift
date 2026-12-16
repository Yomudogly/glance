import AppKit
import CalendarCore
import DayviewServices
import Network
import ServiceManagement
import SwiftUI
import WidgetKit

enum SectionPage: String, CaseIterable {
  case setup, accounts, calendars, display, privacy, general, diagnostics
}

@MainActor
final class AppModel: ObservableObject {
  @Published var page = SectionPage.setup
  @Published private(set) var accounts: [Account] = []
  @Published private(set) var preferences = Preferences()
  @Published private(set) var snapshot = Snapshot(
    produced: .now, zone: TimeZone.current.identifier, state: .loading)
  @Published private(set) var labels: [UUID: String] = [:]
  @Published private(set) var busy = false
  @Published private(set) var connecting = false
  @Published var notice: String?
  @Published private(set) var login = SMAppService.mainApp.status
  @Published private(set) var mutating = false
  @Published private var retry: Route?
  @Published private var next: Date?
  @Published private var widgetStatus = "Checking"
  private var storageError: String?
  private var manual = false
  private let auth = GoogleAuth()
  private lazy var coordinator = SyncCoordinator(auth: auth)
  private let network = NWPathMonitor()
  var show: (SectionPage) -> Void = { _ in }
  var updateMenu: () -> Void = {}
  var browserFailed: Bool { retry != nil }

  func start() {
    Task {
      checkWidgets()
      await coordinator.refresh(.launch)
      for await value in coordinator.updates {
        accounts = value.accounts
        preferences = value.preferences
        snapshot = value.snapshot
        labels = value.labels
        busy = value.syncing
        next = value.next
        storageError = value.storageError
        if let error = value.storageError {
          notice = error
        } else if manual && !busy {
          manual = false
          notice = syncProblem
        }
        updateMenu()
        if value.reloadWidget { WidgetCenter.shared.reloadTimelines(ofKind: SharedFile.kind) }
      }
    }
    network.pathUpdateHandler = { [weak self] path in
      let online = path.status == .satisfied
      Task { @MainActor in await self?.coordinator.connectivity(online) }
    }
    network.start(queue: DispatchQueue(label: "Glance.Connectivity"))
  }

  func checkWidgets() {
    WidgetCenter.shared.getCurrentConfigurations { [weak self] result in
      let message: String
      switch result {
      case .success(let widgets):
        let count = widgets.filter { $0.kind == SharedFile.kind }.count
        message = count == 0 ? "None placed" : String(count)
      case .failure:
        message = "WidgetKit unavailable"
      }
      Task { @MainActor [weak self] in self?.widgetStatus = message }
    }
  }

  func resume(_ reason: Trigger = .resume) {
    login = SMAppService.mainApp.status
    Task { await coordinator.refresh(reason) }
  }

  func refresh() {
    manual = true
    notice = nil
    resume(.manual)
  }

  func option<T: Sendable>(_ key: WritableKeyPath<Preferences, T>) -> Binding<T> {
    Binding(
      get: { self.preferences[keyPath: key] },
      set: { value in
        self.preferences[keyPath: key] = value
        let updated = self.preferences
        Task { await self.coordinator.preferences(updated) }
      })
  }

  private var syncProblem: String? {
    accounts.compactMap { $0.problem ?? $0.tasksProblem }.first
  }

  func stopTasks(_ id: UUID) {
    notice = nil
    Task { await coordinator.stopTasks(id) }
  }

  func connect(_ subject: String? = nil, includeTasks: Bool = false) {
    guard !connecting, !mutating else { return }
    connecting = true
    notice = nil
    Task {
      defer { connecting = false }
      do {
        let granted = try await coordinator.connect(
          expectedSubject: subject, includeTasks: includeTasks)
        if includeTasks && !granted {
          notice = "Calendar is connected. Google Tasks permission wasn’t granted."
        }
        show(.calendars)
      } catch {
        notice =
          (error as? AuthError)?.localizedDescription
          ?? "Check disk space and finish pending removals before signing in again."
        show(.accounts)
      }
    }
  }

  func cancelConnect() { Task { await auth.cancel() } }

  func remove(_ id: UUID, revoke: Bool) {
    guard !mutating, !connecting else { return }
    mutating = true
    Task {
      defer { mutating = false }
      do {
        let revoked = try await coordinator.remove(id, revoke: revoke)
        notice =
          revoked
          ? "Account removed from this Mac."
          : "Removed locally. To finish revoking access, open Google Account → Security → Third-party connections and remove the connection for Glance (formerly Dayview)."
      } catch { notice = "Removal incomplete. Unlock Keychain and retry." }
    }
  }

  func removeAll() {
    guard !mutating, !connecting else { return }
    mutating = true
    notice = nil
    Task {
      defer { mutating = false }
      login = SMAppService.mainApp.status
      if login == .enabled || login == .requiresApproval { setLogin(false) }
      do {
        try await coordinator.removeAll()
        retry = nil
        page = .setup
      } catch { notice = "Removal incomplete. Check storage, unlock Keychain and retry." }
    }
  }

  func clearCache() { Task { await coordinator.clearCache() } }
  func setDemo(_ value: Bool) {
    notice = nil
    page = .setup
    Task { await coordinator.setDemo(value) }
  }

  func select(_ id: UUID, calendars: Set<String>) {
    if let i = accounts.firstIndex(where: { $0.id == id }) { accounts[i].selected = calendars }
    Task { await coordinator.select(id, calendars: calendars) }
  }

  func setLogin(_ enabled: Bool) {
    do {
      if enabled {
        try SMAppService.mainApp.register()
      } else {
        try SMAppService.mainApp.unregister()
      }
    } catch {
      notice = "Couldn’t change startup. Check Login Items in System Settings."
    }
    login = SMAppService.mainApp.status
  }

  func open(_ route: Route) {
    switch route {
    case .accounts: show(.accounts)
    case .calendars: show(.calendars)
    case .refresh: resume(.link)
    default:
      Task {
        guard let target = await coordinator.destination(route) else { return }
        notice = target.explanation
        if NSWorkspace.shared.open(target.url) {
          retry = nil
        } else {
          retry = route
          notice = "Couldn’t open your browser. Check the default HTTPS app."
          show(.general)
        }
      }
    }
  }

  func retryBrowser() { if let retry { open(retry) } }
  func copyCalendarURL() { copy(Destination.calendar.absoluteString) }
  func copyDiagnostics() { copy(diagnostics) }
  private func copy(_ value: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(value, forType: .string)
  }

  var diagnostics: String {
    let version =
      Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    func stamp(_ date: Date?) -> String {
      date?.formatted(date: .abbreviated, time: .standard) ?? "—"
    }
    let agenda = snapshot.agenda(at: Date())
    let complete = accounts.compactMap(\.lastComplete)
    let last = complete.count == accounts.count ? complete.min() : nil
    return """
      Glance \(version)
      Configured widgets   \(widgetStatus)
      Last attempt   \(stamp(accounts.compactMap(\.lastAttempt).max()))
      Last complete sync   \(stamp(last))
      Next planned attempt   \(stamp(next))
      State   \(agenda.state.rawValue)
      Stale   \(agenda.stale ? "Yes" : "No")
      Partial   \(agenda.partial ? "Yes" : "No")
      Error   \(storageError ?? syncProblem ?? "None")
      """
  }

  func quit() {
    let alert = NSAlert()
    alert.messageText = "Quit Glance?"
    alert.informativeText =
      "Calendar updates will stop. The widget marks data stale after 30 minutes and hides details after 24 hours or when coverage ends. Open Glance to resume."
    alert.addButton(withTitle: "Quit Glance")
    alert.addButton(withTitle: "Cancel")
    if alert.runModal() == .alertFirstButtonReturn { NSApp.terminate(nil) }
  }
}
