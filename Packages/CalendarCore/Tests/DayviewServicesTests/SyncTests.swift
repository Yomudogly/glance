import CalendarCore
import Foundation
import Testing

@testable import DayviewServices

private let first = Identity(subject: "first", email: "first@example.invalid")
private let second = Identity(subject: "second", email: "second@example.invalid")

// The test drives time without waiting on the scheduler or changing the machine's clock.
private final class TestClock: @unchecked Sendable {
  private let lock = NSLock()
  private var clock = Date(timeIntervalSince1970: 1_767_225_600)  // 2026-01-01 00:00 UTC

  func now() -> Date { lock.withLock { clock } }
  func advance(_ seconds: TimeInterval) { lock.withLock { clock.addTimeInterval(seconds) } }
}

private final class TestKeychain: CredentialStore, @unchecked Sendable {
  private let lock = NSLock()
  private var items = [String: String]()
  private var locked = false

  func setLocked(_ value: Bool) { lock.withLock { locked = value } }

  func read(_ subject: String) throws -> String? {
    try lock.withLock {
      if locked { throw AuthError.keychainLocked }
      return items[subject]
    }
  }

  func save(_ value: String, for subject: String) {
    lock.withLock { items[subject] = value }
  }

  func deleteAll() throws {
    try lock.withLock {
      if locked { throw AuthError.keychainLocked }
      items.removeAll()
    }
  }

  func delete(_ subject: String) throws {
    try lock.withLock {
      if locked { throw AuthError.keychainLocked }
      items[subject] = nil
    }
  }
}

private struct Grants: AuthorizationProvider {
  func authorize(includeTasks: Bool) async throws -> (Identity, Grant) { throw AuthError.denied }
  func revoke(_ token: String) async throws { throw AuthError.network }
  func refresh(_ token: String) async throws -> Grant {
    if token == "revoked" { throw AuthError.invalidGrant }
    return Grant(access: token, expiry: .distantFuture, refresh: nil)
  }
}

