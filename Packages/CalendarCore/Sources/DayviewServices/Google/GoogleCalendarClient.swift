import Foundation

public enum GoogleAPIError: Error, Sendable, Equatable {
  case unauthorized, forbidden, disabled, restricted, missingScope
  case quota(Date)
  case transient(Date)
  case offline, badPayload, rejected
}

/// One account per client. Methods return only complete generations. The coordinator owns
/// cross-request concurrency limits, cooldowns and the decision to replace a saved window.
public struct GoogleCalendarClient: Sendable {
  public typealias Token = @Sendable (_ forceRefresh: Bool) async throws -> String
  typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
  private let token: Token
  private let transport: Transport
  private let now: @Sendable () -> Date
  private let sleep: @Sendable (TimeInterval) async throws -> Void
  private let jitter: @Sendable () -> TimeInterval

  public init(token: @escaping Token) {
    self.init(token: token, transport: GoogleSession.send)
  }

  init(
    token: @escaping Token, transport: @escaping Transport,
    now: @escaping @Sendable () -> Date = Date.init,
    sleep: @escaping @Sendable (TimeInterval) async throws -> Void = {
      try await Task.sleep(for: .seconds($0))
    },
    jitter: @escaping @Sendable () -> TimeInterval = { .random(in: 0...1) }
  ) {
    self.token = token
    self.transport = transport
    self.now = now
    self.sleep = sleep
    self.jitter = jitter
  }

  public func list() async throws -> [GoogleCalendar] {
    let fields =
      "nextPageToken,items(id,summary,summaryOverride,accessRole,primary,timeZone,colorId,backgroundColor,deleted)"
    let entries: [ListEntry] = try await pages(
      path: "users/me/calendarList",
      query: [
        URLQueryItem(name: "fields", value: fields),
        URLQueryItem(name: "showHidden", value: "true"),
      ], id: \.id)
    return try entries.compactMap { try $0.calendar() }
  }

  public func colors() async throws -> GooglePalette {
    let response: PaletteResponse = try await request(
      path: "colors",
      query: [
        URLQueryItem(name: "fields", value: "calendar,event")
      ])
    return response.palette
  }

  public func events(calendarID: String, from: Date, to: Date, timeZone: TimeZone) async throws
    -> [GoogleEvent]
  {
    guard from < to else { throw GoogleAPIError.rejected }
    let segment = try Self.pathSegment(calendarID)

    let format = ISO8601DateFormatter()
    format.timeZone = timeZone
    let fields =
      "nextPageToken,items(id,etag,status,summary,start,end,originalStartTime,recurringEventId,"
      + "eventType,visibility,colorId,htmlLink,conferenceData(entryPoints(entryPointType,uri)),"
      + "hangoutLink,location,attendees(self,responseStatus))"
    let entries: [EventEntry] = try await pages(
      path: "calendars/\(segment)/events",
      query: [
        URLQueryItem(name: "fields", value: fields),
        URLQueryItem(name: "singleEvents", value: "true"),
        URLQueryItem(name: "orderBy", value: "startTime"),
        URLQueryItem(name: "showDeleted", value: "false"),
        URLQueryItem(name: "timeMin", value: format.string(from: from)),
        URLQueryItem(name: "timeMax", value: format.string(from: to)),
        URLQueryItem(name: "timeZone", value: timeZone.identifier),
      ], id: \.id)
    return try entries.compactMap { try $0.event() }
  }

