import Foundation

/// Apply at ingestion and again when resolving a click from a possibly older rendering.
public enum GoogleLinks {
  private static func parse(_ raw: String?) -> (URL, String, String)? {
    guard let raw, raw.utf8.count <= 8192,
      raw.utf8.allSatisfy({ (33...126).contains($0) && $0 != 92 }),
      let parts = URLComponents(string: raw, encodingInvalidCharacters: false),
      parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
      parts.fragment == nil, let host = parts.percentEncodedHost?.lowercased(),
      host.wholeMatch(of: #/[a-z0-9]+(?:-[a-z0-9]+)*(?:\.[a-z0-9]+(?:-[a-z0-9]+)*)+/#) != nil,
      let authority = raw.dropFirst(8).split(separator: "/", maxSplits: 1).first?.lowercased(),
      authority == host || authority == host + ":443",
      let url = parts.url, url.absoluteString == raw
    else { return nil }
    return (url, host, parts.percentEncodedPath)
  }

  public static func event(_ raw: String?) -> URL? {
    guard let (url, host, path) = parse(raw),
      host == "calendar.google.com" || host == "www.google.com",
      host != "www.google.com" || path.hasPrefix("/calendar/"),
      path.wholeMatch(
        of: #//(?:calendar/)?(?:u/[0-9]+/)?(?:r/)?(?:event|eventedit)(?:/[a-zA-Z0-9_=-]+)?/?/#)
        != nil
    else { return nil }
    return url
  }

  public static func meeting(_ raw: String?) -> URL? {
    guard let (url, host, path) = parse(raw) else { return nil }
    if host == "meet.google.com",
      path.wholeMatch(of: #//[a-z]{3}-[a-z]{4}-[a-z]{3}/?/#) != nil
    {
      return url
    }
    if host == "zoom.us" || host.hasSuffix(".zoom.us"),
      path.wholeMatch(of: #//(?:j/[0-9]{9,11}|my/[a-zA-Z][a-zA-Z0-9.]{4,39})/?/#) != nil
    {
      return url
    }
    return nil
  }

  /// Consent to show titles does not imply consent to publish embedded meeting credentials.
  public static func summary(_ raw: String?) -> String? {
    guard let raw, raw.utf8.count <= 4096 else { return nil }
    let title = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    let normalized = title.precomposedStringWithCompatibilityMapping.lowercased()
    guard !title.isEmpty, title.rangeOfCharacter(from: .controlCharacters) == nil,
      !normalized.contains(
        #/@|:\/\/|www\.|[a-z0-9-]+\.[a-z]{2,}\b|\b(?:password|pass[ -]?code|pin|pwd|dial[ -]?in|tel:|meeting id)\b/#
      ),
      !normalized.contains(#/(?:\d[-. ()]*){7}/#)
    else { return nil }
    return String(title.prefix(240))
  }

  /// Accept brief physical labels only. Drop ambiguous punctuation, dial-in numbers and access codes.
  public static func location(_ raw: String?) -> String? {
    guard let label = raw?.trimmingCharacters(in: .whitespaces), (1...72).contains(label.count),
      label.unicodeScalars.allSatisfy({
        CharacterSet.letters.contains($0) || " ,-0123456789".unicodeScalars.contains($0)
      }),
      label.contains(where: \.isLetter), label.filter(\.isNumber).count <= 3,
      !label.lowercased().contains(
        #/pass|pin|code|password|dial|tel:|zoom|meet\.google|https?|www|pwd|secret/#)
    else { return nil }
    return label
  }

  static func conference(video: [String], hangout: String?, location: String?) -> URL? {
    let candidates = Set(video)
    guard candidates.count <= 1 else { return nil }
    return meeting(candidates.first) ?? meeting(hangout)
      ?? meeting(location?.trimmingCharacters(in: .whitespacesAndNewlines))
  }
}
