import CalendarCore
import Foundation

public struct Update: Sendable {
  public var snapshot: Snapshot
  public var labels: [UUID: String]
  public var preferences: Preferences
  public var accounts: [Account]
  public var syncing: Bool
  public var next: Date?
  public var storageError: String?
  public var reloadWidget: Bool
}

public enum Trigger: Sendable { case launch, change, manual, poll, resume, time, link }

/// A single writer for both stores. No network operation can commit through a superseded epoch.
public actor SyncCoordinator {
  public nonisolated let updates: AsyncStream<Update>
  private let feed: AsyncStream<Update>.Continuation
  private let store: PrivateStore
  private let now: @Sendable () -> Date
  private let client: @Sendable (String) -> GoogleCalendarClient
  private let auth: GoogleAuth
  private var library = Library()
  private var loaded = false
  private var storageError: String?
  private var published: Snapshot?
  private var fixture: Snapshot?
  private var epoch = UUID()
  private var work: Task<Void, Never>?
  private var timer: Task<Void, Never>?
  private var next: Date?
  private var online = true
  private var lastLink: Date?
  private var lastResume: Date?

  public init(auth: GoogleAuth) {
    self.init(auth: auth, store: PrivateStore(), now: Date.init) { subject in
      GoogleCalendarClient { force in try await auth.token(subject: subject, force: force) }
    }
  }

  init(
    auth: GoogleAuth, store: PrivateStore, now: @escaping @Sendable () -> Date,
    client: @escaping @Sendable (String) -> GoogleCalendarClient
  ) {
    self.auth = auth
    self.store = store
    self.now = now
    self.client = client
    (updates, feed) = AsyncStream.makeStream()
  }

  @discardableResult
  private func load() -> Bool {
    if loaded { return true }
    do {
      library = try store.read()
      library.purge(at: now())
      if library.demo { fixture = .demo(at: now()) }
      loaded = true
      storageError = nil
      return true
    } catch {
      storageError =
        "Private data unavailable. Unlock the Mac or restore Glance’s Application Support file, then retry."
      send(
        Projection(
          snapshot: Snapshot(produced: now(), zone: TimeZone.current.identifier, state: .retry)))
      return false
    }
  }

  public func destination(_ route: Route) -> Destination? {
    if route == .calendar || route == .new { return Library().resolve(route, now: now()) }
    _ = load()
    return library.resolve(route, now: now())
  }

  @discardableResult
  public func connect(expectedSubject: String?, includeTasks: Bool = false) async throws -> Bool {
    guard load(), !library.accounts.contains(where: { $0.pendingRemoval }) else {
      throw CocoaError(.fileReadUnknown)
    }
    try store.save(library)
    let identity = try await auth.connect(
      expectedSubject: expectedSubject, includeTasks: includeTasks)
    try await connected(identity)
    return identity.tasksGranted
  }

  func connected(_ identity: Identity) async throws {
    guard load() else { throw CocoaError(.fileReadUnknown) }
    var candidate = library
    candidate.add(identity)
    do {
      try store.save(candidate)
    } catch {
      if !library.accounts.contains(where: { $0.subject == identity.subject }) {
        _ = try await auth.remove(subject: identity.subject, revoke: false)
      }
      throw error
    }
    invalidate()
    library = candidate
    fixture = nil
    refresh(.change)
  }

  public func setDemo(_ enabled: Bool) {
    guard load(), library.accounts.isEmpty else { return }
    invalidate()
    library.demo = enabled
    fixture = enabled ? .demo(at: now()) : nil
    commit(sensitive: true)
  }

  public func preferences(_ preferences: Preferences) {
    guard load() else { return }
    let fetch = work != nil || (preferences.showLocation && !library.preferences.showLocation)
    if fetch { invalidate() }
    library.change(preferences)
    commit(sensitive: true)
    if fetch { refresh(.change) }
  }

  public func select(_ id: UUID, calendars: Set<String>) {
    guard load(), let i = library.accounts.firstIndex(where: { $0.id == id }) else { return }
    invalidate()
    library.accounts[i].select(calendars)
    commit(sensitive: true)
    refresh(.change)
  }

  public func stopTasks(_ id: UUID) {
    guard load(), let index = library.accounts.firstIndex(where: { $0.id == id }) else { return }
    invalidate()
    library.accounts[index].taskFeed = nil
    commit(sensitive: true)
    refresh(.change)
  }

  public func clearCache() {
    guard load() else { return }
    invalidate()
    for i in library.accounts.indices {
      library.accounts[i].windows = [:]
      library.accounts[i].taskFeed?.clear()
      library.accounts[i].lastComplete = nil
      library.accounts[i].colored = nil
      library.accounts[i].palette = GooglePalette()
    }
    commit(sensitive: true)
    refresh(.change)
  }

  public func remove(_ id: UUID, revoke: Bool) async throws -> Bool {
    guard load(), let i = library.accounts.firstIndex(where: { $0.id == id }) else { return true }
    invalidate()
    let subject = library.accounts[i].subject
    library.accounts[i].pendingRemoval = true
    library.accounts[i].select([])
    library.accounts[i].taskFeed = nil
    library.accounts[i].problem = "Removal pending. Unlock Keychain and retry removal."
    if library.preferences.defaultAccount == id { library.preferences.defaultAccount = nil }
    commit(sensitive: true)
    defer { refresh(.change) }
    let result = try await auth.remove(subject: subject, revoke: revoke)
    library.accounts.removeAll { $0.id == id }
    commit(sensitive: true)
    if storageError != nil { throw CocoaError(.fileWriteUnknown) }
    return result
  }

  public func removeAll() async throws {
    // Only an explicit confirmed reset may replace an unreadable private file.
    if !load() {
      loaded = true
      library = Library()
    }
    invalidate()
    fixture = nil
    library.demo = false
    library.preferences = Preferences()
    for i in library.accounts.indices {
      library.accounts[i].pendingRemoval = true
      library.accounts[i].select([])
      library.accounts[i].taskFeed = nil
      library.accounts[i].problem = "Removal pending. Unlock Keychain and retry removal."
    }
    commit(sensitive: true)
    try await auth.clearCredentials()
    library = Library()
    commit(sensitive: true)
    if storageError != nil { throw CocoaError(.fileWriteUnknown) }
  }

  private func invalidate() {
    epoch = UUID()
    work?.cancel()
    work = nil
    timer?.cancel()
    next = nil
  }

  public func connectivity(_ available: Bool) {
    guard online != available else { return }
    online = available
    if !available {
      invalidate()
      guard load() else { return }
      for i in library.accounts.indices
      where !library.accounts[i].reconnect && !library.accounts[i].pendingRemoval {
        library.accounts[i].problem = "Offline. Waiting for a connection."
        library.accounts[i].markFailed()
      }
      commit()
      schedule()
    } else {
      refresh(.change)
    }
  }

  public func refresh(_ reason: Trigger) {
    guard load() else { return }
    let time = now()
    if reason == .link {
      if let lastLink, time.timeIntervalSince(lastLink) < 60 { return }
      lastLink = time
    }
    if reason == .time {
      invalidate()
      library.purge(at: time)
    }
    guard work == nil else { return }
    if library.demo {
      if reason != .resume { fixture = .demo(at: time) }
      commit()
      return
    }
    if reason == .resume {
      if let lastResume, (0..<30).contains(time.timeIntervalSince(lastResume)) { return }
      lastResume = time
      guard
        storageError != nil
          || library.accounts.contains(where: {
            $0.problem != nil || time.timeIntervalSince($0.lastAttempt ?? .distantPast) >= 600
          })
      else { return }
    }
    timer?.cancel()
    next = nil
    let eligible = library.accounts.filter {
      !$0.pendingRemoval && !$0.reconnect && ($0.cooldown ?? .distantPast) <= time
    }
    guard online, !eligible.isEmpty else {
      schedule()
      commit()
      return
    }
    let generation = epoch
    work = Task {
      await fetch(
        eligible, full: reason == .manual || reason == .link || reason == .change,
        generation: generation)
    }
    commit()
  }

  private func schedule() {
    timer?.cancel()
    next = nil
    let active = library.accounts.filter { !$0.pendingRemoval && !$0.reconnect }
    guard !active.isEmpty else { return }
    let time = now()
    let poll = time.addingTimeInterval(600 + Double.random(in: -30...30))
    let cooldown = active.map { $0.cooldown ?? .distantPast }.min() ?? .distantPast
    let expiry = active.flatMap { account in
      account.windows.values.map(\.emptySource.expiry)
        + (account.taskFeed?.lists.values.map(\.health.expiry) ?? [])
    }.filter { $0 > time }
      .min()
    next = online ? max(cooldown, poll) : nil
    guard let wake = [next, expiry].compactMap({ $0 }).min() else { return }
    timer = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(max(1, wake.timeIntervalSince(time)))) } catch {
        return
      }
      await self?.refresh(.poll)
    }
  }

  private func send(_ projection: Projection, reload: Bool = false) {
    feed.yield(
      Update(
        snapshot: projection.snapshot, labels: projection.labels, preferences: library.preferences,
        accounts: library.accounts, syncing: work != nil, next: next,
        storageError: storageError, reloadWidget: reload))
  }

  private func commit(sensitive: Bool = false) {
    let time = now()
    library.purge(at: time)
    var output = library.project(at: time, fixture: fixture, syncing: work != nil)
    var reload = false
    do {
      try store.save(library, sensitive: sensitive)
      if let prior = published {
        var comparison = output.snapshot
        comparison.produced = prior.produced
        comparison.generation = prior.generation
        if comparison == prior { output.snapshot = prior }
      }
      if output.snapshot != published || storageError != nil || !store.hasSnapshot(output.snapshot)
      {
        try store.publish(output.snapshot)
        published = output.snapshot
        reload = true
      }
      storageError = nil
    } catch {
      storageError =
        "Couldn’t save Glance data. Check free space and App Group signing, then refresh."
      if sensitive {
        do {
          try store.invalidateShared()
          published = nil
          reload = true
        } catch {
          storageError =
            "Couldn’t clear the widget file. Remove the widget until storage access is restored."
        }
      }
    }
    send(output, reload: reload)
  }

  func waitForIdle() async { await work?.value }
}

