import Foundation
import Testing

@testable import DayviewServices

private actor TaskReplies {
  private var responses: [(Int, String)]
  private(set) var requests: [URLRequest] = []

  init(_ responses: (Int, String)...) { self.responses = responses }

  func send(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
    requests.append(request)
    guard !responses.isEmpty else { throw GoogleAPIError.rejected }
    let (code, json) = responses.removeFirst()
    return (
      Data(json.utf8),
      HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!
    )
  }

  nonisolated var client: GoogleCalendarClient {
    GoogleCalendarClient(
      token: { $0 ? "renewed" : "fixture" }, transport: { try await self.send($0) },
      sleep: { _ in }, jitter: { 0 })
  }
}

struct GoogleTasksTests {
  let start = Date(timeIntervalSince1970: 0)
  let end = Date(timeIntervalSince1970: 86400)

  @Test func listPaginationAndRefreshAreReadOnly() async throws {
    let script = TaskReplies(
      (401, "{}"),
      (200, #"{"items":[{"id":"a","title":"First"}],"nextPageToken":"a+b&c"}"#),
      (200, #"{"nextPageToken":"last"}"#),
      (200, #"{"items":[{"id":"a","title":"Updated"},{"id":"b","title":"passcode 1234"}]}"#))
    let lists = try await script.client.taskLists()
    #expect(
      lists == [GoogleTaskList(id: "a", title: "Updated"), GoogleTaskList(id: "b", title: "Tasks")])
    let requests = await script.requests
    try #require(requests.count == 4)
    #expect(requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
    #expect(requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer renewed")
    for request in requests {
      #expect(request.httpMethod == "GET")
      #expect(request.httpBody == nil)
      #expect(
        request.url?.absoluteString.hasPrefix(
          "https://tasks.googleapis.com/tasks/v1/users/@me/lists?") == true)
    }
    #expect(requests[2].url?.absoluteString.contains("pageToken=a%2Bb%26c") == true)
  }

  @Test func taskPagesFilterStateLimitFieldsAndKeepOnlySafeTitles() async throws {
    let script = TaskReplies(
      (
        200,
        #"""
        {"items":[
          {"id":"a","title":"Initial","due":"1970-01-01T00:00:00.000Z","status":"needsAction"},
          {"id":"b","title":"no day","status":"needsAction"},
          {"id":"c","due":"1970-01-01T00:00:00Z","status":"completed"},
          {"id":"d","due":"1970-01-01T00:00:00Z","hidden":true,"status":"needsAction"},
          {"id":"e","due":"1970-01-01T00:00:00Z","deleted":true,"status":"needsAction"}
        ],"nextPageToken":"p"}
        """#
      ),
      (200, #"{"items":[],"nextPageToken":"q"}"#),
      (
        200,
        #"""
        {"items":[
          {"id":"a","title":"  New   title ","notes":"sensitive","due":"1970-01-01T00:00:00.000Z","status":"needsAction"},
          {"id":"f","title":"https://example.invalid","due":"1970-01-01T00:00:00Z","status":"needsAction"}
        ]}
        """#
      ))
    let tasks = try await script.client.tasks(
      listID: "a/b?#%+", from: start, to: end, timeZone: .gmt)
    #expect(
      tasks == [
        GoogleTask(id: "a", title: "New title", day: "1970-01-01"),
        GoogleTask(id: "f", title: nil, day: "1970-01-01"),
      ])
    let requests = await script.requests
    try #require(requests.count == 3)
    for request in requests {
      let url = try #require(request.url)
      #expect(request.httpMethod == "GET")
      #expect(
        url.absoluteString.hasPrefix(
          "https://tasks.googleapis.com/tasks/v1/lists/a%2Fb%3F%23%25%2B/tasks?"))
      let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
      let parameters = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
      #expect(
        parameters["fields"]
          == "kind,nextPageToken,items(id,title,status,due,deleted,hidden,deadline(date(year,month,day)))"
      )
      #expect(parameters["maxResults"] == "100")
      #expect(parameters["showAssigned"] == "true")
      for key in ["showCompleted", "showDeleted", "showHidden"] {
        #expect(parameters[key] == "false")
      }
    }
  }

  @Test(arguments: ["America/New_York", "Pacific/Kiritimati", "Pacific/Pago_Pago"])
  func civilDayIncludesLocalDstAndOffsets(_ zone: String) async throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: zone))
    let from = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8)))
    let to = try #require(calendar.date(byAdding: .day, value: 1, to: from))
    let script = TaskReplies(
      (
        200,
        #"""
        {"items":[
          {"id":"first","status":"needsAction","due":"2026-03-07T00:00:00.000Z"},
          {"id":"second","status":"needsAction","due":"2026-03-08T00:00:00.000Z"},
          {"id":"third","status":"needsAction","due":"2026-03-09T00:00:00.000Z"}
        ]}
        """#
      ))
    let tasks = try await script.client.tasks(
      listID: "x", from: from, to: to, timeZone: calendar.timeZone)
    #expect(tasks == [GoogleTask(id: "second", title: nil, day: "2026-03-08")])
    let url = try #require(await script.requests.first?.url)
    let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    #expect(!query.contains { $0.name == "dueMin" || $0.name == "dueMax" })
  }

  @Test func fullDeadlinesAreFallbackOnlyAndNeverGuessMissingComponents() async throws {
    let script = TaskReplies(
      (
        200,
        #"""
        {"items":[
          {"id":"a","status":"needsAction","deadline":{"date":{"year":1970,"month":1,"day":1}}},
          {"id":"b","status":"needsAction","due":"1970-01-02T00:00:00Z","deadline":{"date":{"year":1970,"month":1,"day":1}}},
          {"id":"c","status":"needsAction","deadline":{"date":{"month":1,"day":1}}},
          {"id":"d","status":"needsAction","deadline":{"date":{"year":1970,"month":1,"day":0}}},
          {"id":"e","status":"needsAction","due":"1970-01-01T00:00:00Z","deadline":{"date":{"year":1970,"month":2,"day":1}}}
        ]}
        """#
      ))
    let tasks = try await script.client.tasks(listID: "a", from: start, to: end, timeZone: .gmt)
    #expect(tasks.map(\.id) == ["a", "e"])
    #expect(tasks.allSatisfy { $0.day == "1970-01-01" })

    let invalid = TaskReplies(
      (
        200,
        #"{"items":[{"id":"a","status":"needsAction","deadline":{"date":{"year":2026,"month":2,"day":29}}}]}"#
      ))
    await #expect(throws: GoogleAPIError.badPayload) {
      try await invalid.client.tasks(listID: "a", from: start, to: end, timeZone: .gmt)
    }
  }

  @Test func oldEndpointRetriesExactlyOnceWithoutDeadline() async throws {
    let script = TaskReplies(
      (400, #"{"error":{"message":"Invalid field selection deadline"}}"#),
      (200, #"{"items":[{"id":"a","status":"needsAction","due":"1970-01-01T00:00:00Z"}]}"#))
    let tasks = try await script.client.tasks(listID: "a", from: start, to: end, timeZone: .gmt)
    #expect(tasks.map(\.id) == ["a"])
    let requests = await script.requests
    #expect(requests.map { $0.url?.absoluteString.contains("deadline") } == [true, false])

    let failed = TaskReplies((400, "{}"), (400, "{}"))
    await #expect(throws: GoogleAPIError.rejected) {
      try await failed.client.tasks(listID: "a", from: start, to: end)
    }
    #expect(await failed.requests.count == 2)
  }

  @Test func invalidIDsAndInvertedWindowsRejectBeforeAuthorization() async throws {
    let script = TaskReplies()
    for id in ["", ".", ".."] {
      await #expect(throws: GoogleAPIError.rejected) {
        try await script.client.tasks(listID: id, from: start, to: end)
      }
    }
    await #expect(throws: GoogleAPIError.rejected) {
      try await script.client.tasks(listID: "x", from: end, to: start)
    }
    #expect(await script.requests.isEmpty)
  }

  @Test func emptyCollectionKindsAndIncompleteBatches() async throws {
    let script = TaskReplies(
      (200, #"{"kind":"tasks#taskLists"}"#), (200, #"{"kind":"tasks#tasks"}"#))
    #expect(try await script.client.taskLists().isEmpty)
    #expect(try await script.client.tasks(listID: "x", from: start, to: end).isEmpty)
    let first =
      #"{"items":[{"id":"a","status":"needsAction","due":"1970-01-01T00:00:00Z"}],"nextPageToken":"tail"}"#
    for malformed in [
      first, "{}", #"{"kind":"tasks#taskLists"}"#,
      #"{"items":[{"id":"b","status":"needsAction","due":"2026-02-29T00:00:00Z"}]}"#,
    ] {
      let partial = TaskReplies((200, first), (200, malformed))
      await #expect(throws: GoogleAPIError.badPayload) {
        try await partial.client.tasks(listID: "x", from: start, to: end, timeZone: .gmt)
      }
    }
    let failed = TaskReplies((200, first), (404, "{}"))
    await #expect(throws: GoogleAPIError.forbidden) {
      try await failed.client.tasks(listID: "x", from: start, to: end)
    }
  }
}
