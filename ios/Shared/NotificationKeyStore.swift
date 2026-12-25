import Foundation
import Security

/// Shared only by Runner and its notification service extension. No chat/MLS
/// secrets are placed in this access group.
enum VeilNotificationKeyStore {
  enum Failure: Error { case configuration, invalidData, keychain(OSStatus) }
  private static let service = "dev.veil.notification-preview.v1"

  private static var accessGroup: String {
    get throws {
      guard let value = Bundle.main.object(forInfoDictionaryKey: "VeilNotificationAccessGroup") as? String,
            !value.isEmpty, !value.contains("$(") else { throw Failure.configuration }
      return value
    }
  }

  private static func query(_ account: String) throws -> [String: Any] {
    return [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessGroup as String: try accessGroup,
            kSecAttrSynchronizable as String: false]
  }

  private static func read(_ account: String) throws -> Data? {
    var request = try query(account)
    request[kSecReturnData as String] = true
    request[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(request as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = result as? Data else { throw Failure.keychain(status) }
    return data
  }

  private static func write(_ account: String, data: Data) throws {
    let request = try query(account)
    let attributes: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    let status = SecItemUpdate(request as CFDictionary, attributes as CFDictionary)
    if status == errSecItemNotFound {
      let insert = request.merging(attributes) { _, new in new }
      let added = SecItemAdd(insert as CFDictionary, nil)
      guard added == errSecSuccess else { throw Failure.keychain(added) }
    } else if status != errSecSuccess { throw Failure.keychain(status) }
  }

  static func saveKey(privateKey: String, deviceId: String) throws {
    guard let key = Data(base64Encoded: privateKey), key.count == 32,
          UUID(uuidString: deviceId) != nil else { throw Failure.invalidData }
    // A single item binds the device identifier and private key atomically.
    let data = try JSONSerialization.data(withJSONObject: ["key": privateKey, "device": deviceId])
    try write("recipient", data: data)
  }

  static func recipient() throws -> (key: Data, device: String)? {
    guard let data = try read("recipient") else { return nil }
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: String],
          let encoded = object["key"], let key = Data(base64Encoded: encoded), key.count == 32,
          let device = object["device"], UUID(uuidString: device) != nil else { throw Failure.invalidData }
    return (key, device)
  }

  static func clearKey() throws {
    let status = SecItemDelete(try query("recipient") as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.keychain(status) }
    // Account switches discard trust from the extension's previous profile too.
    // Keep device-global privacy/PIN flags; their absence must still fail closed.
    var members = try query("recipient")
    members.removeValue(forKey: kSecAttrAccount as String)
    members[kSecReturnAttributes as String] = true
    members[kSecMatchLimit as String] = kSecMatchLimitAll
    var result: CFTypeRef?
    let found = SecItemCopyMatching(members as CFDictionary, &result)
    if found == errSecItemNotFound { return }
    guard found == errSecSuccess, let items = result as? [[String: Any]] else {
      throw Failure.keychain(found)
    }
    for item in items {
      guard let account = item[kSecAttrAccount as String] as? String,
            account.hasPrefix("members:") else { continue }
      let removed = SecItemDelete(try query(account) as CFDictionary)
      guard removed == errSecSuccess || removed == errSecItemNotFound else { throw Failure.keychain(removed) }
    }
  }

  static func setPrivacy(blocked: Bool) throws {
    try write("privacy-blocked", data: Data([blocked ? 1 : 0]))
  }

  static func setAppLock(enabled: Bool) throws {
    try write("app-lock-enabled", data: Data([enabled ? 1 : 0]))
  }

  static func previewsAllowed() -> Bool {
    // Missing, inaccessible, malformed, and pre-first-unlock values all redact.
    do {
      let privacy = try read("privacy-blocked")
      let appLock = try read("app-lock-enabled")
      return privacy == Data([0]) && appLock == Data([0])
    } catch { return false }
  }

  static func saveTrustedKeys(roomId: String, keys: [String]) throws {
    guard UUID(uuidString: roomId) != nil, keys.count <= 100,
          keys.allSatisfy({ Data(base64Encoded: $0)?.count == 32 }) else { throw Failure.invalidData }
    let unique = Array(Set(keys)).sorted()
    try write("members:\(roomId)", data: JSONSerialization.data(withJSONObject: unique))
  }

  static func trustedKeys(roomId: String) throws -> Set<String> {
    guard UUID(uuidString: roomId) != nil else { throw Failure.invalidData }
    guard let data = try read("members:\(roomId)") else { return [] }
    guard let values = try JSONSerialization.jsonObject(with: data) as? [String], values.count <= 100,
          values.allSatisfy({ Data(base64Encoded: $0)?.count == 32 }) else { throw Failure.invalidData }
    return Set(values)
  }
}
