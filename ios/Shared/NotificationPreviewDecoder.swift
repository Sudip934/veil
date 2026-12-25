import Foundation
import CryptoKit

struct VeilNotificationPreview {
  let server: String
  let nickname: String
  let text: String
}

/// Version-one preview envelope. This authenticates exact signed bytes and an
/// actual MLS credential cache before touching recipient key-agreement material.
enum VeilNotificationPreviewDecoder {
  enum Failure: Error { case invalidEnvelope, unknownSender }
  private static let label = "veil-push-preview-v1"

  static func open(userInfo: [AnyHashable: Any], privateKey: Data, deviceId: String,
                   trustedKeys: (String) throws -> Set<String>) throws -> VeilNotificationPreview {
    guard userInfo["kind"] as? String == "veil_message",
          userInfo["private"] as? String == "false",
          let message = userInfo["message_id"] as? String, UUID(uuidString: message) != nil,
          let device = userInfo["device_id"] as? String, device == deviceId,
          UUID(uuidString: device) != nil,
          let encoded = userInfo["preview"] as? String, encoded.utf8.count <= 6000,
          let wireData = encoded.data(using: .utf8),
          let wire = try JSONSerialization.jsonObject(with: wireData) as? [String: Any],
          let payload64 = wire["p"] as? String, let payload = Data(base64Encoded: payload64),
          payload.count <= 4200,
          let signature64 = wire["sig"] as? String, let signature = Data(base64Encoded: signature64),
          signature.count == 64,
          let box = try JSONSerialization.jsonObject(with: payload) as? [String: Any],
          (box["v"] as? NSNumber)?.intValue == 1,
          let room = box["room"] as? String, UUID(uuidString: room) != nil,
          box["message"] as? String == message, box["device"] as? String == device,
          let sender = box["sender"] as? String, let senderData = Data(base64Encoded: sender), senderData.count == 32
    else { throw Failure.invalidEnvelope }

    guard try trustedKeys(room).contains(sender),
          try Curve25519.Signing.PublicKey(rawRepresentation: senderData).isValidSignature(signature, for: payload)
    else { throw Failure.unknownSender }

    guard let ephemeral = bytes(box["e"], count: 32),
          let salt = bytes(box["s"], count: 16),
          let nonce = bytes(box["n"], count: 12),
          let encrypted64 = box["c"] as? String, let encrypted = Data(base64Encoded: encrypted64),
          encrypted.count > 16, encrypted.count <= 3000, privateKey.count == 32
    else { throw Failure.invalidEnvelope }
    let recipient = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKey)
    let senderEphemeral = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: ephemeral)
    let secret = try recipient.sharedSecretFromKeyAgreement(with: senderEphemeral)
    let key = secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt,
      sharedInfo: Data(label.utf8), outputByteCount: 32)
    let sealed = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce),
      ciphertext: encrypted.dropLast(16), tag: encrypted.suffix(16))
    let aad = Data("\(label):\(message):\(device)".utf8)
    let plaintext = try AES.GCM.open(sealed, using: key, authenticating: aad)
    guard let preview = try JSONSerialization.jsonObject(with: plaintext) as? [String: Any],
          let server = preview["server"] as? String, !server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          server.utf16.count <= 64,
          let nickname = preview["nickname"] as? String, !nickname.isEmpty, nickname.utf16.count <= 32,
          let text = preview["text"] as? String, !text.isEmpty, text.utf16.count <= 180
    else { throw Failure.invalidEnvelope }
    return VeilNotificationPreview(server: server, nickname: nickname, text: text)
  }

  private static func bytes(_ value: Any?, count: Int) -> Data? {
    guard let encoded = value as? String, let result = Data(base64Encoded: encoded), result.count == count else { return nil }
    return result
  }
}