extension SyncCoordinator {
  /// One request at a time per account. Up to three accounts make progress independently.
  private func fetch(_ accounts: [Account], full: Bool, generation: UUID) async {
    await withTaskGroup(of: Void.self) { group in
      for (offset, account) in accounts.enumerated() {
        if offset >= 3 { await group.next() }
        guard generation == epoch, !Task.isCancelled else { break }
        group.addTask { await self.fetchAccount(account, full: full, generation: generation) }
      }
    }
    guard generation == epoch else { return }
    work = nil
    schedule()
    commit()
  }

  private func save(_ account: Account, generation: UUID, sensitive: Bool = false) {
    guard epoch == generation, !Task.isCancelled,
      let index = library.accounts.firstIndex(where: { $0.id == account.id })
    else { return }
    library.accounts[index] = account
    commit(sensitive: sensitive)
  }

  private func fetchAccount(_ original: Account, full: Bool, generation: UUID) async {
    var account = original
    let api = client(account.subject)
    let start = now()
    let window = FetchWindow(at: start)
    account.lastAttempt = start
    account.cooldown = nil
    account.problem = nil
    // Never let a late response overwrite changed privacy or selection state.
    guard generation == epoch, !Task.isCancelled else { return }
    if full || start.timeIntervalSince(account.listed ?? .distantPast) >= 21600 {
      do {
        let list = try await api.list()
        guard generation == epoch, !Task.isCancelled else { return }
        let old = account.selected
        account.reconcile(list, now: now())
        save(account, generation: generation, sensitive: old != account.selected)
      } catch {
        _ = account.record(error)
        save(account, generation: generation, sensitive: account.windows.isEmpty)
        return
      }
    }
    let sources = account.selected.sorted()
    for (offset, source) in sources.enumerated() {
      if let until = account.sourceCooldowns[source], until > now() {
        account.problem = "A calendar is temporarily unavailable. Glance will retry."
        continue
      }
      do {
        let events = try await api.events(
          calendarID: source, from: window.range.start,
          to: window.range.end, timeZone: window.zone)
        guard generation == epoch, !Task.isCancelled else { return }
        let prior = account.windows[source]?.entries ?? [:]
        account.replace(
          source, events: events, coverage: window.range, at: now(),
          location: library.preferences.showLocation)
        let current = account.windows[source]?.entries ?? [:]
        let invalidated = prior.contains { id, old in
          guard let fresh = current[id] else { return true }
          return fresh.event != old.event
        }
        // Publish a complete replacement before awaiting a slower calendar.
        save(account, generation: generation, sensitive: invalidated)
      } catch {
        guard generation == epoch, !Task.isCancelled else { return }
        if account.record(error, source: source) {
          for pending in sources.dropFirst(offset + 1) { account.windows[pending]?.failed = true }
          save(account, generation: generation, sensitive: account.windows.isEmpty)
          return
        }
        save(account, generation: generation, sensitive: account.denied.contains(source))
      }
    }
    if !account.denied.isEmpty {
      do {
        let list = try await api.list()
        guard generation == epoch, !Task.isCancelled else { return }
        account.reconcile(list, now: now())
      } catch {
        _ = account.record(error)
      }
    }
    if let feed = account.taskFeed, !account.reconnect, !feed.needsConsent,
      (feed.cooldown ?? .distantPast) <= now(), epoch == generation, !Task.isCancelled
    {
      let before = feed.lists
      do {
        account.taskFeed = try await fetchTasks(feed, api: api, window: window)
      } catch let authError as AuthError {
        _ = account.record(authError)
      } catch { return }
      guard generation == epoch, !Task.isCancelled else { return }
      let removed = before.contains { key, old in
        guard let new = account.taskFeed?.lists[key] else { return true }
        return old.rows != new.rows
      }
      save(account, generation: generation, sensitive: removed || account.reconnect)
    }
    if account.problem == nil && account.tasksProblem == nil { account.lastComplete = now() }
    save(account, generation: generation)
    if !account.reconnect && account.cooldown == nil
      && start.timeIntervalSince(account.colored ?? .distantPast) >= 86400
    {
      do {
        account.palette = try await api.colors()
        account.colored = now()
      } catch let auth as AuthError where auth.requiresReconnect {
        _ = account.record(auth)
      } catch GoogleAPIError.quota(let date) {
        account.cooldown = date
      } catch GoogleAPIError.unauthorized {
        _ = account.record(GoogleAPIError.unauthorized)
      } catch {
        // A palette is optional. Existing calendar colors remain usable.
        return
      }
      save(account, generation: generation, sensitive: account.reconnect)
    }
  }
}

extension SyncCoordinator {
  private func fetchTasks(_ previous: TaskFeed, api: GoogleCalendarClient, window: FetchWindow)
    async throws -> TaskFeed
  {
    var feed = previous
    feed.problem = nil
    feed.cooldown = nil
    do {
      let lists = try await api.taskLists()
      try Task.checkCancellation()
      feed.emptyCoverage =
        lists.isEmpty
        ? ScheduleSource(success: now(), coverage: window.range, rows: []) : nil
      let ids = Set(lists.map(\.id))
      feed.lists = feed.lists.filter { ids.contains($0.key) }
      for list in lists {
        do {
          let tasks = try await api.tasks(
            listID: list.id, from: window.range.start,
            to: window.range.end, timeZone: window.zone)
          try Task.checkCancellation()
          try feed.replace(list.id, tasks: tasks, window: window, at: now())
        } catch let error as AuthError { throw error } catch {
          try Task.checkCancellation()
          if feed.record(error, listID: list.id) { break }
        }
      }
    } catch let error as AuthError { throw error } catch {
      try Task.checkCancellation()
      _ = feed.record(error)
    }
    return feed
  }
}
