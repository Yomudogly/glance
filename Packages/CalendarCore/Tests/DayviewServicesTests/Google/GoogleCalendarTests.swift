import Foundation
import Testing

@testable import DayviewServices

private let epoch = Date(timeIntervalSince1970: 0)

private struct Reply {
  let status: Int
  let body: String
  let retry: String?

  init(_ status: Int = 200, _ body: String = "{}", retry: String? = nil) {
    self.status = status
    self.body = body
    self.retry = retry
  }
}

private actor Script {
  var requests = [URLRequest]()
  var refreshes = [Bool]()
  var delays = [TimeInterval]()
  var replies: [Reply]

  init(_ replies: Reply...) { self.replies = replies }

  func send(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
    requests.append(request)
    guard !replies.isEmpty else { throw GoogleAPIError.rejected }
    let reply = replies.removeFirst()
    let headers = reply.retry.map { ["Retry-After": $0] }
    let response = HTTPURLResponse(
      url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: headers)!
    return (Data(reply.body.utf8), response)
  }

  func token(_ force: Bool) -> String {
    refreshes.append(force)
    return force ? "renewed" : "current"
  }

  func pause(_ delay: TimeInterval) { delays.append(delay) }

  nonisolated var client: GoogleCalendarClient {
    GoogleCalendarClient(
      token: { await self.token($0) }, transport: { try await self.send($0) },
      now: { epoch }, sleep: { await self.pause($0) }, jitter: { 0 })
  }

  nonisolated func events(_ id: String = "calendar") async throws -> [GoogleEvent] {
    try await client.events(
      calendarID: id, from: epoch, to: epoch.addingTimeInterval(3600),
      timeZone: TimeZone(identifier: "Asia/Bangkok")!)
  }
}

