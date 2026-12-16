import CryptoKit
import Foundation
import Testing

@testable import DayviewServices

private final class MemoryStore: CredentialStore, @unchecked Sendable {
  private let lock = NSLock()
  private var items: [String: String]
  private let locked: Bool

  init(_ items: [String: String] = [:], locked: Bool = false) {
    self.items = items
    self.locked = locked
  }

  func read(_ subject: String) throws -> String? {
    if locked { throw AuthError.keychainLocked }
    return lock.withLock { items[subject] }
  }

  func deleteAll() throws {
    try lock.withLock {
      if locked { throw AuthError.keychainLocked }
      items.removeAll()
    }
  }

  func delete(_ subject: String) {
    lock.withLock { items[subject] = nil }
  }

  func save(_ value: String, for subject: String) {
    lock.withLock { items[subject] = value }
  }
}

private actor Provider: AuthorizationProvider {
  let grant: Grant
  var calls = 0
  var delayed: CheckedContinuation<Void, Never>?

  init(refresh: String? = nil) {
    grant = Grant(access: "access", expiry: .distantFuture, refresh: refresh)
  }

  func authorize(includeTasks: Bool) async throws -> (Identity, Grant) {
    (Identity(subject: "one", email: "first@example.invalid"), grant)
  }

  func refresh(_ token: String) async throws -> Grant {
    calls += 1
    if token == "expired" { throw AuthError.invalidGrant }
    if token == "slow" { await withCheckedContinuation { delayed = $0 } }
    return grant
  }

  func revoke(_ token: String) async throws { throw AuthError.network }
}

private actor MockGoogle: OAuthTransport {
  var requests: [URLRequest] = []
  var replies: [(Int, String)]

  init(_ replies: [(Int, String)]) { self.replies = replies }

  func send(_ request: URLRequest) throws -> (Int, Data) {
    requests.append(request)
    guard !replies.isEmpty else { throw AuthError.invalidResponse }
    let (status, body) = replies.removeFirst()
    return (status, Data(body.utf8))
  }
}

struct AuthTests {
  @Test func onlyInstalledClient() async throws {
    #expect(
      OAuthClient.parse(Data(#"{"web":{"client_id":"123.apps.googleusercontent.com"}}"#.utf8))
        == nil)
    #expect(
      OAuthClient.parse(Data(#"{"installed":{"client_id":"123.apps.googleusercontent.com"}}"#.utf8))
        != nil)
    let provider = GoogleOAuth(client: nil)
    await #expect(throws: AuthError.configuration) {
      try await provider.authorize(includeTasks: false)
    }
  }

  @Test func rejectsAmbiguousAndForgedHTTP() throws {
    func parse(_ target: String, method: String = "GET", host: String = "127.0.0.1:9280")
      -> Result<Loopback.Callback, AuthError>?
    {
      let http = "\(method) \(target) HTTP/1.1\r\nHost: \(host)\r\n\r\n"
      return Loopback.parse(Data(http.utf8), state: "once", port: 9280)
    }
    let good = "/?state=once&code=4%2Fxyz"
    #expect(try parse(good)?.get().code == "4/xyz")
    #expect(parse(good, method: "POST") == nil)
    #expect(parse(good, host: "127.0.0.1:9281") == nil)
    #expect(parse(good, host: "localhost:9280") == nil)
    #expect(parse(good, host: "127.0.0.1:9280\r\nHost: 127.0.0.1:9280") == nil)
    #expect(parse("/other" + good) == nil)
    #expect(parse(good + "&code=two") == nil)
    #expect(parse(good + "&error=denied") == nil)
    #expect(parse(good + "&state=again") == nil)
    #expect(parse("/?state=wrong&code=one") == nil)
    #expect(parse("/?state=once&code=%0a") == nil)
    #expect(throws: AuthError.denied) { try parse("/?state=once&error=access_denied")?.get() }
    #expect(throws: AuthError.administrator) {
      try parse("/?state=once&error=admin_policy_enforced")?.get()
    }
  }

