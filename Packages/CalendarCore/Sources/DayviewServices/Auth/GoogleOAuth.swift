import AppKit
import CryptoKit
import Foundation

struct OAuthClient: Decodable, Sendable {
  let clientID: String
  let clientSecret: String?
  enum CodingKeys: String, CodingKey {
    case clientID = "client_id"
    case clientSecret = "client_secret"
  }

  static var bundled: OAuthClient? {
    guard let url = Bundle.main.url(forResource: "GoogleClient", withExtension: "json"),
      let data = try? Data(contentsOf: url)
    else { return nil }
    return parse(data)
  }

  static func parse(_ data: Data) -> OAuthClient? {
    struct File: Decodable { let installed: OAuthClient }
    guard let client = try? JSONDecoder().decode(File.self, from: data).installed,
      client.clientID.wholeMatch(of: #/[0-9]+[a-zA-Z0-9_-]*\.apps\.googleusercontent\.com/#) != nil
    else { return nil }
    return client
  }
}

struct ProofKey: Sendable {
  let verifier = randomString()
  let state = randomString()

  var challenge: String {
    Self.encode(Data(SHA256.hash(data: Data(verifier.utf8))))
  }

  private static func randomString() -> String {
    var generator = SystemRandomNumberGenerator()
    return encode(Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }))
  }

  private static func encode(_ bytes: Data) -> String {
    bytes.base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }
}

protocol OAuthTransport: Sendable {
  func send(_ request: URLRequest) async throws -> (Int, Data)
}

/// The only acceptable origins are Google's pinned discovery and authorization endpoints.
private final class DirectHTTPS: NSObject, OAuthTransport, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }

  func send(_ request: URLRequest) async throws -> (Int, Data) {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil
    configuration.httpCookieStorage = nil
    configuration.urlCredentialStorage = nil
    configuration.timeoutIntervalForResource = 30
    let session = URLSession(configuration: configuration)
    defer { session.finishTasksAndInvalidate() }
    let (data, response) = try await session.data(for: request, delegate: self)
    guard let http = response as? HTTPURLResponse else { throw AuthError.invalidResponse }
    return (http.statusCode, data)
  }
}

struct GoogleOAuth: AuthorizationProvider {
  static let scopes = [
    "openid", "email",
    "https://www.googleapis.com/auth/calendar.calendarlist.readonly",
    "https://www.googleapis.com/auth/calendar.events.readonly",
  ]
  private static let tasksScope = "https://www.googleapis.com/auth/tasks.readonly"

  private let client: OAuthClient?
  private let transport: any OAuthTransport
  private let open: @MainActor @Sendable (URL) -> Bool

  init(
    client: OAuthClient? = .bundled, transport: (any OAuthTransport)? = nil,
    open: @escaping @MainActor @Sendable (URL) -> Bool = { NSWorkspace.shared.open($0) }
  ) {
    self.client = client
    self.transport = transport ?? DirectHTTPS()
    self.open = open
  }

  func authorize(includeTasks: Bool) async throws -> (Identity, Grant) {
    guard let client else { throw AuthError.configuration }
    let requested = Self.scopes + (includeTasks ? [Self.tasksScope] : [])
    let key = ProofKey()
    let callback = try await Loopback().receive(state: key.state) { redirect in
      var url = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
      url.queryItems = [
        .init(name: "client_id", value: client.clientID),
        .init(name: "response_type", value: "code"),
        .init(name: "scope", value: requested.joined(separator: " ")),
        .init(name: "redirect_uri", value: redirect),
        .init(name: "access_type", value: "offline"),
        .init(name: "prompt", value: "select_account consent"),
        .init(name: "code_challenge", value: key.challenge),
        .init(name: "code_challenge_method", value: "S256"),
        .init(name: "state", value: key.state),
      ]
      guard let url = url.url else { return false }
      return open(url)
    }
    let (grant, tasksGranted) = try await exchange([
      "grant_type": "authorization_code", "code": callback.code,
      "redirect_uri": callback.redirect, "code_verifier": key.verifier,
    ])
    let identity = try await userInfo(grant.access, tasksGranted: includeTasks && tasksGranted)
    return (identity, grant)
  }

