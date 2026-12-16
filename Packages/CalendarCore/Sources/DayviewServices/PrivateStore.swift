import CalendarCore
import Foundation

struct PrivateStore: Sendable {
  private let file: URL
  private let shared: @Sendable () throws -> URL
  private let privateLimit: Int
  private var interrupted: URL {
    file.deletingLastPathComponent().appending(path: "Interrupted.json")
  }

  init(
    root: URL = URL.applicationSupportDirectory, privateLimit: Int = 64 * 1024 * 1024,
    shared: @escaping @Sendable () throws -> URL = SharedFile.url
  ) {
    self.file = root.appending(path: "Dayview/Library.json")
    self.shared = shared
    self.privateLimit = privateLimit
  }

  func read() throws -> Library {
    do {
      let recovery = FileManager.default.fileExists(atPath: interrupted.path)
      let handle = try FileHandle(forReadingFrom: recovery ? interrupted : file)
      defer { try? handle.close() }
      guard let data = try handle.read(upToCount: privateLimit + 1), data.count <= privateLimit
      else { throw CocoaError(.fileReadCorruptFile) }
      var library = try JSONDecoder().decode(Library.self, from: data)
      guard library.schema == 1, Set(library.accounts.map(\.id)).count == library.accounts.count,
        Set(library.accounts.map(\.subject)).count == library.accounts.count,
        library.accounts.allSatisfy({ account in
          account.issuer == "https://accounts.google.com" && !account.subject.isEmpty
            && Set(account.calendars.map(\.id)).count == account.calendars.count
        })
      else { throw CocoaError(.fileReadCorruptFile) }
      if recovery {
        // Do not republish old data, even if the previous sensitive write ran out of space.
        library.preferences.privacy = true
        library.demo = false
        for i in library.accounts.indices {
          library.accounts[i].select([])
          library.accounts[i].taskFeed = nil
          library.accounts[i].reconnect = true
          library.accounts[i].problem =
            "Interrupted save. Check disk space, reconnect and reselect calendars."
        }
      }
      return library
    } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile { return Library() }
  }

  func save(_ library: Library, sensitive: Bool = false) throws {
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let files = FileManager.default
    if sensitive && files.fileExists(atPath: file.path)
      && !files.fileExists(atPath: interrupted.path)
    {
      // Same-directory rename preserves a recoverable record without copying private bytes.
      guard rename(file.path, interrupted.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
    try replace(JSONEncoder().encode(library), at: file, limit: privateLimit)
    if files.fileExists(atPath: interrupted.path) { try files.removeItem(at: interrupted) }
  }

  func hasSnapshot(_ snapshot: Snapshot) -> Bool {
    guard let url = try? shared() else { return false }
    return SharedFile.read(from: url) == snapshot
  }

  func publish(_ snapshot: Snapshot) throws {
    guard snapshot.validate() else { throw CocoaError(.fileWriteInvalidFileName) }
    try replace(JSONEncoder().encode(snapshot), at: shared(), limit: SharedFile.limit)
  }

  func invalidateShared() throws {
    let url = try shared()
    if FileManager.default.fileExists(atPath: url.path) {
      try FileManager.default.removeItem(at: url)
    }
  }

  /// Write owner-only bytes before a same-directory atomic rename.
  private func replace(_ data: Data, at destination: URL, limit: Int) throws {
    guard data.count <= limit else { throw CocoaError(.fileWriteOutOfSpace) }
    let tmp = destination.deletingLastPathComponent().appending(
      path: ".dayview-" + UUID().uuidString)
    let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { try? FileManager.default.removeItem(at: tmp) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try handle.write(contentsOf: data)
    try handle.synchronize()
    try handle.close()
    guard rename(tmp.path, destination.path) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }
}
