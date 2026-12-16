import Foundation

public struct GoogleTaskList: Codable, Sendable, Equatable {
  public let id: String
  public let title: String

  public init(id: String, title: String) {
    self.id = id
    self.title = title
  }
}

public struct GoogleTask: Codable, Sendable, Equatable {
  public let id: String
  public let title: String?
  /// The scheduled civil day, or the deadline if the task has no scheduled day.
  public let day: String

  public init(id: String, title: String?, day: String) {
    self.id = id
    self.title = title
    self.day = day
  }
}

private struct TaskListEntry: Decodable {
  let id: String
  let title: String?
}

private struct TaskEntry: Decodable {
  struct Deadline: Decodable {
    struct CivilDate: Decodable {
      let year, month, day: Int?

      func fullDay() throws -> String? {
        // Google also supports partial dates. Never guess the missing components.
        guard let year, let month, let day, year != 0, month != 0, day != 0 else { return nil }
        guard (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day) else {
          throw GoogleAPIError.badPayload
        }
        let value = String(format: "%04d-%02d-%02d", year, month, day)
        _ = try EventTime(date: value, dateTime: nil, timeZone: nil).value()
        return value
      }
    }
    let date: CivilDate?
  }

  let id: String
  let title, status, due: String?
  let deleted, hidden: Bool?
  let deadline: Deadline?

  func task(in days: Range<String>) throws -> GoogleTask? {
    guard deleted != true, hidden != true, status != "completed" else { return nil }
    let day: String
    if let due {
      // Validate the full RFC 3339 value, then retain its literal day. Converting midnight UTC
      // to local time would move a task to yesterday in the Americas.
      _ = try EventTime(date: nil, dateTime: due, timeZone: nil).value()
      day = String(due.prefix(10))
    } else {
      guard let fallback = try deadline?.date?.fullDay() else { return nil }
      day = fallback
    }
    guard !id.isEmpty, status == "needsAction" else { throw GoogleAPIError.badPayload }
    guard days.contains(day) else { return nil }
    return GoogleTask(id: id, title: GoogleLinks.summary(title), day: day)
  }
}

extension GoogleCalendarClient {
  public func taskLists() async throws -> [GoogleTaskList] {
    let lists: [TaskListEntry] = try await pages(
      collection: .taskLists, path: "users/@me/lists",
      query: [URLQueryItem(name: "fields", value: "kind,nextPageToken,items(id,title)")],
      id: \.id)
    return try lists.map { list in
      _ = try Self.pathSegment(list.id)
      return GoogleTaskList(id: list.id, title: GoogleLinks.summary(list.title) ?? "Tasks")
    }
  }

  public func tasks(
    listID: String, from: Date, to: Date, timeZone: TimeZone = .current
  ) async throws -> [GoogleTask] {
    let segment = try Self.pathSegment(listID)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    guard from > .distantPast, to < .distantFuture, from < to,
      let endDay = calendar.dateInterval(of: .day, for: to)
    else { throw GoogleAPIError.rejected }
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.calendar = calendar
    format.timeZone = timeZone
    format.dateFormat = "yyyy-MM-dd"
    let start = calendar.startOfDay(for: from)
    let end = to == endDay.start ? to : endDay.end
    let days = format.string(from: start)..<format.string(from: end)

    // dueMin/dueMax exclude deadline-only tasks. Filter by civil date locally instead.
    func fetch(deadlines: Bool) async throws -> [TaskEntry] {
      let extra = deadlines ? ",deadline(date(year,month,day))" : ""
      return try await pages(
        collection: .tasks, path: "lists/\(segment)/tasks",
        query: [
          URLQueryItem(
            name: "fields",
            value: "kind,nextPageToken,items(id,title,status,due,deleted,hidden\(extra))"),
          URLQueryItem(name: "maxResults", value: "100"),
          URLQueryItem(name: "showAssigned", value: "true"),
          URLQueryItem(name: "showCompleted", value: "false"),
          URLQueryItem(name: "showDeleted", value: "false"),
          URLQueryItem(name: "showHidden", value: "false"),
        ], id: \.id)
    }
    let entries: [TaskEntry]
    do {
      entries = try await fetch(deadlines: true)
    } catch is UnsupportedTaskField {
      // Restart pagination once for older Tasks deployments without deadline.date support.
      entries = try await fetch(deadlines: false)
    }
    return try entries.compactMap { try $0.task(in: days) }
  }
}
