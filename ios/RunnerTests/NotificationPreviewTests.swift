import CryptoKit
import Foundation
import XCTest
@testable import Runner

/// Synthetic public fixture, also decrypted by Dart and Node/OpenSSL. No live keys.
final class NotificationPreviewTests: XCTestCase {
  private let recipient = Data(base64Encoded: "AAIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eH2A=")!
  private let device = "30000000-0000-4000-8000-000000000011"
  private let sender = "T9CZzNR9eJPf6ewkQU7LDZtUICMqrTDZHEZb4zy+ZcQ="
  private let signingSeed = Data(base64Encoded: "oKGio6SlpqeoqaqrrK2ur7CxsrO0tba3uLm6u7y9vr8=")!
  private let wire = #"{"p":"eyJ2IjoxLCJyb29tIjoiMTAwMDAwMDAtMDAwMC00MDAwLTgwMDAtMDAwMDAwMDAwMDExIiwibWVzc2FnZSI6IjIwMDAwMDAwLTAwMDAtNDAwMC04MDAwLTAwMDAwMDAwMDAxMSIsImRldmljZSI6IjMwMDAwMDAwLTAwMDAtNDAwMC04MDAwLTAwMDAwMDAwMDAxMSIsInNlbmRlciI6IlQ5Q1p6TlI5ZUpQZjZld2tRVTdMRFp0VUlDTXFyVERaSEVaYjR6eStaY1E9IiwiZSI6InJxVmVEQStTWnplZ1Z3dTZIbmlHdmxZVFVQY05JUXVSLzU4Tm9GSUNId3c9IiwicyI6IjdUNHlqaDIyOUhXV25BdHdTZGlsZlE9PSIsIm4iOiIrdDdaWENDVmFiR1liZmJRIiwiYyI6IkNjeWFRUUdueEdNcEloYXpuSXB0bUkyZUduMlFleHp3b1FwRUU4VE1DbW5LblBJWFlDY01xU2krYWJDRHR4bDI0c2xmdlJ0VzNMWjl3NDJKQS8vUUJHZ1Flb3RSQjNZbFcyN1ZYbmpES0ZVQlUyNlZ3cTBLa3U5WkNKOEgwbHUxRFJIdGVDY0xhdDh2WnRDV2kzTkJ3aGI0THBGZFFaekE0QW5uIn0=","sig":"t9YcoVMrOR9h3z3fXttMtw03vbpVWwPo3ZjUEqW3W0ELLyX+ExkQq5WnnrARP7Bya+8z0EBEe1CcYY9HyDMdCA=="}"#

  private func packet() -> [AnyHashable: Any] {
    return ["kind": "veil_message", "private": "false", "message_id": "20000000-0000-4000-8000-000000000011",
            "device_id": device, "preview": wire]
  }

  func testSharedFixtureDecryptsAfterExactBytesSignatureVerification() throws {
    let preview = try VeilNotificationPreviewDecoder.open(userInfo: packet(), privateKey: recipient,
      deviceId: device, trustedKeys: { _ in [self.sender] })
    XCTAssertEqual(preview.server, "Public fixture space")
    XCTAssertEqual(preview.nickname, "Finch")
    XCTAssertEqual(preview.text, "Synthetic message — नमस्ते 👋")
  }

  func testUnknownMemberCannotProduceAPreview() {
    XCTAssertThrowsError(try VeilNotificationPreviewDecoder.open(userInfo: packet(), privateKey: recipient,
      deviceId: device, trustedKeys: { _ in [] }))
  }

  func testPrivateFlagAndWrongOuterIdentifiersAlwaysRedact() {
    for (field, value) in [("private", "true"), ("device_id", "40000000-0000-4000-8000-000000000011"),
                            ("message_id", "50000000-0000-4000-8000-000000000011")] {
      var altered = packet()
      altered[field] = value
      XCTAssertThrowsError(try VeilNotificationPreviewDecoder.open(userInfo: altered, privateKey: recipient,
        deviceId: device, trustedKeys: { _ in [self.sender] }))
    }
  }

