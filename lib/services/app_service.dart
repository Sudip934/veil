import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/chat_models.dart';
import '../security/payload_codec.dart';
import 'account_auth_service.dart';
import 'account_storage.dart';
import 'crypto_service.dart';
import 'dm_chat_service.dart';
import 'encrypted_media_service.dart';
import 'local_store.dart';

class _ProfileOperation {
  const _ProfileOperation({
    required this.generation,
    required this.userId,
    required this.secure,
    required this.identity,
    required this.publicKey,
    required this.nickname,
    this.store,
  });
  final int generation;
  final String? userId;
  final FlutterSecureStorage secure;
  final LocalStore? store;
  final String identity, publicKey, nickname;
}

class SecureAuthStorage extends LocalStorage {
  SecureAuthStorage(this.secure);
  final FlutterSecureStorage secure;
  @override
  Future<void> initialize() async {}
  @override
  Future<bool> hasAccessToken() async => await accessToken() != null;
  @override
  Future<String?> accessToken() => secure.read(key: 'supabase_session');
  @override
  Future<void> persistSession(String persistSessionString) =>
      secure.write(key: 'supabase_session', value: persistSessionString);
  @override
  Future<void> removePersistedSession() =>
      secure.delete(key: 'supabase_session');
}

/// Core Veil service: pure anonymous 24-word passphrase auth, local-first
/// SQLCipher caching for instant UI startup, OpenMLS 1-on-1 DMs, and
/// ChaCha20-Poly1305 encrypted file sharing.
class AppService {
  final rawSecure = const FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
  );
  FlutterSecureStorage? _profileSecure;
  FlutterSecureStorage get secure => _profileSecure ?? rawSecure;
  late final _accountStorage = AccountStorage(rawSecure);

  AccountAuthService? _accounts;
  AccountAuthService get accounts => _accounts!;
  bool get hasAccount => _accounts?.isAccount ?? false;
  bool get hasLocalProfile => _initialized;
  String get accountLabel =>
      hasAccount ? 'Anonymous passphrase' : 'Not signed in';

  String? _profileUserId;
  String? get currentUserId => _profileUserId;
  UserProfile? myProfile;

  final crypto = CryptoService();
  late LocalStore store;
  late SupabaseClient client;
  EncryptedMediaService? _media;
  DmChatService? _dm;
  String? get activeDmId => _dm?.conversation.id;

  final _events = StreamController<ChatRoomState>.broadcast();
  ChatRoomState _last = const ChatRoomState();
  String identity = '', publicKey = '', nickname = '';

  void Function(DmConversation conversation, ChatMessage message)?
  onIncomingDmMessage;
  void Function()? onUnexpectedAccountChange;
  void Function()? onDataSynced;

  StreamSubscription<AuthState>? _authChanges;
  bool _initialized = false;
  bool _supabaseInitialized = false;
  bool _accountChanging = false;
  int _profileGeneration = 0;
  int _connectionGeneration = 0;
  Future<BootstrapSession>? _initializing;

  Stream<ChatRoomState> get states async* {
    yield _last;
    yield* _events.stream;
  }

  void _emit(ChatRoomState value) {
    _last = value;
    if (!_events.isClosed) _events.add(value);
  }

  Future<BootstrapSession> initialize() {
    if (_accountChanging) {
      return Future.error(StateError('Account changed. Try again.'));
    }
    final existing = _initializing;
    if (existing != null) return existing;
    final generation = _profileGeneration;
    late final Future<BootstrapSession> pending;
    pending = _initialize().catchError((Object error) {
      if (generation == _profileGeneration &&
          identical(_initializing, pending)) {
        _initializing = null;
      }
      throw error;
    });
    _initializing = pending;
    return pending;
  }

  Future<BootstrapSession> _initialize() async {
    final generation = _profileGeneration;
    const url = String.fromEnvironment('SUPABASE_URL');
    const key = String.fromEnvironment('SUPABASE_ANON_KEY');
    if (url.isEmpty || key.isEmpty) {
      throw StateError(
        'Supply SUPABASE_URL and SUPABASE_ANON_KEY with --dart-define-from-file=config/dev.json.',
      );
    }
    if (!_supabaseInitialized) {
      await _accountStorage.bindLegacyStoredSession();
      _checkInitialization(generation);
      await Supabase.initialize(
        url: url,
        publishableKey: key,
        authOptions: FlutterAuthClientOptions(
          localStorage: SecureAuthStorage(rawSecure),
          pkceAsyncStorage: SecurePkceStorage(rawSecure),
        ),
      );
      _supabaseInitialized = true;
      _checkInitialization(generation);
    }
    client = Supabase.instance.client;
    _authChanges ??= client.auth.onAuthStateChange.listen((event) {
      if (_initialized &&
          !_accountChanging &&
          event.session?.user.id != _profileUserId) {
        _accountChanging = true;
        _profileGeneration++;
        unawaited(disconnect().catchError((Object _) {}));
        onUnexpectedAccountChange?.call();
      }
    });
    _accounts ??= AccountAuthService(
      client,
      projectUrl: url,
      publishableKey: key,
      secure: rawSecure,
    );

    final user = client.auth.currentUser;
    if (user == null || !_accounts!.isAccount) {
      if (user != null) {
        // Never retain legacy email or stray anonymous sessions.
        try {
          await client.auth.signOut(scope: SignOutScope.local);
        } catch (_) {}
      }
      return const BootstrapSession(requiresAccount: true);
    }

    final profile = await _accountStorage.profileFor(user.id);
    _checkInitialization(generation, userId: user.id);
    final profileSecure = profile.secure;
    await crypto.initialize();
    _checkInitialization(generation, userId: user.id);

    var saved = await profileSecure.read(key: 'identity_v1');
    _checkInitialization(generation, userId: user.id);
    if (saved == null) {
      final generated = await crypto.call('generate_identity');
      _checkInitialization(generation, userId: user.id);
      saved = jsonEncode(generated);
      await profileSecure.write(key: 'identity_v1', value: saved);
      _checkInitialization(generation, userId: user.id);
    }
    final data = Map<String, dynamic>.from(jsonDecode(saved) as Map);
    final cachedProfileRaw = await profileSecure.read(key: 'profile_cache_v1');
    final localNickname = await profileSecure.read(key: 'nickname') ?? '';
    _checkInitialization(generation, userId: user.id);

    final localStore = LocalStore(
      profileSecure,
      crypto,
      databaseName: profile.databaseName,
    );
    await localStore.initialize();
    _checkInitialization(generation, userId: user.id);

    _profileSecure = profileSecure;
    _profileUserId = user.id;
    store = localStore;
    _media = EncryptedMediaService(client: client, crypto: crypto);
    identity = data['identity'] as String;
    publicKey = data['public_key'] as String;
    nickname = localNickname;
    _initialized = true;

    // Instant local-first startup: if we have a cached profile for this account,
    // open HomeScreen immediately and refresh profile + KeyPackages in background.
    UserProfile? cachedProfile;
    if (cachedProfileRaw != null) {
      try {
        cachedProfile = UserProfile.fromJson(
          Map<String, dynamic>.from(jsonDecode(cachedProfileRaw) as Map),
        );
      } catch (_) {}
    } else if (localNickname.isNotEmpty) {
      cachedProfile = UserProfile(
        userId: user.id,
        username: localNickname,
        publicKey: publicKey,
      );
    }

    if (cachedProfile != null) {
      myProfile = cachedProfile;
      nickname = cachedProfile.username;
      // Refresh remotely in background without blocking the UI.
      unawaited(_refreshMyProfileInBackground(user.id, generation));
      return BootstrapSession(
        nickname: cachedProfile.username,
        username: cachedProfile.username,
        requiresUsername: false,
      );
    }

    // First login on this device: fetch profile once to see if username already exists.
    UserProfile? loadedProfile;
    try {
      final profileRow = await client
          .from('user_profiles')
          .select(
            'user_id, username, display_name, public_key, username_updated_at, free_username_change_available',
          )
          .eq('user_id', user.id)
          .maybeSingle();
      _checkInitialization(generation, userId: user.id);
      if (profileRow != null) {
        loadedProfile = UserProfile.fromJson(
          Map<String, dynamic>.from(profileRow),
        );
        await _cacheMyProfile(profileSecure, loadedProfile);
        if (loadedProfile.publicKey != publicKey) {
          unawaited(_syncPublicKey(loadedProfile.username));
        }
      }
    } catch (_) {}

    myProfile = loadedProfile;
    if (loadedProfile != null) {
      nickname = loadedProfile.username;
      unawaited(ensureKeyPackages().catchError((Object _) {}));
    }
    return BootstrapSession(
      nickname: loadedProfile?.username,
      username: loadedProfile?.username,
      requiresUsername: loadedProfile == null,
    );
  }

  Future<void> _cacheMyProfile(
    FlutterSecureStorage secureStorage,
    UserProfile profile,
  ) async {
    await secureStorage.write(key: 'nickname', value: profile.username);
    await secureStorage.write(
      key: 'profile_cache_v1',
      value: jsonEncode({
        'user_id': profile.userId,
        'username': profile.username,
        'display_name': profile.displayName,
        'public_key': profile.publicKey,
        if (profile.usernameUpdatedAt != null)
          'username_updated_at': profile.usernameUpdatedAt!
              .toUtc()
              .toIso8601String(),
        'free_username_change_available': profile.freeUsernameChangeAvailable,
      }),
    );
  }

  Future<void> _syncPublicKey(String username) async {
    try {
      await client.rpc(
        'claim_or_update_username',
        params: {'p_username': username, 'p_public_key': publicKey},
      );
    } catch (_) {}
  }

  Future<void> _refreshMyProfileInBackground(
    String userId,
    int generation,
  ) async {
    try {
      final profileRow = await client
          .from('user_profiles')
          .select(
            'user_id, username, display_name, public_key, username_updated_at, free_username_change_available',
          )
          .eq('user_id', userId)
          .maybeSingle();
      if (_accountChanging || generation != _profileGeneration) return;
      if (profileRow != null) {
        final remote = UserProfile.fromJson(
          Map<String, dynamic>.from(profileRow),
        );
        myProfile = remote;
        nickname = remote.username;
        await _cacheMyProfile(secure, remote);
        if (remote.publicKey != publicKey) {
          unawaited(_syncPublicKey(remote.username));
        }
        onDataSynced?.call();
      }
      await ensureKeyPackages();
    } catch (_) {}
  }

  Future<void> prepareAccountChange() async {
    _accountChanging = true;
    _profileGeneration++;
    unawaited(disconnect().catchError((Object _) {}));
    unawaited(_purgeDecryptedMediaCache());
  }

  Future<void> _purgeDecryptedMediaCache() async {
    try {
      final tmp = await getTemporaryDirectory();
      final dir = Directory('${tmp.path}${Platform.pathSeparator}veil_media');
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {}
  }

  Future<BootstrapSession> reloadAccount() async {
    _accountChanging = true;
    final generation = ++_profileGeneration;
    unawaited(disconnect().catchError((Object _) {}));
    if (_initialized) await store.close();
    if (generation != _profileGeneration) {
      throw StateError('Account changed. Try again.');
    }
    _initialized = false;
    _profileSecure = null;
    _profileUserId = null;
    myProfile = null;
    _media = null;
    identity = publicKey = nickname = '';
    _initializing = null;
    _accountChanging = false;
    return initialize();
  }

  void _checkInitialization(int generation, {String? userId}) {
    if (_accountChanging ||
        generation != _profileGeneration ||
        (userId != null && client.auth.currentUser?.id != userId)) {
      throw StateError('Account changed. Try again.');
    }
  }

  void _requireProfile() {
    if (_accountChanging ||
        (_supabaseInitialized &&
            (!_initialized || client.auth.currentUser?.id != _profileUserId))) {
      throw StateError('Sign in to continue.');
    }
  }

  _ProfileOperation _operation({bool withStore = false}) {
    _requireProfile();
    return _ProfileOperation(
      generation: _profileGeneration,
      userId: _profileUserId,
      secure: secure,
      identity: identity,
      publicKey: publicKey,
      nickname: nickname,
      store: withStore ? store : null,
    );
  }

  void _check(_ProfileOperation operation) {
    if (operation.generation != _profileGeneration) {
      throw StateError('Account changed. Try again.');
    }
    _requireProfile();
    if (_supabaseInitialized && operation.userId != _profileUserId) {
      throw StateError('Account changed. Try again.');
    }
  }

  Future<T> _request<T>(
    _ProfileOperation operation,
    PostgrestTransformBuilder<T> query,
  ) async {
    _check(operation);
    final token = client.auth.currentSession?.accessToken;
    final result = await (token == null
        ? query
        : query.setHeader('Authorization', 'Bearer $token'));
    _check(operation);
    return result;
  }

  Future<void> disconnect() async {
    _connectionGeneration++;
    final oldDm = _dm;
    _dm = null;
    _emit(const ChatRoomState());
    await oldDm?.dispose();
  }

  // ---------------------------------------------------------------------------
  // Usernames (unique, lowercase, no @, 30-day cooldown)
  // ---------------------------------------------------------------------------

  static final RegExp usernamePattern = RegExp(r'^[a-z][a-z0-9_]{2,23}$');

  static String normalizeUsername(String raw) => raw.trim().toLowerCase();

  static String? validateUsernameLocal(String raw) {
    final clean = normalizeUsername(raw);
    if (clean.contains('@')) {
      return 'Do not include @ in your username.';
    }
    if (clean.length < 3) {
      return 'Use at least 3 characters.';
    }
    if (clean.length > 24) {
      return 'Use at most 24 characters.';
    }
    if (!usernamePattern.hasMatch(clean)) {
      return 'Start with a letter; use lowercase letters, numbers, or _.';
    }
    return null;
  }

  Future<bool> checkUsernameAvailable(String raw) async {
    final operation = _operation();
    final clean = normalizeUsername(raw);
    if (validateUsernameLocal(clean) != null) return false;
    final res = await _request(
      operation,
      client.rpc('check_username_available', params: {'p_username': clean}),
    );
    return res == true;
  }

  Future<UserProfile> claimOrUpdateUsername(
    String raw, {
    bool isRandom = false,
    String? displayName,
  }) async {
    final operation = _operation();
    final clean = normalizeUsername(raw);
    final localError = validateUsernameLocal(clean);
    if (localError != null) {
      throw FormatException(localError);
    }
    final res = await _request(
      operation,
      client.rpc(
        'claim_or_update_username',
        params: {
          'p_username': clean,
          'p_public_key': operation.publicKey,
          'p_is_random': isRandom,
          if (displayName != null) 'p_display_name': displayName.trim(),
        },
      ),
    );
    final rows = res is List ? res : [res];
    if (rows.isEmpty || rows.first is! Map) {
      throw StateError('Unable to save username. Try again.');
    }
    final profile = UserProfile.fromJson(
      Map<String, dynamic>.from(rows.first as Map),
    );
    await _cacheMyProfile(operation.secure, profile);
    _check(operation);
    myProfile = profile;
    nickname = profile.username;
    _initializing = Future.value(
      BootstrapSession(
        nickname: profile.username,
        username: profile.username,
        requiresUsername: false,
      ),
    );
    unawaited(ensureKeyPackages().catchError((Object _) {}));
    return profile;
  }

  /// Unlimited display name updates (never affects the 30-day username cooldown).
  Future<UserProfile> updateDisplayName(String displayName) async {
    final operation = _operation();
    final clean = displayName.trim();
    if (clean.length > 40) {
      throw FormatException('Name must be 40 characters or fewer.');
    }
    final res = await _request(
      operation,
      client.rpc('update_display_name', params: {'p_display_name': clean}),
    );
    final rows = res is List ? res : [res];
    if (rows.isEmpty || rows.first is! Map) {
      throw StateError('Unable to update display name.');
    }
    final profile = UserProfile.fromJson(
      Map<String, dynamic>.from(rows.first as Map),
    );
    await _cacheMyProfile(operation.secure, profile);
    _check(operation);
    myProfile = profile;
    return profile;
  }

  // ---------------------------------------------------------------------------
  // OpenMLS Single-Use Public KeyPackages
  // ---------------------------------------------------------------------------

  Future<void> ensureKeyPackages({int targetCount = 10}) async {
    final operation = _operation();
    final currentCount =
        (await _request(
              operation,
              client.rpc(
                'count_my_key_packages',
                params: {'p_public_key': operation.publicKey},
              ),
            )
            as int?) ??
        0;
    if (currentCount >= targetCount) return;

    final needed = (targetCount - currentCount).clamp(1, 12);
    var currentIdentity = operation.identity;
    final packages = <String>[];
    for (var i = 0; i < needed; i++) {
      final res = await crypto.call('fresh_key_package', {
        'identity': currentIdentity,
      });
      _check(operation);
      currentIdentity = res['identity'] as String;
      packages.add(res['key_package'] as String);
    }
    // Persist private HPKE keys in encrypted storage BEFORE publishing public packages.
    await operation.secure.write(
      key: 'identity_v1',
      value: jsonEncode({
        'identity': currentIdentity,
        'public_key': operation.publicKey,
      }),
    );
    _check(operation);
    identity = currentIdentity;
    await _request(
      operation,
      client.rpc(
        'publish_key_packages',
        params: {'p_public_key': operation.publicKey, 'p_packages': packages},
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Anonymous Contacts & Username Search
  // ---------------------------------------------------------------------------

  Future<String?> readRecoveryPhrase() =>
      _accounts?.readSavedPhrase() ?? Future.value(null);

  Future<void> saveVerifiedRecoveryPhrase(String phrase) async {
    final auth = _accounts;
    if (auth == null) throw StateError('Sign in to continue.');
    await auth.saveVerifiedPhrase(phrase);
  }

  Future<UserProfile?> findUser(String query) async {
    final operation = _operation();
    final clean = normalizeUsername(query);
    if (validateUsernameLocal(clean) != null) return null;
    final res = await _request(
      operation,
      client.rpc('find_user', params: {'p_query': clean}),
    );
    final rows = res is List ? res : const [];
    if (rows.isEmpty) return null;
    return UserProfile.fromJson(Map<String, dynamic>.from(rows.first as Map));
  }

  /// Live prefix/substring username search sorted with prefix matches first.
  Future<List<UserProfile>> searchUsers(String query) async {
    final operation = _operation();
    final clean = normalizeUsername(query);
    if (clean.isEmpty) return const [];
    final res = await _request(
      operation,
      client.rpc('search_users', params: {'p_query': clean, 'p_limit': 15}),
    );
    final rows = res is List ? res : const [];
    return [
      for (final raw in rows)
        UserProfile.fromJson(Map<String, dynamic>.from(raw as Map)),
    ];
  }

  Future<List<UserProfile>> cachedContacts() async {
    if (!_initialized || _accountChanging) return const [];
    return store.cachedContacts();
  }

  Future<List<UserProfile>> listContacts() async {
    final operation = _operation(withStore: true);
    final contactRows = await _request(
      operation,
      client
          .from('contacts')
          .select('contact_user_id, created_at')
          .eq('owner_id', operation.userId!)
          .order('created_at', ascending: false),
    );
    final ids = [
      for (final r in contactRows) (r as Map)['contact_user_id'] as String,
    ];
    if (ids.isEmpty) {
      await operation.store!.cacheContacts(const []);
      return const [];
    }
    final profiles = await _request(
      operation,
      client
          .from('user_profiles')
          .select('user_id, username, display_name, public_key, username_updated_at')
          .inFilter('user_id', ids),
    );
    final byId = <String, UserProfile>{
      for (final raw in profiles)
        (raw as Map)['user_id'] as String: UserProfile.fromJson(
          Map<String, dynamic>.from(raw),
        ),
    };
    final result = [for (final id in ids) if (byId.containsKey(id)) byId[id]!];
    await operation.store!.cacheContacts(result);
    return result;
  }

  Future<void> addContact(UserProfile user) async {
    final operation = _operation(withStore: true);
    if (user.userId == operation.userId) {
      throw ArgumentError('You cannot add yourself as a contact.');
    }
    await _request(
      operation,
      client.from('contacts').upsert(
        {
          'owner_id': operation.userId,
          'contact_user_id': user.userId,
        },
        onConflict: 'owner_id,contact_user_id',
        ignoreDuplicates: true,
      ),
    );
    // Update encrypted local cache immediately.
    final current = await operation.store!.cachedContacts();
    final updated = [
      user,
      ...current.where((c) => c.userId != user.userId),
    ];
    await operation.store!.cacheContacts(updated);
  }

  Future<void> removeContact(String userId) async {
    final operation = _operation(withStore: true);
    await _request(
      operation,
      client
          .from('contacts')
          .delete()
          .eq('owner_id', operation.userId!)
          .eq('contact_user_id', userId),
    );
    final current = await operation.store!.cachedContacts();
    await operation.store!.cacheContacts(
      current.where((c) => c.userId != userId).toList(),
    );
  }

  // ---------------------------------------------------------------------------
  // 1-on-1 E2E Encrypted DMs (Local-First + Background Sync)
  // ---------------------------------------------------------------------------

  Future<Set<String>> _readIdSet(String key) async {
    if (!_initialized || _accountChanging) return <String>{};
    final raw = await secure.read(key: key);
    if (raw == null || raw.isEmpty) return <String>{};
    try {
      return (jsonDecode(raw) as List).cast<String>().toSet();
    } catch (_) {
      return <String>{};
    }
  }

  Future<void> _writeIdSet(String key, Set<String> ids) async {
    if (!_initialized || _accountChanging) return;
    await secure.write(key: key, value: jsonEncode(ids.toList()));
  }

  Future<bool> togglePinConversation(String conversationId) async {
    final pinned = await _readIdSet('pinned_dms_v1');
    final nowPinned = !pinned.contains(conversationId);
    if (nowPinned) {
      pinned.add(conversationId);
    } else {
      pinned.remove(conversationId);
    }
    await _writeIdSet('pinned_dms_v1', pinned);
    return nowPinned;
  }

  Future<void> deleteConversationLocal(String conversationId) async {
    final operation = _operation(withStore: true);
    if (_dm?.conversation.id == conversationId) {
      await disconnect();
    }
    await operation.store!.deleteConversationLocal(conversationId);
    final pinned = await _readIdSet('pinned_dms_v1');
    if (pinned.remove(conversationId)) {
      await _writeIdSet('pinned_dms_v1', pinned);
    }
    final hidden = await _readIdSet('hidden_dms_v1');
    hidden.add(conversationId);
    await _writeIdSet('hidden_dms_v1', hidden);
  }

  Future<Map<String, DateTime>> _readMuteMap() async {
    if (!_initialized || _accountChanging) return <String, DateTime>{};
    final raw = await secure.read(key: 'muted_dms_v1');
    if (raw == null || raw.isEmpty) return <String, DateTime>{};
    try {
      final map = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      final out = <String, DateTime>{};
      final now = DateTime.now().toUtc();
      for (final entry in map.entries) {
        final dt = DateTime.tryParse(entry.value as String? ?? '')?.toUtc();
        if (dt != null && dt.isAfter(now)) {
          out[entry.key] = dt;
        }
      }
      return out;
    } catch (_) {
      return <String, DateTime>{};
    }
  }

  Future<void> _writeMuteMap(Map<String, DateTime> mutes) async {
    if (!_initialized || _accountChanging) return;
    await secure.write(
      key: 'muted_dms_v1',
      value: jsonEncode({
        for (final entry in mutes.entries)
          entry.key: entry.value.toUtc().toIso8601String(),
      }),
    );
  }

  Future<void> setConversationMute(
    String conversationId,
    DateTime? until,
  ) async {
    final mutes = await _readMuteMap();
    if (until == null) {
      mutes.remove(conversationId);
    } else {
      mutes[conversationId] = until.toUtc();
    }
    await _writeMuteMap(mutes);
  }

  Future<({String? conversationId, int messageCount, DateTime? mutedUntil})>
  getPeerStats(String peerUserId) async {
    if (!_initialized || _accountChanging) {
      return (conversationId: null, messageCount: 0, mutedUntil: null);
    }
    final cached = await store.cachedConversations();
    final match = cached.where((c) => c.peerUserId == peerUserId).firstOrNull;
    if (match == null) {
      return (conversationId: null, messageCount: 0, mutedUntil: null);
    }
    final count = await store.messageCount(match.id);
    final mutes = await _readMuteMap();
    return (
      conversationId: match.id,
      messageCount: count,
      mutedUntil: mutes[match.id],
    );
  }

  void sendDmTyping(bool isTyping) {
    _dm?.sendTyping(isTyping);
  }

  void setDmAppActive(bool active) {
    _dm?.setAppActive(active);
  }

  Future<List<DmConversation>> cachedDmConversations() async {
    if (!_initialized || _accountChanging) return const [];
    final pinned = await _readIdSet('pinned_dms_v1');
    final hidden = await _readIdSet('hidden_dms_v1');
    final mutes = await _readMuteMap();
    final list = (await store.cachedConversations())
        .where((c) => !hidden.contains(c.id))
        .map(
          (c) => c.copyWith(
            pinned: pinned.contains(c.id),
            mutedUntil: mutes[c.id],
            clearMute: mutes[c.id] == null,
          ),
        )
        .toList();
    list.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      return b.sortTime.compareTo(a.sortTime);
    });
    return list;
  }

  Future<DmConversation> openOrCreateDm(UserProfile peer) async {
    final operation = _operation(withStore: true);
    final convId =
        await _request(
              operation,
              client.rpc('get_or_create_dm', params: {'p_peer_id': peer.userId}),
            )
            as String;
    final last = await operation.store!.lastMessage(convId);
    final unread = await operation.store!.unreadCount(convId);
    // Unhide if user opens/restarts a previously deleted chat.
    final hidden = await _readIdSet('hidden_dms_v1');
    if (hidden.remove(convId)) {
      await _writeIdSet('hidden_dms_v1', hidden);
    }
    final pinned = await _readIdSet('pinned_dms_v1');
    final conv = DmConversation(
      id: convId,
      peer: peer,
      createdAt: DateTime.now(),
      lastMessage: last,
      unreadCount: unread,
      pinned: pinned.contains(convId),
    );
    // Persist into encrypted local cache so Chats tab reflects it immediately.
    final existing = await operation.store!.cachedConversations();
    final merged = [conv, ...existing.where((c) => c.id != conv.id)];
    await operation.store!.cacheConversations(merged);
    return conv;
  }

  Future<List<DmConversation>> listDmConversations() async {
    final operation = _operation(withStore: true);
    try {
      await syncPendingDmEnvelopes();
    } catch (_) {}

    final rows = await _request(
      operation,
      client
          .from('dm_conversations')
          .select('id, user_a, user_b, created_at')
          .order('created_at', ascending: false),
    );
    if (rows.isEmpty) {
      await operation.store!.cacheConversations(const []);
      return const [];
    }

    final myId = operation.userId!;
    final peerIds = <String>{};
    for (final raw in rows) {
      final r = raw as Map;
      final a = r['user_a'] as String;
      final b = r['user_b'] as String;
      peerIds.add(a == myId ? b : a);
    }

    final profileRows = await _request(
      operation,
      client
          .from('user_profiles')
          .select('user_id, username, display_name, public_key, username_updated_at')
          .inFilter('user_id', peerIds.toList()),
    );
    final profilesById = <String, UserProfile>{
      for (final raw in profileRows)
        (raw as Map)['user_id'] as String: UserProfile.fromJson(
          Map<String, dynamic>.from(raw),
        ),
    };

    final pinned = await _readIdSet('pinned_dms_v1');
    final hidden = await _readIdSet('hidden_dms_v1');
    final mutes = await _readMuteMap();
    var hiddenChanged = false;

    final conversations = <DmConversation>[];
    for (final raw in rows) {
      final r = raw as Map;
      final convId = r['id'] as String;
      final a = r['user_a'] as String;
      final b = r['user_b'] as String;
      final peerId = a == myId ? b : a;
      final peer =
          profilesById[peerId] ??
          UserProfile(userId: peerId, username: 'user', publicKey: '');
      final last = await operation.store!.lastMessage(convId);
      final unread = await operation.store!.unreadCount(convId);
      if (hidden.contains(convId)) {
        if (unread > 0) {
          hidden.remove(convId);
          hiddenChanged = true;
        } else {
          continue;
        }
      }
      conversations.add(
        DmConversation(
          id: convId,
          peer: peer,
          createdAt:
              DateTime.tryParse(r['created_at'] as String? ?? '') ??
              DateTime.now(),
          lastMessage: last,
          unreadCount: unread,
          pinned: pinned.contains(convId),
          mutedUntil: mutes[convId],
        ),
      );
    }
    if (hiddenChanged) {
      await _writeIdSet('hidden_dms_v1', hidden);
    }

    conversations.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      return b.sortTime.compareTo(a.sortTime);
    });
    await operation.store!.cacheConversations(conversations);
    return conversations;
  }

  Future<void> syncPendingDmEnvelopes() async {
    final operation = _operation(withStore: true);
    final myId = operation.userId!;
    final rows = await _request(
      operation,
      client
          .from('dm_envelopes')
          .select(
            'id, conversation_id, sender_id, envelope_type, ciphertext, created_at',
          )
          .eq('recipient_id', myId)
          .order('created_at', ascending: true)
          .limit(100),
    );
    if (rows.isEmpty) return;

    for (final raw in rows) {
      _check(operation);
      final row = Map<String, dynamic>.from(raw as Map);
      final convId = row['conversation_id'] as String;
      if (_dm?.conversation.id == convId) continue;

      final envelopeId = row['id'] as String;
      final type = row['envelope_type'] as String;
      final ciphertext = row['ciphertext'] as String;
      final state = await operation.store!.state(convId) ?? {};
      var shouldDelete = false;

      try {
        if (type == 'welcome') {
          if (state['group_state'] == null) {
            final joined = await crypto.call('join_group', {
              'identity': identity,
              'welcome': ciphertext,
            });
            state['group_state'] = joined['group_state'];
            state['epoch'] = joined['epoch'];
            await operation.store!.save(convId, state);
          }
          shouldDelete = true;
        } else if (type == 'commit' && state['group_state'] != null) {
          final updated = await crypto.call('process_commit', {
            'group_state': state['group_state'],
            'commit': ciphertext,
          });
          state['group_state'] = updated['group_state'];
          state['epoch'] = updated['epoch'];
          await operation.store!.save(convId, state);
          shouldDelete = true;
        } else if (type == 'message' && state['group_state'] != null) {
          final decrypted = await crypto.call('decrypt_message', {
            'group_state': state['group_state'],
            'ciphertext': ciphertext,
          });
          state['group_state'] = decrypted['group_state'];
          final senderKey = decrypted['sender_key'] as String? ?? '';
          final plaintext = decrypted['plaintext'] as String? ?? '';
          final message = _parseBackgroundDm(
            convId: convId,
            plaintext: plaintext,
            senderKey: senderKey,
            fallbackId: envelopeId,
            fallbackTime:
                DateTime.tryParse(row['created_at'] as String? ?? '') ??
                DateTime.now(),
          );
          await operation.store!.save(convId, state, message: message);
          if (!message.isMine) {
            await operation.store!.incrementUnread(convId);
          }
          shouldDelete = true;
        }
      } catch (_) {
        if (state['group_state'] != null || type == 'welcome') {
          shouldDelete = true;
        }
      }

      if (shouldDelete) {
        try {
          await client.from('dm_envelopes').delete().eq('id', envelopeId);
        } catch (_) {}
      }
    }
  }

  ChatMessage _parseBackgroundDm({
    required String convId,
    required String plaintext,
    required String senderKey,
    required String fallbackId,
    required DateTime fallbackTime,
  }) {
    final map = PayloadCodec.decodeFromDecryption(plaintext);
    if (map != null) {
      final id = (map['id'] as String?)?.trim();
      final rawAtt = map['attachment'];
      return ChatMessage(
        id: (id != null && id.isNotEmpty) ? id : fallbackId,
        roomId: convId,
        senderKey: senderKey,
        nickname: (map['sender'] as String?)?.trim() ?? 'contact',
        text: (map['text'] as String?) ?? '',
        sentAt:
            DateTime.tryParse(map['ts'] as String? ?? '')?.toLocal() ??
            fallbackTime.toLocal(),
        isMine: senderKey == publicKey,
        attachment: rawAtt is Map
            ? MessageAttachment.fromJson(Map<String, dynamic>.from(rawAtt))
            : null,
      );
    }
    return ChatMessage(
      id: fallbackId,
      roomId: convId,
      senderKey: senderKey,
      nickname: 'contact',
      text: plaintext,
      sentAt: fallbackTime.toLocal(),
      isMine: senderKey == publicKey,
    );
  }

  Future<void> connectDm(DmConversation conversation) async {
    final operation = _operation(withStore: true);
    final generation = ++_connectionGeneration;
    final previousDm = _dm;
    _dm = null;

    // Emit local SQLCipher history immediately before touching the network.
    final history = await operation.store!.history(conversation.id);
    if (generation != _connectionGeneration) return;
    _check(operation);
    _emit(
      ChatRoomState(
        messages: history,
        ready: true,
        status: 'End-to-end encrypted',
      ),
    );
    await previousDm?.dispose();
    if (generation != _connectionGeneration) return;
    _check(operation);

    final next = DmChatService(
      client: client,
      crypto: crypto,
      store: operation.store!,
      conversation: conversation,
      myUserId: operation.userId!,
      myUsername: myProfile?.username ?? operation.nickname,
      identity: identity,
      publicKey: operation.publicKey,
      onIncomingMessage: (message) {
        if (generation == _connectionGeneration &&
            operation.generation == _profileGeneration &&
            !_accountChanging) {
          onIncomingDmMessage?.call(conversation, message);
        }
      },
      emit: (state) {
        if (generation == _connectionGeneration &&
            operation.generation == _profileGeneration &&
            !_accountChanging) {
          _emit(state);
        }
      },
    );
    _dm = next;
    try {
      await next.connect();
    } catch (_) {
      if (identical(_dm, next)) _dm = null;
      await next.dispose();
      rethrow;
    }
    if (generation != _connectionGeneration) await next.dispose();
    _check(operation);
  }

  Future<void> sendDmMessage({
    String text = '',
    MessageAttachment? attachment,
    String? messageId,
    ChatMessage? replyTo,
  }) async {
    final operation = _operation();
    final dm = _dm;
    if (dm == null) throw StateError('No chat connected');
    await dm.send(
      text: text,
      attachment: attachment,
      messageId: messageId,
      replyTo: replyTo,
    );
    _check(operation);
  }

  Future<void> toggleDmReaction(String messageId, String emoji) async {
    final dm = _dm;
    if (dm == null) return;
    await dm.toggleReaction(messageId, emoji);
  }

  Future<void> toggleDmPinMessage(String messageId) async {
    final dm = _dm;
    if (dm == null) return;
    await dm.togglePinMessage(messageId);
  }

  Future<void> deleteDmMessage(String messageId) async {
    final dm = _dm;
    if (dm == null) return;
    await dm.deleteMessageLocal(messageId);
  }

  Future<void> deleteDmMessagesBatch(Iterable<String> messageIds) async {
    final dm = _dm;
    if (dm == null) return;
    for (final id in messageIds) {
      await dm.deleteMessageLocal(id);
    }
  }

  Future<void> deleteDmMessagesForEveryoneBatch(
    Iterable<String> messageIds,
  ) async {
    final dm = _dm;
    if (dm == null) return;
    for (final id in messageIds) {
      await dm.deleteMessageForEveryone(id);
    }
  }

  Future<bool> isUserBlocked(String peerUserId) async {
    final operation = _operation();
    final rows = await _request(
      operation,
      client
          .from('blocked_users')
          .select('blocked_id')
          .eq('blocker_id', operation.userId!)
          .eq('blocked_id', peerUserId)
          .limit(1),
    );
    return rows.isNotEmpty;
  }

  Future<void> blockUser(String peerUserId) async {
    final operation = _operation();
    await _request(
      operation,
      client.from('blocked_users').upsert({
        'blocker_id': operation.userId!,
        'blocked_id': peerUserId,
      }),
    );
  }

  Future<void> unblockUser(String peerUserId) async {
    final operation = _operation();
    await _request(
      operation,
      client
          .from('blocked_users')
          .delete()
          .eq('blocker_id', operation.userId!)
          .eq('blocked_id', peerUserId),
    );
  }

  Future<void> reportUser({
    required String reportedUserId,
    required String reason,
    String details = '',
  }) async {
    final operation = _operation();
    await _request(
      operation,
      client.from('abuse_reports').insert({
        'reporter_id': operation.userId!,
        'reported_user_id': reportedUserId,
        'reason': reason.trim(),
        'details': details.trim(),
      }),
    );
  }

  Future<void> sendEncryptedVoiceNote({
    required String conversationId,
    required Uint8List audioBytes,
    required int durationMs,
    ChatMessage? replyTo,
  }) async {
    final operation = _operation();
    final media = _media;
    final dm = _dm;
    if (media == null || dm == null) {
      throw StateError('Connect to this chat before sending a voice note.');
    }
    final filename = 'voice_${DateTime.now().millisecondsSinceEpoch}.m4a';
    final uploaded = await media.encryptAndUpload(
      conversationId: conversationId,
      bytes: audioBytes,
      filename: filename,
      mimeType: 'audio/mp4',
    );
    final withDuration = MessageAttachment(
      id: uploaded.id,
      storagePath: uploaded.storagePath,
      key: uploaded.key,
      sha256: uploaded.sha256,
      filename: uploaded.filename,
      mimeType: uploaded.mimeType,
      sizeBytes: uploaded.sizeBytes,
      durationMs: durationMs,
    );
    await dm.send(attachment: withDuration, replyTo: replyTo);
    _check(operation);
  }

  /// Registers or clears a device push token in `public.device_push_tokens`
  /// for zero-metadata wakeup notifications.
  Future<void> registerDevicePushToken({
    required String platform,
    required String token,
  }) async {
    final operation = _operation();
    final clean = token.trim();
    if (clean.isEmpty) return;
    await _request(
      operation,
      client.from('device_push_tokens').upsert(
        {
          'user_id': operation.userId!,
          'platform': platform,
          'token': clean,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        },
        onConflict: 'user_id,token',
      ),
    );
  }

  Future<void> clearDevicePushTokens() async {
    final operation = _operation();
    await _request(
      operation,
      client
          .from('device_push_tokens')
          .delete()
          .eq('user_id', operation.userId!),
    );
  }

  Future<int> getDisappearingSeconds(String conversationId) async {
    if (!_initialized || _accountChanging) return 0;
    return store.getDisappearingSeconds(conversationId);
  }

  Future<void> setDisappearingSeconds(String conversationId, int seconds) async {
    if (!_initialized || _accountChanging) return;
    await store.setDisappearingSeconds(conversationId, seconds);
  }

  Future<bool> isSafetyKeyVerified(String userId, String publicKey) async {
    if (!_initialized || _accountChanging) return false;
    return store.isSafetyKeyVerified(userId, publicKey);
  }

  Future<void> markSafetyKeyVerified(String userId, String publicKey) async {
    if (!_initialized || _accountChanging) return;
    await store.markSafetyKeyVerified(userId, publicKey);
  }

  Future<MessageAttachment> encryptAndUploadMedia({
    required String conversationId,
    required Uint8List bytes,
    required String filename,
    required String mimeType,
  }) async {
    final operation = _operation();
    final media = _media;
    if (media == null) throw StateError('Sign in to send files.');
    final attachment = await media.encryptAndUpload(
      conversationId: conversationId,
      bytes: bytes,
      filename: filename,
      mimeType: mimeType,
    );
    _check(operation);
    return attachment;
  }

  Future<File> downloadAndDecryptMedia({
    required String conversationId,
    required MessageAttachment attachment,
  }) async {
    final operation = _operation();
    final media = _media;
    if (media == null) throw StateError('Sign in to open files.');
    final file = await media.downloadAndDecrypt(
      conversationId: conversationId,
      attachment: attachment,
    );
    _check(operation);
    return file;
  }

  Future<void> dispose() async {
    _accountChanging = true;
    _profileGeneration++;
    await _authChanges?.cancel();
    await disconnect();
    if (_initialized) await store.close();
    await _events.close();
  }
}
