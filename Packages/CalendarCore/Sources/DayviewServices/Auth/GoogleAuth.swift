import Foundation

public struct Identity: Sendable, Equatable {
  public let issuer = "https://accounts.google.com"
  public let subject: String
  public let email: String
  public let tasksGranted: Bool

  public init(subject: String, email: String, tasksGranted: Bool = false) {
    self.subject = subject
    self.email = email
    self.tasksGranted = tasksGranted
  }
}

public enum AuthError: Error, LocalizedError, Equatable, Sendable {
  case configuration, cancelled, timeout, browser, listener, busy
  case denied, administrator, audience, missingScopes, wrongAccount, invalidGrant, cleanupRequired,
    consentRequired
  case keychainLocked, keychain, network, invalidResponse

  public var requiresReconnect: Bool {
    switch self {
    case .cleanupRequired, .invalidGrant, .consentRequired, .missingScopes, .administrator, .denied,
      .audience:
      true
    default: false
    }
  }

  public var errorDescription: String? {
    switch self {
    case .configuration:
      "Google sign-in needs a Desktop app client. Save its JSON as Config/GoogleClient.json and rebuild Glance."
    case .cancelled: "Sign-in cancelled."
    case .timeout: "Sign-in timed out after three minutes. Try again."
    case .browser: "Couldn’t open the default browser. Check your browser settings."
    case .listener:
      "Couldn’t start the local sign-in callback. Check the app’s network permissions."
    case .busy: "Another sign-in or removal is in progress."
    case .denied: "Google access was denied. Check consent and your project’s test-user list."
    case .administrator:
      "Your organization blocked access. Ask your Google Workspace administrator."
    case .audience:
      "Check the Google project’s audience, test users and Desktop client configuration."
    case .missingScopes:
      "Some read permissions are missing. Reconnect and allow both Calendar permissions."
    case .wrongAccount: "Select the original Google account to reconnect."
    case .cleanupRequired:
      "Access expired. Unlock Keychain and reconnect to replace the rejected grant, or remove the account."
    case .invalidGrant:
      "Google authorization expired or was revoked. Testing grants can expire after seven days. Reconnect."
    case .consentRequired: "Google did not provide offline access. Reconnect and grant consent."
    case .keychainLocked: "Unlock your login keychain, then try again."
    case .keychain: "Couldn’t access Glance’s Keychain item. Check keychain permissions and retry."
    case .network: "Couldn’t reach Google sign-in. Check your connection and try again."
    case .invalidResponse: "Google sent an unexpected sign-in response. Try again."
    }
  }

  static func fromGoogle(_ code: String) -> AuthError {
    switch code {
    case "invalid_grant": .invalidGrant
    case "access_denied": .denied
    case "admin_policy_enforced", "access_blocked": .administrator
    case "org_internal", "unauthorized_client", "invalid_client", "deleted_client",
      "redirect_uri_mismatch":
      .audience
    case "invalid_scope": .missingScopes
    case "temporarily_unavailable", "server_error": .network
    default: .invalidResponse
    }
  }
}

protocol CredentialStore: Sendable {
  func read(_ subject: String) throws -> String?
  func save(_ value: String, for subject: String) throws
  func delete(_ subject: String) throws
  func deleteAll() throws
}

protocol AuthorizationProvider: Sendable {
  func authorize(includeTasks: Bool) async throws -> (Identity, Grant)
  func refresh(_ token: String) async throws -> Grant
  func revoke(_ token: String) async throws
}

struct Grant: Sendable {
  let access: String
  let expiry: Date
  let refresh: String?
}

public actor GoogleAuth {
  private let provider: any AuthorizationProvider
  private let store: any CredentialStore
  private var access: [String: Grant] = [:]
  private var signIn: Task<(Identity, Grant), Error>?
  private var refreshing: [String: Task<String, Error>] = [:]
  private var removing = Set<String>()

  public static var isConfigured: Bool { OAuthClient.bundled != nil }

  public init() {
    self.provider = GoogleOAuth()
    self.store = LoginKeychain()
  }

  init(provider: any AuthorizationProvider, store: any CredentialStore) {
    self.provider = provider
    self.store = store
  }

  public func connect(expectedSubject: String? = nil, includeTasks: Bool = false) async throws
    -> Identity
  {
    guard signIn == nil, removing.isEmpty else { throw AuthError.busy }
    let task = Task { [provider] in try await provider.authorize(includeTasks: includeTasks) }
    signIn = task
    defer { if signIn == task { signIn = nil } }
    do {
      let (identity, grant) = try await withTaskCancellationHandler {
        try await task.value
      } onCancel: {
        task.cancel()
      }
      guard signIn == task, !task.isCancelled, !Task.isCancelled else { throw AuthError.cancelled }
      let subject = identity.subject
      guard expectedSubject == nil || expectedSubject == subject else {
        throw AuthError.wrongAccount
      }
      if let refresh = grant.refresh {
        try store.save(refresh, for: subject)
      } else if try store.read(subject) == nil {
        throw AuthError.consentRequired
      }
      invalidate(subject)
      cache(grant, for: subject)
      return identity
    } catch {
      if task.isCancelled || Task.isCancelled { throw AuthError.cancelled }
      throw error as? AuthError ?? .network
    }
  }

  public func cancel() {
    signIn?.cancel()
    signIn = nil
  }

  public func token(subject: String, force: Bool = false) async throws -> String {
    guard !Task.isCancelled, !removing.contains(subject) else { throw AuthError.cancelled }
    if let existing = refreshing[subject] { return try await existing.value }
    if !force, let grant = access[subject], grant.expiry.timeIntervalSinceNow > 90 {
      return grant.access
    }

    access[subject] = nil
    guard let refresh = try store.read(subject) else { throw AuthError.consentRequired }
    let task = Task { try await refreshToken(refresh, subject: subject) }
    refreshing[subject] = task
    return try await task.value
  }

  // This task owns the entire refresh and commit. invalidate() cancels and detaches it
  // before a reconnect or removal, even if a transport ignores cancellation.
  private func refreshToken(_ token: String, subject: String) async throws -> String {
    defer { if !Task.isCancelled { refreshing[subject] = nil } }
    do {
      try Task.checkCancellation()
      let grant = try await provider.refresh(token)
      try Task.checkCancellation()
      if let rotated = grant.refresh { try store.save(rotated, for: subject) }
      cache(grant, for: subject)
      return grant.access
    } catch {
      guard !Task.isCancelled else { throw AuthError.cancelled }
      if error as? AuthError == .invalidGrant {
        do { try store.delete(subject) } catch { throw AuthError.cleanupRequired }
      }
      throw error as? AuthError ?? .network
    }
  }

  private func cache(_ grant: Grant, for subject: String) {
    access[subject] = Grant(access: grant.access, expiry: grant.expiry, refresh: nil)
  }

  private func invalidate(_ subject: String) {
    refreshing.removeValue(forKey: subject)?.cancel()
    access[subject] = nil
  }

  func clearCredentials() throws {
    cancel()
    for task in refreshing.values { task.cancel() }
    refreshing.removeAll()
    access.removeAll()
    try store.deleteAll()
  }

  public func remove(subject: String, revoke: Bool) async throws -> Bool {
    guard removing.insert(subject).inserted else { throw AuthError.busy }
    defer { removing.remove(subject) }
    cancel()
    invalidate(subject)
    var revoked = !revoke
    if revoke, let credential = try? store.read(subject) {
      do {
        try await provider.revoke(credential)
        revoked = true
      } catch {
        // Remote failure must never prevent local cleanup.
      }
    }
    try store.delete(subject)
    return revoked
  }
}
