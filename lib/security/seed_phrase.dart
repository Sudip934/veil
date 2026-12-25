import 'dart:convert';
import 'dart:typed_data';

import 'package:bip39_mnemonic/bip39_mnemonic.dart';
import 'package:cryptography/cryptography.dart';

/// Deterministic derived credentials from a 24-word BIP-39 recovery phrase.
/// The raw phrase NEVER leaves the device; only the derived opaque account ID
/// and HKDF-derived password reach Supabase Auth / `seed-account`.
class PhraseCredentials {
  const PhraseCredentials({
    required this.accountId,
    required this.password,
  });

  final String accountId;
  final String password;

  String get email => '$accountId@seed.veil.invalid';
}

abstract final class SeedPhrase {
  static const int wordCount = 24;
  static const String _base32Alphabet = 'abcdefghijklmnopqrstuvwxyz234567';

  /// Generates a cryptographically secure 256-bit (24-word) BIP-39 phrase.
  static String generate() {
    final mnemonic = Mnemonic.generate(
      Language.english,
      length: MnemonicLength.words24,
    );
    return mnemonic.sentence;
  }

  /// Normalizes and validates a 24-word English BIP-39 phrase.
  static List<String> normalizeAndValidate(String phrase) {
    final words = phrase
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.length != wordCount) {
      throw const FormatException(
        'Enter all 24 recovery words separated by spaces.',
      );
    }
    try {
      Mnemonic.fromWords(words: words, language: Language.english);
    } catch (_) {
      throw const FormatException(
        'Check your 24 recovery words — one or more words or their order is invalid.',
      );
    }
    return words;
  }

  /// Derives domain-separated Supabase Auth credentials from the 24-word phrase
  /// and Supabase project origin using PBKDF2-HMAC-SHA256 + HKDF-SHA256.
  static Future<PhraseCredentials> deriveCredentials({
    required String phrase,
    required String projectUrl,
  }) async {
    final words = normalizeAndValidate(phrase);
    final uri = Uri.tryParse(projectUrl.trim());
    if (uri == null || uri.host.isEmpty) {
      throw const FormatException('Invalid project origin.');
    }
    final origin = '${uri.scheme.toLowerCase()}://${uri.host.toLowerCase()}';
    final canonicalPhrase = words.join(' ');

    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: 210000,
      bits: 256,
    );
    final masterKey = await pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(canonicalPhrase)),
      nonce: utf8.encode('veil-seed-account-v1:$origin'),
    );

    final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
    final idKey = await hkdf.deriveKey(
      secretKey: masterKey,
      info: utf8.encode('account-id-v1'),
    );
    final pwKey = await hkdf.deriveKey(
      secretKey: masterKey,
      info: utf8.encode('account-password-v1'),
    );

    final idBytes = Uint8List.fromList(await idKey.extractBytes());
    final pwBytes = Uint8List.fromList(await pwKey.extractBytes());

    final accountId = 'v1.${_base32Encode(idBytes)}';
    final password = 'Veil1!${base64UrlEncode(pwBytes).replaceAll('=', '')}';
    return PhraseCredentials(accountId: accountId, password: password);
  }

  /// RFC 4648 lowercase Base32 without padding (32 bytes -> 52 chars ending in a/q).
  static String _base32Encode(Uint8List bytes) {
    final out = StringBuffer();
    var buffer = 0;
    var bitsLeft = 0;
    for (final b in bytes) {
      buffer = (buffer << 8) | b;
      bitsLeft += 8;
      while (bitsLeft >= 5) {
        final index = (buffer >> (bitsLeft - 5)) & 0x1F;
        bitsLeft -= 5;
        out.write(_base32Alphabet[index]);
      }
    }
    if (bitsLeft > 0) {
      final index = (buffer << (5 - bitsLeft)) & 0x1F;
      out.write(_base32Alphabet[index]);
    }
    return out.toString();
  }
}
