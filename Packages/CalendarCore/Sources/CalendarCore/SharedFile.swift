import Foundation

public enum SharedFile {
  // WidgetKit uses this stable identifier to keep widgets placed before the Glance rename.
  public static let kind = "Dayview"

  public static func url() throws -> URL {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "DayviewGroup") as? String,
      !group.hasPrefix("."), !group.isEmpty,
      let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    else { throw CocoaError(.fileNoSuchFile) }
    return root.appendingPathComponent("schedule.json")
  }
}

extension SharedFile {
  public static let limit = 8 * 1024 * 1024

  public static func read(from file: URL? = nil) -> Snapshot? {
    do {
      let handle = try FileHandle(forReadingFrom: file ?? url())
      defer { try? handle.close() }
      guard let data = try handle.read(upToCount: limit + 1), data.count <= limit else {
        return nil
      }
      let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
      return snapshot.validate() ? snapshot : nil
    } catch { return nil }
  }
}
