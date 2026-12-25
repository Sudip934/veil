import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/open.dart';
import 'package:sqlcipher_flutter_libs/sqlcipher_flutter_libs.dart';
import '../models/chat_models.dart';
import 'crypto_service.dart';

class _CacheDatabase extends GeneratedDatabase {
  _CacheDatabase(super.executor);
  @override
  int get schemaVersion => 4;
  @override
  Iterable<TableInfo<Table, Object?>> get allTables => const [];
  @override
  List<DatabaseSchemaEntity> get allSchemaEntities => const [];
  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await customStatement(
        'CREATE TABLE room_state (room_id TEXT PRIMARY KEY, state TEXT NOT NULL)',
      );
      await customStatement(
        'CREATE TABLE messages (id TEXT NOT NULL, room_id TEXT NOT NULL, body TEXT NOT NULL, sent_at TEXT NOT NULL, PRIMARY KEY(room_id, id))',
      );
      await customStatement(
        'CREATE INDEX messages_room_time ON messages(room_id, sent_at)',
      );
      await customStatement(
        'CREATE TABLE message_buckets (room_id TEXT NOT NULL, bucket_id INTEGER NOT NULL, msg_count INTEGER NOT NULL, first_sent_at TEXT NOT NULL, last_sent_at TEXT NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(room_id, bucket_id))',
      );
      await customStatement(
        'CREATE INDEX message_buckets_room_time ON message_buckets(room_id, last_sent_at)',
      );
      await customStatement(
        'CREATE TABLE dm_unread (room_id TEXT PRIMARY KEY, unread_count INTEGER NOT NULL DEFAULT 0)',
      );
      await customStatement(
        'CREATE TABLE cached_conversations (id TEXT PRIMARY KEY, peer_json TEXT NOT NULL, created_at TEXT NOT NULL)',
      );
      await customStatement(
        'CREATE TABLE cached_contacts (user_id TEXT PRIMARY KEY, profile_json TEXT NOT NULL, sort_order INTEGER NOT NULL)',
      );
    },
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        await customStatement(
          'CREATE TABLE IF NOT EXISTS dm_unread (room_id TEXT PRIMARY KEY, unread_count INTEGER NOT NULL DEFAULT 0)',
        );
      }
      if (from < 3) {
        await customStatement(
          'CREATE TABLE IF NOT EXISTS cached_conversations (id TEXT PRIMARY KEY, peer_json TEXT NOT NULL, created_at TEXT NOT NULL)',
        );
        await customStatement(
          'CREATE TABLE IF NOT EXISTS cached_contacts (user_id TEXT PRIMARY KEY, profile_json TEXT NOT NULL, sort_order INTEGER NOT NULL)',
        );
      }
      if (from < 4) {
        await customStatement(
          'CREATE TABLE IF NOT EXISTS message_buckets (room_id TEXT NOT NULL, bucket_id INTEGER NOT NULL, msg_count INTEGER NOT NULL, first_sent_at TEXT NOT NULL, last_sent_at TEXT NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(room_id, bucket_id))',
        );
        await customStatement(
          'CREATE INDEX IF NOT EXISTS message_buckets_room_time ON message_buckets(room_id, last_sent_at)',
        );
      }
    },
  );
}

class LocalStore {
  LocalStore(this.secure, this.crypto, {this.databaseName = 'veil.db'}) {
    if (!RegExp(r'^[a-zA-Z0-9_-]+\.db$').hasMatch(databaseName)) {
      throw ArgumentError('Use a local database filename.');
    }
  }
  final FlutterSecureStorage secure;
  final CryptoService crypto;
  final String databaseName;
  late _CacheDatabase _db;