  @Test @MainActor func boundedListener() async {
    let listener = Loopback()
    await #expect(throws: AuthError.timeout) {
      try await listener.receive(state: "once", timeout: .milliseconds(50)) { _ in true }
    }
    await #expect(throws: AuthError.busy) {
      try await listener.receive(state: "once") { _ in true }
    }
    await #expect(throws: AuthError.browser) {
      try await Loopback().receive(state: "once") { _ in false }
    }
  }

  @Test @MainActor func cancellation() async throws {
    let (ready, signal) = AsyncStream<Void>.makeStream()
    let provider = GoogleOAuth(client: OAuthClient(clientID: "test", clientSecret: nil)) { _ in
      signal.yield()
      return true
    }
    let store = MemoryStore()
    let auth = GoogleAuth(provider: provider, store: store)
    let pending = Task {
      defer { signal.finish() }
      return try await auth.connect()
    }
    for await _ in ready { break }
    await auth.cancel()
    await #expect(throws: AuthError.cancelled) { try await pending.value }
    #expect(try store.read("one") == nil)
  }

  @Test func preserveOrRotateAndCoalesce() async throws {
    let store = MemoryStore(["one": "previous"])
    let provider = Provider()
    let auth = GoogleAuth(provider: provider, store: store)
    _ = try await auth.connect()
    _ = try await auth.connect(expectedSubject: "one")
    #expect(try store.read("one") == "previous")
    await #expect(throws: AuthError.wrongAccount) { try await auth.connect(expectedSubject: "two") }
    #expect(try store.read("two") == nil)
    let rotatingProvider = Provider(refresh: "rotated")
    let renewed = GoogleAuth(provider: rotatingProvider, store: store)
    async let first = renewed.token(subject: "one")
    async let second = renewed.token(subject: "one")
    let results = try await [first, second]
    #expect(results == ["access", "access"])
    #expect(await rotatingProvider.calls == 1)
    #expect(try store.read("one") == "rotated")
    #expect(try await !renewed.remove(subject: "one", revoke: true))
    #expect(try store.read("one") == nil)
    await #expect(throws: AuthError.consentRequired) { try await auth.connect() }
  }

  @Test func removeDuringRefreshDiscardsLateWrite() async throws {
    let store = MemoryStore(["one": "slow"])
    let provider = Provider(refresh: "too-late")
    let auth = GoogleAuth(provider: provider, store: store)
    let task = Task { try await auth.token(subject: "one") }
    for _ in 0..<200 where await provider.delayed == nil {
      try await Task.sleep(for: .milliseconds(2))
    }
    let pending = try #require(await provider.delayed)
    #expect(try await auth.remove(subject: "one", revoke: false))
    pending.resume()
    await #expect(throws: AuthError.cancelled) { try await task.value }
    #expect(try store.read("one") == nil)
    await #expect(throws: AuthError.consentRequired) { try await auth.token(subject: "one") }
  }

  @Test func isolateGrantLossAndLock() async throws {
    let store = MemoryStore(["one": "expired", "two": "usable"])
    let provider = Provider()
    let auth = GoogleAuth(provider: provider, store: store)
    await #expect(throws: AuthError.invalidGrant) { try await auth.token(subject: "one") }
    #expect(try store.read("one") == nil)
    #expect(try await auth.token(subject: "two") == "access")
    let locked = GoogleAuth(provider: provider, store: MemoryStore(locked: true))
    await #expect(throws: AuthError.keychainLocked) { try await locked.token(subject: "two") }
    #expect(!AuthError.keychainLocked.requiresReconnect)
  }

  @Test func insufficientScopesAndRejectedGrant() async {
    let wire = MockGoogle([
      (
        200,
        #"{"access_token":"access","expires_in":3600,"scope":"openid email https://www.googleapis.com/auth/tasks.readonly","token_type":"Bearer"}"#
      ),
      (400, #"{"error":"invalid_grant","error_description":"sensitive"}"#),
    ])
    let provider = GoogleOAuth(
      client: OAuthClient(clientID: "test", clientSecret: nil), transport: wire)
    await #expect(throws: AuthError.missingScopes) { try await provider.refresh("test") }
    await #expect(throws: AuthError.invalidGrant) { try await provider.refresh("test") }
    #expect(!AuthError.invalidGrant.localizedDescription.contains("sensitive"))
  }
}

