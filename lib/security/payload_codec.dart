import 'dart:convert';
import 'dart:io';

/// On-device pre-encryption message codec.
///
/// Compresses JSON payloads with gzip before OpenMLS encryption when
/// compression actually reduces payload size (automatically skipping tiny
/// messages where gzip headers would add overhead). Backward-compatible with
/// uncompressed JSON payloads.
abstract final class PayloadCodec {
  static const String _gzipPrefix = 'gz:';
  static const int _minCompressBytes = 96;

  static String encodeForEncryption(Map<String, dynamic> payload) {
    final jsonText = jsonEncode(payload);
    final rawBytes = utf8.encode(jsonText);
    if (rawBytes.length < _minCompressBytes) {
      return jsonText;
    }
    final compressed = gzip.encode(rawBytes);
    final wrapped = '$_gzipPrefix${base64Encode(compressed)}';
    return wrapped.length < jsonText.length ? wrapped : jsonText;
  }

  static Map<String, dynamic>? decodeFromDecryption(String plaintext) {
    try {
      String jsonText = plaintext;
      if (plaintext.startsWith(_gzipPrefix)) {
        final compressed = base64Decode(
          plaintext.substring(_gzipPrefix.length),
        );
        jsonText = utf8.decode(gzip.decode(compressed));
      }
      final decoded = jsonDecode(jsonText);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {}
    return null;
  }
}