  Future<void> initialize() async {
    if (Platform.isAndroid) {
      await applyWorkaroundToOpenSqlCipherOnOldAndroidVersions();
      open.overrideFor(
        OperatingSystem.android,
        () => DynamicLibrary.open('libsqlcipher.so'),
      );
    } else if (Platform.isIOS) {
      open.overrideFor(OperatingSystem.iOS, DynamicLibrary.process);
    } else {
      throw UnsupportedError(
        'This build packages SQLCipher for Android and iOS only.',
      );
    }
    var key = await secure.read(key: 'cache_key_v1');
    if (key == null) {
      key = await crypto.random(32);
      await secure.write(key: 'cache_key_v1', value: key);
    }
    final hex = base64Decode(
      key,
    ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final directory = await getApplicationSupportDirectory();
    _db = _CacheDatabase(
      NativeDatabase(
        File(p.join(directory.path, databaseName)),
        setup: (db) {
          // PRAGMA key silently succeeds on ordinary SQLite. Refuse that fallback.
          if (db.select('PRAGMA cipher_version').isEmpty) {
            throw StateError(
              'SQLCipher unavailable; refusing to create plaintext cache.',
            );
          }
          db.execute('PRAGMA key = "x\'$hex\'"');
          db.execute('PRAGMA cipher_memory_security = ON');
          db.execute('PRAGMA secure_delete = ON');
          db.execute('SELECT count(*) FROM sqlite_master');
        },
      ),
    );
    await _db.customSelect('SELECT 1').get();
  }

  Future<Map<String, dynamic>?> state(String roomId) async {
    final rows = await _db
        .customSelect(
          'SELECT state FROM room_state WHERE room_id = ?',
          variables: [Variable.withString(roomId)],
        )
        .get();
    return rows.isEmpty
        ? null
        : Map<String, dynamic>.from(
            jsonDecode(rows.first.read<String>('state')) as Map,
          );
  }

  /// Number of consecutive messages packed into one gzip-compressed BLOB bucket.
  static const int bucketSize = 32;

  Uint8List _encodeBucket(List<Map<String, dynamic>> items) =>
      Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(items))));

  List<ChatMessage> _decodeBucket(Uint8List blob) {
    try {
      final raw = jsonDecode(utf8.decode(gzip.decode(blob)));
      if (raw is List) {
        return [
          for (final item in raw)
            if (item is Map)
              ChatMessage.fromJson(Map<String, dynamic>.from(item)),
        ];
      }
    } catch (_) {}
    return const [];
  }

  /// Packs the oldest [bucketSize] consecutive messages in [roomId] into a
  /// single gzip-compressed BLOB row in `message_buckets` whenever the active
  /// tail reaches [bucketSize].
  Future<void> _compactRoomLocked(String roomId) async {
    final countRows = await _db
        .customSelect(
          'SELECT COUNT(*) AS cnt FROM messages WHERE room_id = ?',
          variables: [Variable.withString(roomId)],
        )
        .get();
    final tailCount = countRows.isEmpty ? 0 : countRows.first.read<int>('cnt');
    if (tailCount < bucketSize) return;

    final oldestRows = await _db
        .customSelect(
          'SELECT id, body, sent_at FROM messages WHERE room_id = ? ORDER BY sent_at ASC LIMIT ?',
          variables: [
            Variable.withString(roomId),
            Variable.withInt(bucketSize),
          ],
        )
        .get();
    if (oldestRows.length < bucketSize) return;

    final ids = <String>[];
    final items = <Map<String, dynamic>>[];
    for (final r in oldestRows) {
      ids.add(r.read<String>('id'));
      items.add(
        Map<String, dynamic>.from(jsonDecode(r.read<String>('body')) as Map),
      );
    }
    final firstSentAt = oldestRows.first.read<String>('sent_at');
    final lastSentAt = oldestRows.last.read<String>('sent_at');

    final maxRows = await _db
        .customSelect(
          'SELECT COALESCE(MAX(bucket_id), 0) AS max_id FROM message_buckets WHERE room_id = ?',
          variables: [Variable.withString(roomId)],
        )
        .get();
    final nextBucketId =
        (maxRows.isEmpty ? 0 : maxRows.first.read<int>('max_id')) + 1;

    await _db.customStatement(
      'INSERT INTO message_buckets(room_id, bucket_id, msg_count, first_sent_at, last_sent_at, payload) '
      'VALUES (?, ?, ?, ?, ?, ?)',
      [
        roomId,
        nextBucketId,
        items.length,
        firstSentAt,
        lastSentAt,
        _encodeBucket(items),
      ],
    );
    for (final id in ids) {
      await _db.customStatement(
        'DELETE FROM messages WHERE room_id = ? AND id = ?',
        [roomId, id],
      );
    }
  }

  Future<List<ChatMessage>> history(String roomId) async {
    final tailRows = await _db
        .customSelect(
          'SELECT body FROM (SELECT body, sent_at FROM messages WHERE room_id = ? ORDER BY sent_at DESC LIMIT 500) ORDER BY sent_at ASC',
          variables: [Variable.withString(roomId)],
        )
        .get();
    final tail = tailRows
        .map(
          (r) => ChatMessage.fromJson(
            Map<String, dynamic>.from(
              jsonDecode(r.read<String>('body')) as Map,
            ),
          ),
        )
        .toList();

    final remaining = 500 - tail.length;
    if (remaining <= 0) return tail;

    final maxBuckets = (remaining / bucketSize).ceil() + 1;
    final bucketRows = await _db
        .customSelect(
          'SELECT payload FROM (SELECT payload, last_sent_at FROM message_buckets WHERE room_id = ? ORDER BY last_sent_at DESC LIMIT ?) ORDER BY last_sent_at ASC',
          variables: [
            Variable.withString(roomId),
            Variable.withInt(maxBuckets),
          ],
        )
        .get();

    final fromBuckets = <ChatMessage>[];
    for (final row in bucketRows) {
      fromBuckets.addAll(_decodeBucket(row.read<Uint8List>('payload')));
    }
    final combined = [...fromBuckets, ...tail];
    if (combined.length > 500) {
      return combined.sublist(combined.length - 500);
    }
    return combined;
  }

  Future<void> save(
    String roomId,
    Map<String, dynamic> state, {
    ChatMessage? message,
  }) => _db.transaction(() async {
    await _db.customStatement(
      'INSERT OR REPLACE INTO room_state(room_id, state) VALUES (?, ?)',
      [roomId, jsonEncode(state)],
    );
    if (message != null) {
      await _db.customStatement(
        'INSERT OR REPLACE INTO messages(id,room_id,body,sent_at) VALUES (?,?,?,?)',
        [
          message.id,
          roomId,
          jsonEncode(message.toJson()),
          message.sentAt.toUtc().toIso8601String(),
        ],
      );
      await _compactRoomLocked(roomId);
    }
  });

  Future<void> updateMessages(String roomId, List<ChatMessage> updated) =>
      _db.transaction(() async {
        for (final message in updated) {
          await _updateMessageInTx(message);
        }
      });

  Future<void> deleteConversationLocal(String roomId) =>
      _db.transaction(() async {
        await _db.customStatement(
          'DELETE FROM messages WHERE room_id = ?',
          [roomId],
        );
        await _db.customStatement(
          'DELETE FROM message_buckets WHERE room_id = ?',
          [roomId],
        );
        await _db.customStatement(
          'DELETE FROM dm_unread WHERE room_id = ?',
          [roomId],
        );
        await _db.customStatement(
          'DELETE FROM cached_conversations WHERE id = ?',
          [roomId],
        );
      });

  Future<int> messageCount(String roomId) async {
    final tailRows = await _db
        .customSelect(
          'SELECT COUNT(*) AS cnt FROM messages WHERE room_id = ?',
          variables: [Variable.withString(roomId)],
        )
        .get();
    final bucketRows = await _db
        .customSelect(
          'SELECT COALESCE(SUM(msg_count), 0) AS cnt FROM message_buckets WHERE room_id = ?',
          variables: [Variable.withString(roomId)],
        )
        .get();
    final tail = tailRows.isEmpty ? 0 : tailRows.first.read<int>('cnt');
    final bucketed =
        bucketRows.isEmpty ? 0 : bucketRows.first.read<int>('cnt');
    return tail + bucketed;
  }

  Future<ChatMessage?> lastMessage(String roomId) async {
    final rows = await _db
        .customSelect(
          'SELECT body FROM messages WHERE room_id = ? ORDER BY sent_at DESC LIMIT 1',
          variables: [Variable.withString(roomId)],
        )
        .get();
    if (rows.isNotEmpty) {
      return ChatMessage.fromJson(
        Map<String, dynamic>.from(
          jsonDecode(rows.first.read<String>('body')) as Map,
        ),
      );
    }
    final bucketRows = await _db
        .customSelect(
          'SELECT payload FROM message_buckets WHERE room_id = ? ORDER BY last_sent_at DESC LIMIT 1',
          variables: [Variable.withString(roomId)],
        )
        .get();
    if (bucketRows.isEmpty) return null;
    final items = _decodeBucket(bucketRows.first.read<Uint8List>('payload'));
    return items.isEmpty ? null : items.last;
  }

  Future<int> unreadCount(String roomId) async {
    final rows = await _db
        .customSelect(
          'SELECT unread_count FROM dm_unread WHERE room_id = ?',
          variables: [Variable.withString(roomId)],
        )
        .get();
    return rows.isEmpty ? 0 : rows.first.read<int>('unread_count');
  }

  Future<void> setUnreadCount(String roomId, int count) => _db.customStatement(
    'INSERT OR REPLACE INTO dm_unread(room_id, unread_count) VALUES (?, ?)',
    [roomId, count < 0 ? 0 : count],
  );

  Future<void> incrementUnread(String roomId) => _db.customStatement(
    'INSERT INTO dm_unread(room_id, unread_count) VALUES (?, 1) '
    'ON CONFLICT(room_id) DO UPDATE SET unread_count = unread_count + 1',
    [roomId],
  );

  /// Local-first encrypted cache of DM conversations for instant UI startup.
  Future<void> cacheConversations(List<DmConversation> conversations) =>
      _db.transaction(() async {
        await _db.customStatement('DELETE FROM cached_conversations');
        for (final conv in conversations) {
          await _db.customStatement(
            'INSERT OR REPLACE INTO cached_conversations(id, peer_json, created_at) VALUES (?, ?, ?)',
            [
              conv.id,
              jsonEncode({
                'user_id': conv.peer.userId,
                'username': conv.peer.username,
                'display_name': conv.peer.displayName,
                'public_key': conv.peer.publicKey,
                if (conv.peer.usernameUpdatedAt != null)
                  'username_updated_at': conv.peer.usernameUpdatedAt!
                      .toUtc()
                      .toIso8601String(),
              }),
              conv.createdAt.toUtc().toIso8601String(),
            ],
          );
        }
      });

  Future<List<DmConversation>> cachedConversations() async {
    final rows = await _db
        .customSelect(
          'SELECT id, peer_json, created_at FROM cached_conversations',
        )
        .get();
    final list = <DmConversation>[];
    for (final row in rows) {
      final id = row.read<String>('id');
      final peer = UserProfile.fromJson(
        Map<String, dynamic>.from(
          jsonDecode(row.read<String>('peer_json')) as Map,
        ),
      );
      final createdAt =
          DateTime.tryParse(row.read<String>('created_at')) ?? DateTime.now();
      final last = await lastMessage(id);
      final unread = await unreadCount(id);
      list.add(
        DmConversation(
          id: id,
          peer: peer,
          createdAt: createdAt,
          lastMessage: last,
          unreadCount: unread,
        ),
      );
    }
    list.sort((a, b) => b.sortTime.compareTo(a.sortTime));
    return list;
  }

  /// Local-first encrypted cache of saved contacts for instant UI rendering.
  Future<void> cacheContacts(List<UserProfile> contacts) =>
      _db.transaction(() async {
        await _db.customStatement('DELETE FROM cached_contacts');
        for (var i = 0; i < contacts.length; i++) {
          final c = contacts[i];
          await _db.customStatement(
            'INSERT OR REPLACE INTO cached_contacts(user_id, profile_json, sort_order) VALUES (?, ?, ?)',
            [
              c.userId,
              jsonEncode({
                'user_id': c.userId,
                'username': c.username,
                'display_name': c.displayName,
                'public_key': c.publicKey,
                if (c.usernameUpdatedAt != null)
                  'username_updated_at': c.usernameUpdatedAt!
                      .toUtc()
                      .toIso8601String(),
              }),
              i,
            ],
          );
        }
      });

  Future<List<UserProfile>> cachedContacts() async {
    final rows = await _db
        .customSelect(
          'SELECT profile_json FROM cached_contacts ORDER BY sort_order ASC',
        )
        .get();
    return rows
        .map(
          (r) => UserProfile.fromJson(
            Map<String, dynamic>.from(
              jsonDecode(r.read<String>('profile_json')) as Map,
            ),
          ),
        )
        .toList();
  }

  Future<void> _updateMessageInTx(ChatMessage message) async {
    final existsInTail = await _db
        .customSelect(
          'SELECT 1 FROM messages WHERE room_id = ? AND id = ?',
          variables: [
            Variable.withString(message.roomId),
            Variable.withString(message.id),
          ],
        )
        .get();
    if (existsInTail.isNotEmpty) {
      await _db.customStatement(
        'UPDATE messages SET body = ?, sent_at = ? WHERE room_id = ? AND id = ?',
        [
          jsonEncode(message.toJson()),
          message.sentAt.toUtc().toIso8601String(),
          message.roomId,
          message.id,
        ],
      );
      return;
    }

    final sentIso = message.sentAt.toUtc().toIso8601String();
    final buckets = await _db
        .customSelect(
          'SELECT bucket_id, payload FROM message_buckets WHERE room_id = ? AND first_sent_at <= ? AND last_sent_at >= ?',
          variables: [
            Variable.withString(message.roomId),
            Variable.withString(sentIso),
            Variable.withString(sentIso),
          ],
        )
        .get();
    for (final row in buckets) {
      final bucketId = row.read<int>('bucket_id');
      final items = _decodeBucket(row.read<Uint8List>('payload'));
      final idx = items.indexWhere((m) => m.id == message.id);
      if (idx >= 0) {
        final next = [
          for (var i = 0; i < items.length; i++)
            (i == idx ? message : items[i]).toJson(),
        ];
        await _db.customStatement(
          'UPDATE message_buckets SET payload = ? WHERE room_id = ? AND bucket_id = ?',
          [_encodeBucket(next), message.roomId, bucketId],
        );
        return;
      }
    }

    await _db.customStatement(
      'INSERT OR REPLACE INTO messages(id,room_id,body,sent_at) VALUES (?,?,?,?)',
      [
        message.id,
        message.roomId,
        jsonEncode(message.toJson()),
        sentIso,
      ],
    );
  }

  Future<void> updateMessage(ChatMessage message) =>
      _db.transaction(() => _updateMessageInTx(message));

  Future<void> deleteMessage(String roomId, String messageId) =>
      _db.transaction(() async {
        await _db.customStatement(
          'DELETE FROM messages WHERE room_id = ? AND id = ?',
          [roomId, messageId],
        );
        final buckets = await _db
            .customSelect(
              'SELECT bucket_id, payload FROM message_buckets WHERE room_id = ?',
              variables: [Variable.withString(roomId)],
            )
            .get();
        for (final row in buckets) {
          final bucketId = row.read<int>('bucket_id');
          final items = _decodeBucket(row.read<Uint8List>('payload'));
          final remaining = items.where((m) => m.id != messageId).toList();
          if (remaining.length != items.length) {
            if (remaining.isEmpty) {
              await _db.customStatement(
                'DELETE FROM message_buckets WHERE room_id = ? AND bucket_id = ?',
                [roomId, bucketId],
              );
            } else {
              await _db.customStatement(
                'UPDATE message_buckets SET msg_count = ?, first_sent_at = ?, last_sent_at = ?, payload = ? '
                'WHERE room_id = ? AND bucket_id = ?',
                [
                  remaining.length,
                  remaining.first.sentAt.toUtc().toIso8601String(),
                  remaining.last.sentAt.toUtc().toIso8601String(),
                  _encodeBucket([for (final m in remaining) m.toJson()]),
                  roomId,
                  bucketId,
                ],
              );
            }
            return;
          }
        }
      });

  Future<int> getDisappearingSeconds(String roomId) async {
    final s = await state(roomId);
    final raw = s?['disappearing_seconds'];
    return raw is num ? raw.toInt() : 0;
  }

  Future<void> setDisappearingSeconds(String roomId, int seconds) async {
    final current = await state(roomId) ?? <String, dynamic>{};
    if (seconds <= 0) {
      current.remove('disappearing_seconds');
    } else {
      current['disappearing_seconds'] = seconds;
    }
    await save(roomId, current);
  }

  Future<bool> isSafetyKeyVerified(String userId, String publicKey) async {
    final clean = publicKey.trim();
    if (clean.isEmpty) return false;
    final s = await state('verified_keys');
    return s?[userId] == clean;
  }

  Future<void> markSafetyKeyVerified(String userId, String publicKey) async {
    final clean = publicKey.trim();
    if (clean.isEmpty) return;
    final current = await state('verified_keys') ?? <String, dynamic>{};
    current[userId] = clean;
    await save('verified_keys', current);
  }

  Future<void> close() => _db.close();
}