  func refresh(_ token: String) async throws -> Grant {
    try await exchange(["grant_type": "refresh_token", "refresh_token": token]).grant
  }

  func revoke(_ token: String) async throws {
    _ = try await send(form("https://oauth2.googleapis.com/revoke", ["token": token]))
  }

  private func userInfo(_ access: String, tasksGranted: Bool) async throws -> Identity {
    struct Discovery: Decodable {
      let issuer: String
      let userinfoEndpoint: URL
    }
    struct User: Decodable {
      let sub: String
      let email: String
      let emailVerified: Bool?
    }
    let discoveryURL = URL(string: "https://accounts.google.com/.well-known/openid-configuration")!
    let discovery: Discovery = try await decode(URLRequest(url: discoveryURL))
    guard discovery.issuer == "https://accounts.google.com",
      discovery.userinfoEndpoint.absoluteString
        == "https://openidconnect.googleapis.com/v1/userinfo"
    else { throw AuthError.invalidResponse }
    var request = URLRequest(url: discovery.userinfoEndpoint)
    request.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
    let user: User = try await decode(request)
    guard !user.sub.isEmpty, user.sub.utf8.count <= 255, user.emailVerified != false,
      user.email.contains("@"), user.email.utf8.count <= 320,
      !user.email.contains(where: { $0.isWhitespace || $0.isNewline })
    else { throw AuthError.invalidResponse }
    return Identity(subject: user.sub, email: user.email, tasksGranted: tasksGranted)
  }

  private func exchange(_ fields: [String: String]) async throws -> (
    grant: Grant, tasksGranted: Bool
  ) {
    struct Tokens: Decodable {
      let accessToken: String
      let tokenType: String
      let expiresIn: Int
      let scope: String?
      let refreshToken: String?
    }
    guard let client else { throw AuthError.configuration }
    var parameters = fields
    parameters["client_id"] = client.clientID
    parameters["client_secret"] = client.clientSecret
    let received: Tokens = try await decode(form("https://oauth2.googleapis.com/token", parameters))
    guard received.tokenType.lowercased() == "bearer", received.expiresIn > 0,
      !received.accessToken.isEmpty,
      received.accessToken.utf8.allSatisfy({ (33...126).contains($0) }),
      received.refreshToken != ""
    else { throw AuthError.invalidResponse }

    var tasksGranted = false
    // RFC 6749 permits an omitted scope on refresh of an unchanged grant.
    if let scopes = received.scope {
      let actual = Set(
        scopes.split(separator: " ").map {
          $0 == "https://www.googleapis.com/auth/userinfo.email" ? "email" : String($0)
        })
      guard actual.isSuperset(of: Self.scopes) else { throw AuthError.missingScopes }
      tasksGranted = actual.contains(Self.tasksScope)
    } else if fields["grant_type"] != "refresh_token" {
      throw AuthError.missingScopes
    }
    let grant = Grant(
      access: received.accessToken, expiry: Date().addingTimeInterval(Double(received.expiresIn)),
      refresh: received.refreshToken)
    return (grant, tasksGranted)
  }

  private func form(_ address: String, _ fields: [String: String]) -> URLRequest {
    func escape(_ string: String) -> String {
      string.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
    }
    var request = URLRequest(url: URL(string: address)!)
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    request.httpBody = Data(
      fields.map { escape($0.key) + "=" + escape($0.value) }.joined(separator: "&").utf8)
    return request
  }

  private func decode<T: Decodable>(_ request: URLRequest) async throws -> T {
    let data = try await send(request)
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    guard let value = try? decoder.decode(T.self, from: data) else {
      throw AuthError.invalidResponse
    }
    return value
  }

  private func send(_ request: URLRequest) async throws -> Data {
    struct Failure: Decodable { let error: String }
    let (status, data) = try await transport.send(request)
    guard data.count <= 256 * 1024 else { throw AuthError.invalidResponse }
    guard status == 200 else {
      if status == 429 || status >= 500 { throw AuthError.network }
      if let failure = try? JSONDecoder().decode(Failure.self, from: data) {
        throw AuthError.fromGoogle(failure.error)
      }
      throw AuthError.invalidResponse
    }
    return data
  }
}