struct GoogleCalendarTests {
  @Test func transportFailuresAreSanitizedAndBounded() async {
    let script = Script()
    func client(_ error: URLError.Code) -> GoogleCalendarClient {
      GoogleCalendarClient(
        token: { await script.token($0) }, transport: { _ in throw URLError(error) },
        now: { epoch }, sleep: { await script.pause($0) }, jitter: { 0 })
    }
    await #expect(throws: GoogleAPIError.offline) {
      try await client(.notConnectedToInternet).list()
    }
    await #expect(throws: CancellationError.self) { try await client(.cancelled).list() }
    #expect(await script.delays.isEmpty)
    await #expect(throws: GoogleAPIError.transient(epoch.addingTimeInterval(8))) {
      try await client(.timedOut).list()
    }
    #expect(await script.delays == [1, 2, 4])
  }

  @Test func calendarListingIncludesHiddenAndSkipsDeleted() async throws {
    let script = Script(
      Reply(
        200,
        #"{"items":[{"id":"a","summary":"A","summaryOverride":"Preferred","accessRole":"reader"}],"nextPageToken":"1"}"#
      ),
      Reply(200, #"{"items":[],"nextPageToken":"2"}"#),
      Reply(
        200,
        #"{"items":[{"id":"b","accessRole":"freeBusyReader","summary":"B"},{"id":"c","deleted":true}]}"#
      ))
    let calendars = try await script.client.list()
    #expect(calendars.map(\.label) == ["Preferred", "B"])
    #expect(calendars.map(\.readable) == [true, false])
    #expect(await script.requests.count == 3)
    #expect(await script.requests.first?.url?.absoluteString.contains("showHidden=true") == true)
  }

  @Test func pagesPreserveMovedOccurrenceAndDiscardAttendees() async throws {
    let moved = #"""
      {
        "id":"series_1","recurringEventId":"series","unknown":true,"summary":"Revised",
        "originalStartTime":{"dateTime":"1970-01-02T10:00:00Z"},
        "start":{"dateTime":"1970-01-01T07:01:00+07:00"},"end":{"dateTime":"1970-01-01T07:45:00+07:00"},
        "htmlLink":"https://www.google.com/calendar/event?eid=one%2Btwo&foo=bar",
        "attendees":[{"responseStatus":"declined","email":"hidden@example.invalid"},{"self":true,"responseStatus":"accepted"}],
        "conferenceData":{"entryPoints":[{"entryPointType":"phone","uri":"tel:123"},{"entryPointType":"video","uri":"https://meet.google.com/abc-defg-hij"}]},
        "hangoutLink":"https://meet.google.com/abc-defg-xyz","location":"https://zoom.us/j/123456789"
      }
      """#
    let script = Script(
      Reply(200, #"{"items":[\#(moved)],"nextPageToken":"a+b&c"}"#),
      Reply(200, #"{"nextPageToken":"next"}"#),
      Reply(
        200,
        #"{"items":[{"id":"series_2","status":"cancelled"},{"id":"w","eventType":"workingLocation"},\#(moved)]}"#
      ))
    let events = try await script.events("a+b/@?&%#")
    #expect(events.count == 1)
    let event = try #require(events.first)
    #expect(event.id == "series_1")
    #expect(event.recurringEventID == "series")
    #expect(event.originalStart == .timed(epoch.addingTimeInterval(122400), zone: nil))
    #expect(event.start == .timed(epoch.addingTimeInterval(60), zone: nil))
    #expect(
      event.eventURL?.absoluteString
        == "https://www.google.com/calendar/event?eid=one%2Btwo&foo=bar")
    #expect(event.meetingURL?.absoluteString == "https://meet.google.com/abc-defg-hij")
    #expect(event.response == "accepted")
    #expect(event.location == nil)
    let saved = String(decoding: try JSONEncoder().encode(event), as: UTF8.self)
    #expect(!saved.contains("hidden@example") && !saved.contains("declined"))
    let requests = await script.requests
    let url = try #require(requests.first?.url?.absoluteString)
    #expect(
      url.hasPrefix(
        "https://www.googleapis.com/calendar/v3/calendars/a%2Bb%2F%40%3F%26%25%23/events?"))
    for key in [
      "singleEvents=true", "orderBy=startTime", "showDeleted=false", "timeZone=Asia/Bangkok",
      "timeMin=1970-01-01T07:00:00%2B07:00", "timeMax=1970-01-01T08:00:00%2B07:00",
    ] {
      #expect(url.contains(key))
    }
    #expect(!url.contains("description") && !url.contains("attachments"))
    #expect(requests.count == 3)
    #expect(requests.dropFirst().first?.url?.absoluteString.contains("pageToken=a%2Bb%26c") == true)
  }

  @Test func finalPageFailureNeverReturnsPartialRecords() async throws {
    let first = Reply(
      200,
      #"{"items":[{"id":"a","start":{"date":"2026-05-08"},"end":{"date":"2026-05-10"}}],"nextPageToken":"same"}"#
    )
    await #expect(throws: GoogleAPIError.forbidden) { try await Script(first, Reply(404)).events() }
    await #expect(throws: GoogleAPIError.badPayload) { try await Script(first, first).events() }
    await #expect(throws: GoogleAPIError.badPayload) { try await Script(first, Reply()).events() }
    let complete = try await Script(first, Reply(200, #"{"items":[]}"#)).events()
    #expect(complete.first?.start == .day("2026-05-08"))
    #expect(complete.first?.end == .day("2026-05-10"))
    #expect(complete.first?.response == nil)
    let cleared = try await Script(Reply(200, #"{"items":[]}"#)).events()
    #expect(cleared.isEmpty)
  }

  @Test func malformedIntervalsInvalidateBatch() async {
    for dates in [
      #""start":{"date":"2026-02-29"},"end":{"date":"2026-03-01"}"#,
      #""start":{"date":"2026-07-03"},"end":{"date":"2026-07-03"}"#,
      #""start":{"date":"2026-07-03"},"end":{"dateTime":"2026-07-04T10:00:00Z"}"#,
      #""start":{"dateTime":"2026-07-03T12:00:00Z"},"end":{"dateTime":"2026-07-03T10:00:00Z"}"#,
    ] {
      let script = Script(Reply(200, #"{"items":[{"id":"a",\#(dates)}]}"#))
      await #expect(throws: GoogleAPIError.badPayload) { try await script.events() }
    }
  }

  @Test func daylightSavingsOffsets() throws {
    let zone = "America/New_York"
    func instant(_ stamp: String, in id: String? = nil) throws -> Date {
      guard
        case .timed(let value, _) = try EventTime(date: nil, dateTime: stamp, timeZone: id).value()
      else { throw GoogleAPIError.badPayload }
      return value
    }
    let before = try instant("2026-03-08T01:30:00", in: zone)
    let after = try instant("2026-03-08T03:30:00.250", in: zone)
    #expect(after.timeIntervalSince(before) == 3600.25)
    let first = try instant("2026-11-01T01:30:00-04:00", in: zone)
    let second = try instant("2026-11-01T01:30:00-05:00", in: zone)
    #expect(second.timeIntervalSince(first) == 3600)
    #expect(throws: GoogleAPIError.badPayload) { try instant("2026-03-08T02:30:00", in: zone) }
    #expect(throws: GoogleAPIError.badPayload) { try instant("2026-11-01T01:30:00", in: zone) }
    #expect(throws: GoogleAPIError.badPayload) { try instant("2026-07-04T01:30:00") }
    #expect(throws: GoogleAPIError.badPayload) { try instant("2026-07-04T01:30:00", in: "invalid") }
  }

  @Test func refreshOnceAndReplay() async throws {
    let script = Script(Reply(401), Reply(200, #"{"items":[]}"#))
    _ = try await script.client.list()
    #expect(await script.refreshes == [false, true])
    #expect(
      await script.requests.map { $0.value(forHTTPHeaderField: "Authorization") } == [
        "Bearer current", "Bearer renewed",
      ])
    let denied = Script(Reply(401), Reply(401))
    await #expect(throws: GoogleAPIError.unauthorized) { try await denied.events() }
    #expect(await denied.refreshes == [false, true])
  }

  @Test func boundedBackoffAndServerCooldown() async throws {
    let rate = Reply(403, #"{"error":{"errors":[{"reason":"rateLimitExceeded"}]}}"#, retry: "3")
    let script = Script(rate, Reply(500), Reply(408), Reply(429))
    await #expect(throws: GoogleAPIError.quota(epoch.addingTimeInterval(8))) {
      try await script.events()
    }
    #expect(await script.delays == [3, 2, 4])
    let cooldown = Script(Reply(503, retry: "Thu, 01 Jan 1970 00:01:00 GMT"))
    await #expect(throws: GoogleAPIError.transient(epoch.addingTimeInterval(60))) {
      try await cooldown.client.list()
    }
    #expect(await cooldown.delays.isEmpty)
    let recovered = Script(Reply(503), Reply(200, #"{"items":[]}"#))
    let result = try await recovered.events()
    #expect(result.isEmpty)
  }

  @Test func permissionErrorsAreNeverRetried() async {
    let failures: [(String, GoogleAPIError)] = [
      ("accessNotConfigured", .disabled), ("domainPolicy", .restricted),
      ("insufficientPermissions", .missingScope),
      ("forbidden", .forbidden), ("other", .forbidden),
    ]
    for (reason, expected) in failures {
      let script = Script(Reply(403, #"{"error":{"errors":[{"reason":"\#(reason)"}]}}"#))
      await #expect(throws: expected) { try await script.events() }
      #expect(await script.delays.isEmpty)
    }
    await #expect(throws: GoogleAPIError.rejected) { try await Script(Reply(302)).events() }
  }

  @Test func colorsInPriorityOrder() async throws {
    let script = Script(
      Reply(
        200,
        ##"{"event":{"1":{"background":"#123456"}},"calendar":{"2":{"background":"#999999"}}}"##))
    let palette = try await script.client.colors()
    var calendar = GoogleCalendar(
      id: "a", label: "Calendar", role: "owner", backgroundColor: "#4488EE", colorID: "2")
    let event = GoogleEvent(
      id: "b", start: .day("2026-01-01"), end: .day("2026-01-02"), colorID: "1")
    #expect(palette.color(for: event, calendar: calendar) == "#123456")
    #expect(palette.color(for: nil, calendar: calendar) == "#4488EE")
    calendar.backgroundColor = "invalid"
    #expect(palette.color(for: nil, calendar: calendar) == "#999999")
    #expect(GooglePalette().color(for: nil, calendar: calendar) == "#007AFF")
  }
}
