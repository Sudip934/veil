import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// A device-local profile. Account login never transports these keys or its DB.
class AccountProfileStorage {
  const AccountProfileStorage({
    required this.secure,
    required this.databaseName,
    required this.usesLegacyProfile,
  });
  final FlutterSecureStorage secure;
  final String databaseName;
  final bool usesLegacyProfile;
}

/// Assigns pre-account data once, before authentication can change. Existing
/// files stay in place; a new account can never adopt an unowned legacy profile.
class AccountStorage {
  AccountStorage(this.raw);
  final FlutterSecureStorage raw;
  static const _legacyOwner = 'veil.account.legacy_owner.v1';
  static final _uidShape = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  );
  Future<void>? _binding;

  static String _uid(String value) {
    final normalized = value.toLowerCase();
    if (!_uidShape.hasMatch(normalized)) {
      throw ArgumentError('A valid account ID is required.');
    }
    return normalized;
  }

  /// Bind before Supabase processes a cold-start email link. A link must never
  /// become the accidental owner of a previous device-only profile.
  Future<void> bindLegacyStoredSession() async {
    if (await raw.read(key: _legacyOwner) != null) return;
    final saved = await raw.read(key: 'supabase_session');
    String? owner;
    if (saved != null) {
      try {
        final session = jsonDecode(saved);
        final user = session is Map ? session['user'] : null;
        final candidate = user is Map ? user['id'] : null;
        if (candidate is String) owner = _uid(candidate);
      } on FormatException {
        // Preserve malformed/unowned legacy data without assigning it later.
      } on ArgumentError {
        // An invalid cached ID cannot establish profile ownership.
      }
    }
    await bindLegacyProfile(owner);
  }

  Future<void> bindLegacyProfile(String? currentAuthUid) => _binding ??=
      _bindLegacyProfile(currentAuthUid).catchError((Object error) {
        _binding = null;
        throw error;
      });

  Future<void> _bindLegacyProfile(String? currentAuthUid) async {
    if (await raw.read(key: _legacyOwner) != null) return;
    final hasLegacy =
        await raw.containsKey(key: 'identity_v1') ||
        await raw.containsKey(key: 'cache_key_v1') ||
        await raw.containsKey(key: 'nickname');
    // Persist even the empty/orphan case. Otherwise a later login could become
    // the accidental owner of unrelated data left by an interrupted upgrade.
    final owner = hasLegacy && currentAuthUid != null
        ? _uid(currentAuthUid)
        : hasLegacy
        ? 'orphaned'
        : 'none';
    await raw.write(key: _legacyOwner, value: owner);
  }

  Future<AccountProfileStorage> profileFor(String accountId) async {
    final uid = _uid(accountId);
    final legacyOwner = await raw.read(key: _legacyOwner);
    if (legacyOwner == null) {
      throw StateError('Bind the existing device profile before signing in.');
    }
    final legacy = legacyOwner == uid;
    return AccountProfileStorage(
      secure: legacy ? raw : _AccountSecureStorage(raw, 'veil.account.$uid.'),
      databaseName: legacy ? 'veil.db' : 'veil_$uid.db',
      usesLegacyProfile: legacy,
    );
  }
}

/// Preserve the plugin's native encryption and options, adding only a key
/// namespace. Bulk operations are restricted to this account's namespace too.
class _AccountSecureStorage extends FlutterSecureStorage {
  _AccountSecureStorage(this.raw, this.prefix);
  final FlutterSecureStorage raw;
  final String prefix;
  final _listenerKeys = <String>{};

  @override
  Future<String?> read({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) => raw.read(
    key: '$prefix$key',
    iOptions: iOptions,
    aOptions: aOptions,
    lOptions: lOptions,
    webOptions: webOptions,
    mOptions: mOptions,
    wOptions: wOptions,
  );

  @override
  Future<void> write({
    required String key,
    required String? value,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) => raw.write(
    key: '$prefix$key',
    value: value,
    iOptions: iOptions,
    aOptions: aOptions,
    lOptions: lOptions,
    webOptions: webOptions,
    mOptions: mOptions,
    wOptions: wOptions,
  );

  @override
  Future<void> delete({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) => raw.delete(
    key: '$prefix$key',
    iOptions: iOptions,
    aOptions: aOptions,
    lOptions: lOptions,
    webOptions: webOptions,
    mOptions: mOptions,
    wOptions: wOptions,
  );

  @override
  Future<bool> containsKey({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) => raw.containsKey(
    key: '$prefix$key',
    iOptions: iOptions,
    aOptions: aOptions,
    lOptions: lOptions,
    webOptions: webOptions,
    mOptions: mOptions,
    wOptions: wOptions,
  );

  @override
  Future<Map<String, String>> readAll({
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    final values = await raw.readAll(
      iOptions: iOptions,
      aOptions: aOptions,
      lOptions: lOptions,
      webOptions: webOptions,
      mOptions: mOptions,
      wOptions: wOptions,
    );
    return {
      for (final entry in values.entries)
        if (entry.key.startsWith(prefix))
          entry.key.substring(prefix.length): entry.value,
    };
  }

  @override
  Future<void> deleteAll({
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    final values = await readAll(
      iOptions: iOptions,
      aOptions: aOptions,
      lOptions: lOptions,
      webOptions: webOptions,
      mOptions: mOptions,
      wOptions: wOptions,
    );
    for (final key in values.keys) {
      await delete(
        key: key,
        iOptions: iOptions,
        aOptions: aOptions,
        lOptions: lOptions,
        webOptions: webOptions,
        mOptions: mOptions,
        wOptions: wOptions,
      );
    }
  }

  @override
  void registerListener({
    required String key,
    required void Function(String?) listener,
  }) {
    _listenerKeys.add(key);
    raw.registerListener(key: '$prefix$key', listener: listener);
  }

  @override
  void unregisterListener({
    required String key,
    required void Function(String?) listener,
  }) => raw.unregisterListener(key: '$prefix$key', listener: listener);

  @override
  void unregisterAllListenersForKey({required String key}) {
    _listenerKeys.remove(key);
    raw.unregisterAllListenersForKey(key: '$prefix$key');
  }

  @override
  void unregisterAllListeners() {
    for (final key in _listenerKeys.toList()) {
      unregisterAllListenersForKey(key: key);
    }
  }
}
