import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../security/seed_phrase.dart';

/// Keep any Auth PKCE verifiers in the encrypted device vault.
class SecurePkceStorage implements GotrueAsyncStorage {
  const SecurePkceStorage(this.secure);

  final FlutterSecureStorage secure;

  String _key(String key) => 'supabase_pkce_$key';

  @override
  Future<String?> getItem({required String key}) => secure.read(key: _key(key));

  @override
  Future<void> setItem({required String key, required String value}) =>
      secure.write(key: _key(key), value: value);

  @override
  Future<void> removeItem({required String key}) =>
      secure.delete(key: _key(key));
}

enum AccountMethod { none, phrase }

/// Pure anonymous 24-word passphrase authentication.
/// Zero emails, zero phone numbers, zero OAuth, zero anonymous auth sessions.
class AccountAuthService {
  AccountAuthService(
    this.client, {
    required this.projectUrl,
    required this.publishableKey,
    this.secure,
  });

  final SupabaseClient client;
  final String projectUrl;
  final String publishableKey;
  final FlutterSecureStorage? secure;

  static String _phraseKey(String userId) => 'recovery_phrase_v1_$userId';

  static bool _isPhraseUser(User user) =>
      !user.isAnonymous &&
      (user.appMetadata['veil_auth_method'] == 'phrase' ||
          (user.email?.toLowerCase().endsWith('@seed.veil.invalid') ?? false));

  AccountMethod get method {
    final user = client.auth.currentUser;
    if (user == null || !_isPhraseUser(user)) return AccountMethod.none;
    return AccountMethod.phrase;
  }

  bool get isAccount => method == AccountMethod.phrase;

  Future<String?> readSavedPhrase() async {
    final user = client.auth.currentUser;
    if (user == null || secure == null) return null;
    final stored = await secure!.read(key: _phraseKey(user.id));
    return (stored != null && stored.trim().isNotEmpty) ? stored.trim() : null;
  }

  Future<void> _persistPhrase(String userId, String phrase) async {
    if (secure == null) return;
    final normalized = phrase
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .join(' ');
    if (normalized.isEmpty) return;
    await secure!.write(key: _phraseKey(userId), value: normalized);
  }

  /// Verifies [phrase] matches the currently signed-in account and caches it
  /// in the device's hardware-backed encrypted vault.
  Future<void> saveVerifiedPhrase(String phrase) async {
    final user = client.auth.currentUser;
    if (user == null || !_isPhraseUser(user)) {
      throw StateError('Sign in to save your recovery phrase.');
    }
    final credentials = await SeedPhrase.deriveCredentials(
      phrase: phrase,
      projectUrl: projectUrl,
    );
    if (user.email != credentials.email) {
      throw ArgumentError(
        'That recovery phrase does not match this signed-in account.',
      );
    }
    await _persistPhrase(user.id, phrase);
  }

  Future<void> signUpPhrase({required String phrase}) async {
    if (isAccount) {
      throw StateError('Sign out before creating another anonymous account.');
    }
    final credentials = await SeedPhrase.deriveCredentials(
      phrase: phrase,
      projectUrl: projectUrl,
    );
    try {
      final response = await client.functions.invoke(
        'seed-account',
        body: {
          'account_id': credentials.accountId,
          'password': credentials.password,
        },
      );
      final body = response.data;
      if (body is! Map ||
          body['created'] != true ||
          body['user_id'] is! String) {
        throw StateError('Unable to create this anonymous account.');
      }
      final userId = body['user_id'] as String;
      await _signInCredentials(credentials, expectedId: userId);
      await _persistPhrase(userId, phrase);
    } on FunctionException catch (error) {
      if (error.status == 404 || error.status == 503) {
        throw StateError(
          'Anonymous account service is temporarily unavailable. Try again shortly.',
        );
      }
      throw StateError(
        'This passphrase may already have an account. Try signing in instead.',
      );
    }
  }

  Future<void> signInPhrase({required String phrase}) async {
    final credentials = await SeedPhrase.deriveCredentials(
      phrase: phrase,
      projectUrl: projectUrl,
    );
    final userId = await _signInCredentials(credentials);
    await _persistPhrase(userId, phrase);
  }

  Future<String> _signInCredentials(
    PhraseCredentials credentials, {
    String? expectedId,
  }) async {
    final result = await client.auth.signInWithPassword(
      email: credentials.email,
      password: credentials.password,
    );
    final user = result.user;
    if (result.session == null ||
        user == null ||
        user.isAnonymous ||
        user.appMetadata['veil_auth_method'] != 'phrase' ||
        user.email != credentials.email ||
        (expectedId != null && user.id != expectedId)) {
      await client.auth.signOut(scope: SignOutScope.local);
      throw StateError('Unable to verify this recovery passphrase.');
    }
    return user.id;
  }

  Future<void> signOut() async {
    final user = client.auth.currentUser;
    if (user != null && secure != null) {
      try {
        await secure!.delete(key: _phraseKey(user.id));
      } catch (_) {}
    }
    await client.auth.signOut(scope: SignOutScope.local);
  }
}