extension AuthTests {
  @Test(arguments: [false, true], [false, true])
  @MainActor func realLoopbackAndSimulatedGoogle(includeTasks: Bool, googleGrantedTasks: Bool)
    async throws
  {
    let calendar = [
      "openid", "email", "https://www.googleapis.com/auth/calendar.calendarlist.readonly",
      "https://www.googleapis.com/auth/calendar.events.readonly",
    ]
    let tasks = "https://www.googleapis.com/auth/tasks.readonly"
    let scopes = (calendar + (googleGrantedTasks ? [tasks] : [])).joined(separator: " ")
      .replacingOccurrences(of: " email ", with: " https://www.googleapis.com/auth/userinfo.email ")
    let wire = MockGoogle([
      (
        200,
        """
        {"access_token":"access","expires_in":3600,"scope":"\(scopes)","token_type":"Bearer","refresh_token":"new"}
        """
      ),
      (
        200,
        """
        {"issuer":"https://accounts.google.com","userinfo_endpoint":"https://openidconnect.googleapis.com/v1/userinfo"}
        """
      ),
      (200, #"{"sub":"one","email":"first@example.invalid","email_verified":true}"#),
    ])
    let (urls, signal) = AsyncStream<URL>.makeStream()
    let provider = GoogleOAuth(
      client: OAuthClient(clientID: "test", clientSecret: "a+b&c"), transport: wire
    ) {
      signal.yield($0)
      return true
    }
    let store = MemoryStore()
    let auth = GoogleAuth(provider: provider, store: store)
    let task = Task {
      defer { signal.finish() }
      return try await auth.connect(includeTasks: includeTasks)
    }
    defer { task.cancel() }
    var iterator = urls.makeAsyncIterator()
    let received = await iterator.next()
    let authorization = try #require(received)
    let items = URLComponents(url: authorization, resolvingAgainstBaseURL: false)?.queryItems ?? []
    func item(_ key: String) -> String? { items.first { $0.name == key }?.value }
    let redirect = try #require(item("redirect_uri"))
    let state = try #require(item("state"))
    #expect(redirect.hasPrefix("http://127.0.0.1:"))
    #expect(authorization.host == "accounts.google.com")
    #expect(item("code_challenge_method") == "S256")
    #expect(item("access_type") == "offline")
    #expect(item("scope") == (calendar + (includeTasks ? [tasks] : [])).joined(separator: " "))
    #expect(item("include_granted_scopes") == nil)
    #expect(item("client_secret") == nil)
    #expect(item("code_verifier") == nil)
    #expect(state.count == 43)
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    func callback(_ value: String) async throws -> Int? {
      let url = try #require(URL(string: redirect + "?code=4%2Fone&state=" + value))
      let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: 3))
      #expect(!String(decoding: data, as: UTF8.self).contains(value))
      return (response as? HTTPURLResponse)?.statusCode
    }
    #expect(try await callback("forged") == 400)
    #expect(try await callback(state) == 200)
    let identity = try await task.value
    #expect(identity.subject == "one")
    #expect(identity.tasksGranted == (includeTasks && googleGrantedTasks))
    #expect(try store.read("one") == "new")
    let requests = await wire.requests
    try #require(requests.count == 3)
    #expect(requests[0].url?.absoluteString == "https://oauth2.googleapis.com/token")
    let body = String(decoding: requests[0].httpBody ?? Data(), as: UTF8.self)
    let fields = URLComponents(string: "?" + body)?.queryItems ?? []
    #expect(fields.contains(URLQueryItem(name: "client_secret", value: "a+b&c")))
    #expect(fields.contains(URLQueryItem(name: "code", value: "4/one")))
    #expect(fields.contains(URLQueryItem(name: "redirect_uri", value: redirect)))
    let verifier = try #require(fields.first { $0.name == "code_verifier" }?.value)
    let hash = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
      .replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
    #expect(item("code_challenge") == hash)
    #expect(verifier.count == 43 && verifier != state)
    #expect(requests[1].value(forHTTPHeaderField: "Authorization") == nil)
    #expect(requests[2].value(forHTTPHeaderField: "Authorization") == "Bearer access")
  }
}

private struct LockOnDelete: CredentialStore {
  func read(_ subject: String) throws -> String? { "expired" }
  func delete(_ subject: String) throws { throw AuthError.keychainLocked }
  func deleteAll() throws { throw AuthError.keychainLocked }
  func save(_ value: String, for subject: String) throws { throw AuthError.keychainLocked }
}

extension AuthTests {
  @Test func invalidGrantBeatsLateKeychainLock() async {
    let auth = GoogleAuth(provider: Provider(), store: LockOnDelete())
    await #expect(throws: AuthError.cleanupRequired) { try await auth.token(subject: "one") }
    #expect(AuthError.cleanupRequired.requiresReconnect)
  }
}