private actor CalendarTransport {
  enum Response {
    case valid, partialEvents, partialList, deleted, empty, quota, missing, delayed, slowSecond,
      unavailableFirst, brokenTeam
  }

  private var response: Response = .valid
  private var inFlight: CheckedContinuation<Void, Never>?
  private let (started, didStart) = AsyncStream<Void>.makeStream()
  private let (completed, didComplete) = AsyncStream<Bool>.makeStream()
  private(set) var requests = 0
  private(set) var eventRequests = 0
  private(set) var taskRequests = 0
  enum TaskResult { case normal, removed, denied, missingList, badPage, delayed }
  private var taskResult: TaskResult = .normal
  func showTasks(_ result: TaskResult) { taskResult = result }

  func respond(_ response: Response) { self.response = response }

  func waitForRequest(_ host: SyncCoordinator) async -> Bool {
    // Close the signal on a short-circuited refresh as well as a normal request.
    Task {
      await host.waitForIdle()
      didStart.finish()
    }
    for await _ in started { return true }
    return false
  }

  func release() async -> Bool {
    inFlight?.resume()
    for await cancelled in completed { return cancelled }
    return false
  }

  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    requests += 1
    let url = try #require(request.url)
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
    let page = query?.first { $0.name == "pageToken" }?.value
    func reply(_ json: String, status: Int = 200, headers: [String: String]? = nil) -> (
      Data, HTTPURLResponse
    ) {
      (
        Data(json.utf8),
        HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
      )
    }
    switch url.lastPathComponent {
    case "lists":
      taskRequests += 1
      if taskResult == .missingList { return reply(#"{"items":[]}"#) }
      if taskResult == .denied {
        return reply(#"{"error":{"errors":[{"reason":"insufficientPermissions"}]}}"#, status: 403)
      }
      return reply(#"{"items":[{"id":"secret-list","title":"Household"}]}"#)
    case "tasks":
      taskRequests += 1
      if taskResult == .removed { return reply(#"{"kind":"tasks#tasks"}"#) }
      if taskResult == .badPage {
        return page == nil ? reply(#"{"items":[],"nextPageToken":"last"}"#) : reply("bad page")
      }
      if taskResult == .delayed {
        await withCheckedContinuation { continuation in
          inFlight = continuation
          didStart.yield()
        }
        didComplete.yield(Task.isCancelled)
      }
      return reply(
        #"{"items":[{"id":"secret-id","title":"Order samples","due":"2026-01-01T00:00:00Z","status":"needsAction"}]}"#
      )
    case "calendarList":
      if response == .partialList {
        if page == nil { return reply(#"{"items":[],"nextPageToken":"tail"}"#) }
        return reply("invalid")
      }
      if response == .missing && eventRequests > 1 { return reply(#"{"items":[]}"#) }
      if page == nil {
        return reply(
          #"{"items":[{"id":"home","summary":"Home","accessRole":"owner","primary":true}],"nextPageToken":"more"}"#
        )
      }
      return reply(
        #"{"items":[{"id":"team","summary":"Team","accessRole":"reader"},{"id":"busy","accessRole":"freeBusyReader"}]}"#
      )
    case "colors":
      return reply(#"{"event":{},"calendar":{}}"#)
    case "events":
      eventRequests += 1
      let subject =
        request.value(forHTTPHeaderField: "Authorization") == "Bearer first" ? "First" : "Second"
      let calendar = url.deletingLastPathComponent().lastPathComponent
      let item = #"""
        {"id":"one","summary":"\#(subject) \#(calendar)","start":{"dateTime":"2026-01-01T00:05:00Z"},
         "end":{"dateTime":"2026-01-01T01:00:00Z"},"htmlLink":"https://calendar.google.com/calendar/event?eid=one",
         "hangoutLink":"https://meet.google.com/abc-defg-hij"}
        """#
      switch response {
      case .partialEvents:
        if page == nil {
          return reply(#"{"items":[{"id":"one","status":"cancelled"}],"nextPageToken":"empty"}"#)
        }
        if page == "empty" { return reply(#"{"items":[],"nextPageToken":"tail"}"#) }
        return reply("invalid")
      case .deleted: return reply(#"{"items":[{"id":"one","status":"cancelled"}]}"#)
      case .empty: return reply(#"{"items":[]}"#)
      case .quota: return reply("{}", status: 429, headers: ["Retry-After": "1800"])
      case .missing: return reply("{}", status: 404)
      case .brokenTeam where calendar == "team": return reply("invalid")
      case .unavailableFirst where calendar == "home": return reply("{}", status: 503)
      case .slowSecond where calendar == "home": return reply(#"{"items":[]}"#)
      case .slowSecond, .delayed:
        await withCheckedContinuation { continuation in
          inFlight = continuation
          didStart.yield()
        }
        didComplete.yield(Task.isCancelled)
      case .valid, .partialList, .brokenTeam, .unavailableFirst: break
      }
      return reply(#"{"items":[\#(item)]}"#)
    default: throw GoogleAPIError.rejected
    }
  }
}

private final class SyncFixture {
  let directory = FileManager.default.temporaryDirectory.appending(
    path: "DayviewTests-" + UUID().uuidString)
  let clock = TestClock()
  let keys = TestKeychain()
  let google = CalendarTransport()
  let store: PrivateStore
  let shared: URL

  init() throws {
    let file = directory.appending(path: "snapshot.json")
    shared = file
    store = PrivateStore(root: directory, shared: { file })
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  }

  deinit { try? FileManager.default.removeItem(at: directory) }

  func coordinator(storage: PrivateStore? = nil) -> SyncCoordinator {
    let auth = GoogleAuth(provider: Grants(), store: keys)
    return SyncCoordinator(auth: auth, store: storage ?? store, now: clock.now) {
      [clock, google] subject in
      GoogleCalendarClient(
        token: { force in try await auth.token(subject: subject, force: force) },
        transport: google.send, now: clock.now, sleep: { _ in }, jitter: { 0 })
    }
  }

  func connect(_ identity: Identity = first, to coordinator: SyncCoordinator) async throws
    -> Account
  {
    keys.save(identity.subject, for: identity.subject)
    try await coordinator.connected(identity)
    await coordinator.waitForIdle()
    let accounts = try store.read().accounts
    return try #require(accounts.first { $0.subject == identity.subject })
  }

  func snapshot() throws -> Snapshot { try #require(SharedFile.read(from: shared)) }
}

struct SyncTests {
  @Test func newInstallCanEnterAndExitDemoWithoutGoogle() async throws {
    let f = try SyncFixture()
    let host = f.coordinator()
    #expect(try f.store.read() == Library())
    await host.refresh(.launch)
    #expect(try f.snapshot().state == .connect)
    await host.setDemo(true)
    await host.refresh(.manual)
    #expect(try f.snapshot().demo)
    #expect(try !f.snapshot().sources.isEmpty)
    #expect(try f.store.read().accounts.isEmpty)
    await host.setDemo(false)
    #expect(try f.snapshot().state == .connect)
    #expect(try f.snapshot().sources.isEmpty)
    #expect(await f.google.requests == 0)
  }

  @Test func revokedAccountIsIsolatedAndCanReconnectWithoutDuplicates() async throws {
    let f = try SyncFixture()
    let host = f.coordinator()
    let account = try await f.connect(to: host)
    #expect(account.selected == ["home"])
    await host.select(account.id, calendars: ["home", "team", "busy"])
    await host.waitForIdle()
    _ = try await f.connect(second, to: host)
    let snapshot = try f.snapshot()
    #expect(snapshot.sources.count == 3)
    let revoked = try #require(
      snapshot.sources.flatMap(\.rows).first { $0.title == "Second home" }?.eventID)
    f.keys.save("revoked", for: second.subject)
    let restarted = f.coordinator()
    await restarted.refresh(.launch)
    await restarted.waitForIdle()
    let partial = try f.snapshot()
    #expect(partial.partial)
    #expect(partial.sources.flatMap(\.rows).map(\.title).sorted() == ["First home", "First team"])
    #expect(try f.store.read().accounts.filter(\.reconnect).map(\.subject) == [second.subject])
    #expect(try f.keys.read(second.subject) == nil)
    #expect(await restarted.destination(.event(revoked))?.url == Destination.calendar)
    _ = try await f.connect(second, to: restarted)
    #expect(try f.store.read().accounts.count == 2)
    #expect(try f.snapshot().sources.count == 3)
    #expect(try !f.snapshot().partial)
  }

  @Test func healthyCalendarCannotExtendFailedCalendarFreshness() async throws {
    let f = try SyncFixture()
    let host = f.coordinator()
    let account = try await f.connect(to: host)
    await host.select(account.id, calendars: ["home", "team"])
    await host.waitForIdle()
    let prior = f.clock.now()
    f.clock.advance(31 * 60)
    await f.google.respond(.brokenTeam)
    await host.refresh(.poll)
    await host.waitForIdle()
    let partial = try f.snapshot()
    let team = try #require(partial.sources.first { $0.rows.first?.title == "First team" })
    let home = try #require(partial.sources.first { $0.rows.first?.title == "First home" })
    #expect(team.failed && team.success == prior)
    #expect(!home.failed && home.success == f.clock.now())
    let agenda = partial.agenda(at: f.clock.now())
    #expect(agenda.stale && agenda.partial)
    #expect(agenda.items.filter(\.canJoin).map(\.row.title) == ["First home"])
    #expect(try f.store.read().accounts.first?.lastComplete == prior)
  }

  @Test(arguments: [CalendarTransport.Response.partialEvents, .partialList])
  fileprivate func failedPageRetainsLastCompleteGeneration(_ response: CalendarTransport.Response)
    async throws
  {
    let f = try SyncFixture()
    let host = f.coordinator()
    _ = try await f.connect(to: host)
    let prior = try #require(f.snapshot().sources.first)
    f.clock.advance(60)
    await f.google.respond(response)
    await host.refresh(.manual)
    await host.waitForIdle()
    let retained = try #require(f.snapshot().sources.first)
    #expect(retained.failed)
    #expect(retained.rows == prior.rows)
    #expect(retained.success == prior.success)
    if response == .partialEvents { #expect(await f.google.eventRequests == 4) }
    #expect(try f.store.read().accounts.first?.selected == ["home"])
    #expect(try f.snapshot().agenda(at: f.clock.now()).items.first?.canJoin == false)
  }

  @Test(arguments: [CalendarTransport.Response.empty, .deleted])
  fileprivate func completeReplacementClearsOldEvents(_ response: CalendarTransport.Response)
    async throws
  {
    let f = try SyncFixture()
    let host = f.coordinator()
    _ = try await f.connect(to: host)
    let key = try #require(f.snapshot().sources.first?.rows.first?.eventID)
    await f.google.respond(response)
    await host.refresh(.manual)
    await host.waitForIdle()
    #expect(try f.snapshot().sources.first?.rows == [])
    #expect(try f.snapshot().state == .ready)
    #expect(await host.destination(.event(key))?.url == Destination.calendar)
  }

  @Test func missingCalendarIsConfirmedAndRemoved() async throws {
    let f = try SyncFixture()
    let host = f.coordinator()
    _ = try await f.connect(to: host)
    await f.google.respond(.missing)
    await host.refresh(.manual)
    await host.waitForIdle()
    let account = try #require(f.store.read().accounts.first)
    #expect(account.calendars.isEmpty)
    #expect(account.selected.isEmpty)
    #expect(account.windows.isEmpty)
    #expect(try f.snapshot().sources.isEmpty)
  }

  @Test func serverCooldownSurvivesRelaunchAndManualRefresh() async throws {
    let f = try SyncFixture()
    let host = f.coordinator()
    _ = try await f.connect(to: host)
    await f.google.respond(.quota)
    await host.refresh(.manual)
    await host.waitForIdle()
    let count = await f.google.requests
    let restarted = f.coordinator()
    f.clock.advance(1799)
    await restarted.refresh(.manual)
    await restarted.waitForIdle()
    #expect(await f.google.requests == count)
    #expect(try f.snapshot().sources.first?.failed == true)
    await f.google.respond(.valid)
    f.clock.advance(1)
    await restarted.refresh(.manual)
    await restarted.waitForIdle()
    #expect(await f.google.eventRequests == 3)
    #expect(try f.snapshot().sources.first?.failed == false)
    #expect(try f.snapshot().sources.first?.rows.count == 1)
  }

  @Test func offlineMaintenancePurgesAgedDataWithoutRequests() async throws {
    let f = try SyncFixture()
    let host = f.coordinator()
    _ = try await f.connect(to: host)
    let key = try #require(f.snapshot().sources.first?.rows.first?.eventID)
    let requests = await f.google.requests
    await host.connectivity(false)
    f.clock.advance(31 * 60)
    await host.refresh(.resume)
    let cached = try f.snapshot().agenda(at: f.clock.now())
    #expect(cached.stale)
    #expect(cached.items.first?.canJoin == false)
    f.clock.advance(25 * 3600)
    await host.refresh(.time)
    #expect(try f.store.read().accounts.first?.windows.isEmpty == true)
    #expect(try f.snapshot().sources.isEmpty)
    #expect(await host.destination(.event(key))?.url == Destination.calendar)
    #expect(await f.google.requests == requests)
    await host.connectivity(true)
    await host.waitForIdle()
    #expect(await f.google.eventRequests == 2)
    #expect(try f.snapshot().sources.first?.success == f.clock.now())
  }

  @Test(arguments: [false, true])
  func lateResponseAfterDeselectOrRemovalCannotRestoreData(remove: Bool) async throws {
    let f = try SyncFixture()
    let host = f.coordinator()
    let account = try await f.connect(to: host)
    let key = try #require(f.snapshot().sources.first?.rows.first?.eventID)
    await f.google.respond(.delayed)
    await host.refresh(.manual)
    try #require(await f.google.waitForRequest(host))
    await host.refresh(.manual)
    await host.refresh(.resume)
    #expect(await f.google.eventRequests == 2)
    if remove {
      _ = try await host.remove(account.id, revoke: false)
    } else {
      await host.select(account.id, calendars: [])
    }
    #expect(try f.snapshot().sources.isEmpty)
    #expect(await f.google.release())
    await host.waitForIdle()
    #expect(await host.destination(.event(key))?.url == Destination.calendar)
    #expect(try f.snapshot().sources.isEmpty)
    let accounts = try f.store.read().accounts
    #expect(accounts.count == (remove ? 0 : 1))
    #expect(accounts.allSatisfy { $0.selected.isEmpty && $0.windows.isEmpty })
    #expect(try f.keys.read(first.subject) == (remove ? nil : first.subject))
  }

  @Test func clearCacheRetainsAccountButRemoveAllClearsCredentialsAndPreferences() async throws {
    let f = try SyncFixture()
    let host = f.coordinator()
    _ = try await f.connect(to: host)
    _ = try await f.connect(second, to: host)
    var prefs = Preferences()
    prefs.clock = .twentyFour
    await host.preferences(prefs)
    await host.connectivity(false)
    await host.clearCache()
    let retained = try f.store.read()
    #expect(retained.preferences.clock == .twentyFour)
    #expect(retained.accounts.count == 2)
    #expect(retained.accounts.allSatisfy { $0.selected == ["home"] && $0.windows.isEmpty })
    #expect(try f.keys.read(first.subject) != nil)
    #expect(try f.snapshot().sources.isEmpty)
    await host.connectivity(true)
    await host.waitForIdle()
    let key = try #require(f.snapshot().sources.first?.rows.first?.eventID)
    try await host.removeAll()
    let restarted = f.coordinator()
    #expect(await restarted.destination(.event(key))?.url == Destination.calendar)
    #expect(try f.store.read() == Library())
    #expect(try f.keys.read(first.subject) == nil)
    #expect(try f.keys.read(second.subject) == nil)
    #expect(try f.snapshot().state == .connect)
  }

  @Test func lockedKeychainRetainsLoginAndDefersCleanupUntilUnlock() async throws {
    let f = try SyncFixture()
    _ = try await f.connect(to: f.coordinator())
    f.keys.setLocked(true)
    let restarted = f.coordinator()
    await restarted.refresh(.launch)
    await restarted.waitForIdle()
    let account = try #require(f.store.read().accounts.first)
    #expect(!account.reconnect)
    #expect(account.problem != nil)
    #expect(try f.snapshot().sources.first?.failed == true)
    f.keys.setLocked(false)
    await restarted.refresh(.manual)
    await restarted.waitForIdle()
    #expect(try f.store.read().accounts.first?.problem == nil)
    #expect(try f.snapshot().sources.first?.failed == false)
    f.keys.setLocked(true)
    await #expect(throws: AuthError.keychainLocked) { try await restarted.removeAll() }
    #expect(try f.snapshot().state == .connect)
    #expect(try f.store.read().accounts.first?.pendingRemoval == true)
    f.keys.setLocked(false)
    try await restarted.removeAll()
    #expect(try f.keys.read(first.subject) == nil)
    #expect(try f.store.read().accounts.isEmpty)
  }

  @Test func corruptSnapshotRecoversEvenIfContentIsUnchanged() async throws {
    let f = try SyncFixture()
    let host = f.coordinator()
    _ = try await f.connect(to: host)
    let prior = try f.snapshot()
    try Data("{".utf8).write(to: f.shared)
    #expect(SharedFile.read(from: f.shared) == nil)
    await host.refresh(.manual)
    await host.waitForIdle()
    #expect(try f.snapshot().sources == prior.sources)
  }

  @Test func invalidPrivateFileIsPreservedUntilRestored() async throws {
    let f = try SyncFixture()
    _ = try await f.connect(to: f.coordinator())
    let file = f.directory.appending(path: "Dayview/Library.json")
    let intact = try Data(contentsOf: file)
    let damaged = Data("{".utf8)
    try damaged.write(to: file)
    let restarted = f.coordinator()
    var updates = restarted.updates.makeAsyncIterator()
    await restarted.refresh(.launch)
    let error = await updates.next()
    #expect(error?.storageError != nil)
    #expect(error?.snapshot.state == .retry)
    #expect(try Data(contentsOf: file) == damaged)
    try intact.write(to: file)
    await restarted.refresh(.manual)
    await restarted.waitForIdle()
    #expect(try f.store.read().accounts.count == 1)
    #expect(try f.snapshot().state == .ready)
  }

  @Test func sharedStorageFailurePreservesLastValidFileAndRetries() async throws {
    let f = try SyncFixture()
    _ = try await f.connect(to: f.coordinator())
    let prior = try f.snapshot()
    let failing = PrivateStore(root: f.directory) { [shared = f.shared, clock = f.clock] in
      if clock.now() == prior.produced { throw CocoaError(.fileWriteOutOfSpace) }
      return shared
    }
    let restarted = f.coordinator(storage: failing)
    var updates = restarted.updates.makeAsyncIterator()
    await restarted.refresh(.launch)
    await restarted.waitForIdle()
    let error = await updates.next()
    #expect(error?.storageError != nil)
    #expect(try f.snapshot() == prior)
    f.clock.advance(60)
    await restarted.refresh(.manual)
    await restarted.waitForIdle()
    #expect(try f.snapshot().sources.first?.success == f.clock.now())
    for file in [f.shared, f.directory.appending(path: "Dayview/Library.json")] {
      let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
      #expect(attributes[.posixPermissions] as? Int == 0o600)
    }
  }
}

extension SyncTests {
  @Test func delayedSecondSourceCannotKeepDeletedRoomActive() async throws {
    let f = try SyncFixture()
    let host = f.coordinator()
    let account = try await f.connect(to: host)
    await host.select(account.id, calendars: ["home", "team"])
    await host.waitForIdle()
    let key = try #require(f.snapshot().sources.first?.rows.first?.joinID)
    await f.google.respond(.slowSecond)
    await host.refresh(.manual)
    try #require(await f.google.waitForRequest(host))
    let destination = await host.destination(.join(key))
    _ = await f.google.release()
    await host.waitForIdle()
    #expect(destination?.url == Destination.calendar)
  }

  @Test func temporaryFailureOfFirstCalendarDoesNotStarveSecond() async throws {
    let f = try SyncFixture()
    let host = f.coordinator()
    let account = try await f.connect(to: host)
    f.clock.advance(60)
    await f.google.respond(.unavailableFirst)
    await host.select(account.id, calendars: ["team", "home"])
    await host.waitForIdle()
    let updated = try #require(f.store.read().accounts.first)
    #expect(updated.windows["team"]?.success == f.clock.now())
    #expect(updated.windows["home"]?.failed == true)
    #expect(updated.sourceCooldowns["home"] != nil)
    #expect(updated.cooldown == nil)
  }

  @Test func interruptedPrivacySaveCannotRestoreOldRoutesOnLaunch() async throws {
    let f = try SyncFixture()
    _ = try await f.connect(to: f.coordinator())
    let key = try #require(f.snapshot().sources.first?.rows.first?.eventID)
    var library = try f.store.read()
    library.preferences.privacy = true
    let full = PrivateStore(root: f.directory, privateLimit: 1, shared: { [url = f.shared] in url })
    #expect(throws: CocoaError.self) { try full.save(library, sensitive: true) }
    let retry = f.coordinator()
    #expect(await retry.destination(.event(key))?.url == Destination.calendar)
    await retry.refresh(.launch)
    await retry.waitForIdle()
    #expect(try f.store.read().preferences.privacy)
    #expect(try f.snapshot().sources.isEmpty)
  }

  @Test func confirmedResetRemovesOrphanGrantAndRecoversDamagedStore() async throws {
    let f = try SyncFixture()
    _ = try await f.connect(to: f.coordinator())
    f.keys.save("orphaned", for: "other")
    try Data("broken".utf8).write(to: f.directory.appending(path: "Dayview/Library.json"))
    let reset = f.coordinator()
    await #expect(throws: CocoaError.self) { try await reset.connect(expectedSubject: nil) }
    try await reset.removeAll()
    #expect(try f.keys.read("other") == nil)
    #expect(try f.store.read() == Library())
  }
}

extension SyncTests {
  private var taskIdentity: Identity {
    Identity(subject: first.subject, email: first.email, tasksGranted: true)
  }

  @Test func taskConsentIsOptionalAndPreservesExistingCalendarSelection() async throws {
    let f = try SyncFixture()
    let host = f.coordinator()
    let account = try await f.connect(to: host)
    await host.select(account.id, calendars: ["team"])
    await host.waitForIdle()
    #expect(await f.google.taskRequests == 0)
    let upgraded = try await f.connect(taskIdentity, to: host)
    #expect(upgraded.id == account.id)
    #expect(upgraded.selected == ["team"])
    let snapshot = try f.snapshot()
    let task = try #require(snapshot.sources.flatMap(\.rows).first { $0.isTask })
    #expect(task.title == "Order samples")
    #expect(task.interval == .allDay("2026-01-01", "2026-01-02"))
    #expect(task.joinID == nil && task.eventID == nil)
    let text = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
    #expect(
      !text.contains("secret-list") && !text.contains("secret-id") && !text.contains("Household"))
    var zone = Calendar(identifier: .gregorian)
    zone.timeZone = try #require(TimeZone(identifier: "America/New_York"))
    let agenda = snapshot.agenda(at: f.clock.now(), calendar: zone)
    #expect(agenda.tomorrow.first?.row.isTask == true)
    zone.timeZone = try #require(TimeZone(identifier: "Asia/Bangkok"))
    #expect(snapshot.agenda(at: f.clock.now(), calendar: zone).today.first?.row.isTask == true)
    let restart = f.coordinator()
    await restart.refresh(.launch)
    await restart.waitForIdle()
    #expect(try f.snapshot().sources.flatMap(\.rows).contains(task))
    var prefs = Preferences()
    prefs.privacy = true
    await restart.preferences(prefs)
    let redacted = try f.snapshot().sources.flatMap(\.rows)
    #expect(redacted.allSatisfy { !$0.isTask && $0.title == "Busy" && $0.color == nil })
    await restart.stopTasks(account.id)
    await restart.waitForIdle()
    #expect(try f.store.read().accounts.first?.taskFeed == nil)
    #expect(try f.snapshot().sources.count == 1)
  }

  @Test func tasksFailureAndPermissionLossLeaveCalendarIntact() async throws {
    let f = try SyncFixture()
    let host = f.coordinator()
    _ = try await f.connect(taskIdentity, to: host)
    let original = try #require(f.snapshot().sources.flatMap(\.rows).first { $0.isTask })
    let meeting = try #require(f.snapshot().sources.flatMap(\.rows).first { $0.joinID != nil })
    await f.google.showTasks(.badPage)
    await host.refresh(.manual)
    await host.waitForIdle()
    let stale = try f.snapshot()
    #expect(stale.partial)
    #expect(stale.sources.contains { $0.failed && $0.rows.contains(original) })
    await f.google.showTasks(.denied)
    await host.refresh(.manual)
    await host.waitForIdle()
    #expect(try f.snapshot().sources.flatMap(\.rows) == [meeting])
    let a = try #require(f.store.read().accounts.first)
    #expect(!a.reconnect && a.tasksNeedConsent)
    let count = await f.google.taskRequests
    await host.refresh(.manual)
    await host.waitForIdle()
    #expect(await f.google.taskRequests == count)
  }

  @Test(arguments: [CalendarTransport.TaskResult.removed, .missingList])
  fileprivate func completedTasksAndRemovedListsClearOldRows(_ result: CalendarTransport.TaskResult)
    async throws
  {
    let f = try SyncFixture()
    let host = f.coordinator()
    _ = try await f.connect(taskIdentity, to: host)
    await f.google.showTasks(result)
    await host.refresh(.manual)
    await host.waitForIdle()
    #expect(try !f.snapshot().sources.flatMap(\.rows).contains { $0.isTask })
    #expect(try !f.snapshot().partial)
  }

  @Test func delayedTaskResponseCannotRestoreDisabledFeed() async throws {
    let f = try SyncFixture()
    let host = f.coordinator()
    let account = try await f.connect(taskIdentity, to: host)
    await f.google.showTasks(.delayed)
    await host.refresh(.manual)
    try #require(await f.google.waitForRequest(host))
    await host.stopTasks(account.id)
    #expect(await f.google.release())
    await host.waitForIdle()
    #expect(try f.store.read().accounts.first?.taskFeed == nil)
    #expect(try !f.snapshot().sources.flatMap(\.rows).contains { $0.isTask })
  }

  @Test func taskDatesAndActionsAreStrict() throws {
    #expect(Interval.taskDay("2026-02-29") == nil)
    #expect(Interval.taskDay("2024-02-29") == .allDay("2024-02-29", "2024-03-01"))
    let now = Date(timeIntervalSince1970: 1_767_225_600)
    var snapshot = Snapshot.demo(at: now)
    snapshot.sources[0].rows = [
      ScheduleRow(
        id: UUID(), eventID: UUID(), title: "Task", interval: .allDay("2026-01-01", "2026-01-02"),
        isTask: true)
    ]
    #expect(!snapshot.validate())
  }
}
