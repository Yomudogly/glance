import CryptoKit
import Foundation
import Security

/// Use the macOS login Keychain's default creator ACL. This signing path has no
/// provisioned Keychain Access Group. Never use the widget's shared App Group.
struct LoginKeychain: CredentialStore {
  private func query(_ subject: String) -> [String: Any] {
    let identifier = Bundle.main.bundleIdentifier ?? "Dayview"
    let account = Data(SHA256.hash(data: Data("https://accounts.google.com/\(subject)".utf8)))
    return [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: identifier + ".GoogleRefresh",
      kSecAttrAccount as String: account.base64EncodedString(),
      kSecAttrSynchronizable as String: false,
    ]
  }

  private func check(_ status: OSStatus) throws {
    switch status {
    case errSecSuccess: return
    case errSecInteractionNotAllowed, errSecNotAvailable, errSecUserCanceled, errSecAuthFailed:
      throw AuthError.keychainLocked
    default: throw AuthError.keychain
    }
  }

  func read(_ subject: String) throws -> String? {
    var query = query(subject)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    try check(status)
    guard let data = result as? Data, let value = String(data: data, encoding: .utf8),
      !value.isEmpty
    else { throw AuthError.keychain }
    return value
  }

  func save(_ value: String, for subject: String) throws {
    let query = query(subject)
    let attributes = [kSecValueData as String: Data(value.utf8)]
    let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    if status == errSecItemNotFound {
      try check(SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil))
    } else {
      try check(status)
    }
  }

  func deleteAll() throws {
    // Also remove orphan grants after a crash between Keychain and disk commits.
    var all = query("")
    all.removeValue(forKey: kSecAttrAccount as String)
    all[kSecMatchLimit as String] = kSecMatchLimitAll
    let status = SecItemDelete(all as CFDictionary)
    if status != errSecItemNotFound { try check(status) }
  }

  func delete(_ subject: String) throws {
    let status = SecItemDelete(query(subject) as CFDictionary)
    if status != errSecItemNotFound { try check(status) }
  }
}