  static func pathSegment(_ id: String) throws -> String {
    let unreserved = CharacterSet(
      charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
    guard !id.isEmpty, id != ".", id != "..",
      let segment = id.addingPercentEncoding(withAllowedCharacters: unreserved)
    else { throw GoogleAPIError.rejected }
    return segment
  }

  enum Collection {
    case calendar, taskLists, tasks
  }

  struct UnsupportedTaskField: Error {}

  private struct Page<Item: Decodable>: Decodable {
    let kind: String?
    let items: [Item]?
    let nextPageToken: String?
  }

  func pages<Item: Decodable>(
    collection: Collection = .calendar, path: String, query: [URLQueryItem],
    id: KeyPath<Item, String>
  ) async throws -> [Item] {
    var entries = [String: Item]()
    var order = [String]()
    var seen = Set<String>()
    var next: String?
    repeat {
      var parameters = query
      if let next { parameters.append(URLQueryItem(name: "pageToken", value: next)) }
      let page: Page<Item> = try await request(
        collection: collection, path: path, query: parameters)
      // Tasks may omit an empty array. Require the expected collection kind before clearing a
      // window from a response with neither items nor a continuation token.
      let emptyTasks =
        (collection == .tasks && page.kind == "tasks#tasks")
        || (collection == .taskLists && page.kind == "tasks#taskLists")
      guard page.items != nil || page.nextPageToken != nil || emptyTasks else {
        throw GoogleAPIError.badPayload
      }
      for entry in page.items ?? [] {
        let key = entry[keyPath: id]
        if entries.updateValue(entry, forKey: key) == nil { order.append(key) }
      }
      next = page.nextPageToken
      if let next, next.isEmpty || !seen.insert(next).inserted { throw GoogleAPIError.badPayload }
    } while next != nil
    return order.compactMap { entries[$0] }
  }

  private func request<Result: Decodable>(
    collection: Collection = .calendar, path: String, query: [URLQueryItem]
  ) async throws
    -> Result
  {
    var endpoint = URLComponents()
    endpoint.scheme = "https"
    switch collection {
    case .calendar:
      endpoint.host = "www.googleapis.com"
      endpoint.percentEncodedPath = "/calendar/v3/" + path
    case .taskLists, .tasks:
      endpoint.host = "tasks.googleapis.com"
      endpoint.percentEncodedPath = "/tasks/v1/" + path
    }
    endpoint.queryItems = query
    // Unescaped '+' is interpreted as a space by form decoders, corrupting offsets and page tokens.
    endpoint.percentEncodedQuery = endpoint.percentEncodedQuery?.replacingOccurrences(
      of: "+", with: "%2B")
    guard let url = endpoint.url else { throw GoogleAPIError.rejected }

    var refreshed = false
    var force = false
    var retries = 0
    while true {
      try Task.checkCancellation()
      var request = URLRequest(url: url)
      let bearer = try await token(force)
      force = false
      try Task.checkCancellation()
      request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization")
      let quota: Bool
      let retryAfter: TimeInterval
      do {
        let (data, response) = try await transport(request)
        try Task.checkCancellation()
        switch response.statusCode {
        case 200:
          guard let decoded = try? JSONDecoder().decode(Result.self, from: data) else {
            throw GoogleAPIError.badPayload
          }
          return decoded
        case 400
        where collection == .tasks
          && query.contains(where: {
            $0.name == "fields" && $0.value?.contains("deadline(") == true
          }):
          throw UnsupportedTaskField()
        case 401 where !refreshed:
          refreshed = true
          force = true
          continue
        case 401: throw GoogleAPIError.unauthorized
        case 404: throw GoogleAPIError.forbidden
        case 403:
          try APIProblem.check(data)
          quota = true
        case 429: quota = true
        case 408, 500...599: quota = false
        default: throw GoogleAPIError.rejected
        }
        retryAfter = Self.delay(response.value(forHTTPHeaderField: "Retry-After"), now: now())
      } catch is CancellationError {
        throw CancellationError()
      } catch let failure as UnsupportedTaskField {
        throw failure
      } catch let failure as GoogleAPIError {
        throw failure
      } catch {
        switch (error as? URLError)?.code {
        case .cancelled: throw CancellationError()
        case .notConnectedToInternet, .dataNotAllowed: throw GoogleAPIError.offline
        default:
          quota = false
          retryAfter = 0
        }
      }
      let wait = max(retryAfter, Double(1 << retries) + jitter())
      // A long server cooldown belongs to the scheduler, not a suspended request slot.
      guard retries < 3, wait <= 15 else {
        let next = now().addingTimeInterval(wait)
        throw quota ? GoogleAPIError.quota(next) : GoogleAPIError.transient(next)
      }
      retries += 1
      try await sleep(wait)
    }
  }

  static func delay(_ header: String?, now: Date) -> TimeInterval {
    guard let header else { return 0 }
    if let seconds = UInt32(header) { return TimeInterval(seconds) }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = .gmt
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
    return max(0, formatter.date(from: header)?.timeIntervalSince(now) ?? 0)
  }
}

private struct APIProblem: Decodable {
  struct Body: Decodable {
    struct Reason: Decodable { let reason: String? }
    let errors, details: [Reason]?
  }
  let error: Body

  /// A 403 alone is never a reason to retry.
  static func check(_ data: Data) throws {
    let body = try? JSONDecoder().decode(APIProblem.self, from: data).error
    let reasons = Set(((body?.errors ?? []) + (body?.details ?? [])).compactMap(\.reason))
    if !reasons.isDisjoint(with: ["accessNotConfigured", "SERVICE_DISABLED"]) {
      throw GoogleAPIError.disabled
    }
    if !reasons.isDisjoint(with: [
      "domainPolicy", "admin_policy_enforced", "ORG_RESTRICTION_VIOLATION",
    ]) {
      throw GoogleAPIError.restricted
    }
    if !reasons.isDisjoint(with: ["insufficientPermissions", "ACCESS_TOKEN_SCOPE_INSUFFICIENT"]) {
      throw GoogleAPIError.missingScope
    }
    if reasons.isDisjoint(with: [
      "rateLimitExceeded", "userRateLimitExceeded", "quotaExceeded",
      "dailyLimitExceeded", "RATE_LIMIT_EXCEEDED", "QUOTA_EXCEEDED",
    ]) {
      throw GoogleAPIError.forbidden
    }
  }
}

private final class GoogleSession: NSObject, URLSessionTaskDelegate {
  static let session: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.urlCredentialStorage = nil
    config.httpCookieStorage = nil
    config.timeoutIntervalForRequest = 15
    config.timeoutIntervalForResource = 30
    return URLSession(configuration: config, delegate: GoogleSession(), delegateQueue: nil)
  }()

  static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw GoogleAPIError.badPayload }
    return (data, http)
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}