  func testSignatureTamperingAlwaysRedacts() throws {
    var outer = try JSONSerialization.jsonObject(with: Data(wire.utf8)) as! [String: String]
    outer["sig"] = Data(repeating: 0, count: 64).base64EncodedString()
    var altered = packet()
    altered["preview"] = String(data: try JSONSerialization.data(withJSONObject: outer), encoding: .utf8)!
    XCTAssertThrowsError(try VeilNotificationPreviewDecoder.open(userInfo: altered, privateKey: recipient,
      deviceId: device, trustedKeys: { _ in [self.sender] }))
  }

  func testAValidSenderSignatureDoesNotBypassCiphertextAuthentication() throws {
    var outer = try JSONSerialization.jsonObject(with: Data(wire.utf8)) as! [String: String]
    let original = Data(base64Encoded: outer["p"]!)!
    var envelope = try JSONSerialization.jsonObject(with: original) as! [String: Any]
    var ciphertext = Data(base64Encoded: envelope["c"] as! String)!
    ciphertext[0] ^= 1
    envelope["c"] = ciphertext.base64EncodedString()
    let alteredBytes = try JSONSerialization.data(withJSONObject: envelope)
    outer["p"] = alteredBytes.base64EncodedString()
    outer["sig"] = try Curve25519.Signing.PrivateKey(rawRepresentation: signingSeed)
      .signature(for: alteredBytes).base64EncodedString()
    var altered = packet()
    altered["preview"] = String(data: try JSONSerialization.data(withJSONObject: outer), encoding: .utf8)!
    XCTAssertThrowsError(try VeilNotificationPreviewDecoder.open(userInfo: altered, privateKey: recipient,
      deviceId: device, trustedKeys: { _ in [self.sender] }))
  }

  func testPreviewTextHasTheSameStrict180UTF16LimitAsTheSenderAndAndroid() throws {
    let accepted = try packet(text: String(repeating: "A", count: 180))
    XCTAssertNoThrow(try VeilNotificationPreviewDecoder.open(userInfo: accepted, privateKey: recipient,
      deviceId: device, trustedKeys: { _ in [self.sender] }))
    let rejected = try packet(text: String(repeating: "A", count: 181))
    XCTAssertThrowsError(try VeilNotificationPreviewDecoder.open(userInfo: rejected, privateKey: recipient,
      deviceId: device, trustedKeys: { _ in [self.sender] }))
    let rejectedUnicode = try packet(text: String(repeating: "👋", count: 91))
    XCTAssertThrowsError(try VeilNotificationPreviewDecoder.open(userInfo: rejectedUnicode, privateKey: recipient,
      deviceId: device, trustedKeys: { _ in [self.sender] }))
  }

  private func packet(text: String) throws -> [AnyHashable: Any] {
    let initial = try JSONSerialization.jsonObject(with: Data(wire.utf8)) as! [String: String]
    var envelope = try JSONSerialization.jsonObject(with: Data(base64Encoded: initial["p"]!)!) as! [String: Any]
    let ephemeral = Curve25519.KeyAgreement.PrivateKey()
    let recipientKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: recipient)
    let shared = try ephemeral.sharedSecretFromKeyAgreement(with: recipientKey.publicKey)
    let salt = Data(repeating: 7, count: 16)
    let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt,
      sharedInfo: Data("veil-push-preview-v1".utf8), outputByteCount: 32)
    let aad = Data("veil-push-preview-v1:\(envelope["message"] as! String):\(device)".utf8)
    let cleartext = try JSONSerialization.data(withJSONObject: [
      "server": "Public fixture space", "nickname": "Finch", "text": text,
    ])
    let sealed = try AES.GCM.seal(cleartext, using: key, authenticating: aad)
    envelope["e"] = ephemeral.publicKey.rawRepresentation.base64EncodedString()
    envelope["s"] = salt.base64EncodedString()
    envelope["n"] = sealed.nonce.withUnsafeBytes { Data($0).base64EncodedString() }
    envelope["c"] = (sealed.ciphertext + sealed.tag).base64EncodedString()
    let payload = try JSONSerialization.data(withJSONObject: envelope)
    let signing = try Curve25519.Signing.PrivateKey(rawRepresentation: signingSeed)
    let outer = ["p": payload.base64EncodedString(), "sig": try signing.signature(for: payload).base64EncodedString()]
    var result = packet()
    result["preview"] = String(data: try JSONSerialization.data(withJSONObject: outer), encoding: .utf8)!
    return result
  }
}
