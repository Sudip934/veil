import 'dart:convert';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:veil/models/chat_models.dart';
import 'package:veil/services/crypto_service.dart';
import 'package:veil/services/local_store.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('native Rust and SQLCipher survive encrypted cache reopen', (
    tester,
  ) async {
    final crypto = CryptoService();
    await crypto.initialize();
    final generated = await crypto.call('generate_identity');
    final group = await crypto.call('create_mls_group', {
      'identity': generated['identity'],
      'room_id': 'c9385411-c4fe-47af-a56c-d9f65b166b91',
    });
    const secure = FlutterSecureStorage(
      aOptions: AndroidOptions(encryptedSharedPreferences: true),
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.first_unlock_this_device,
      ),
    );
    final first = LocalStore(secure, crypto);
    await first.initialize();
    const room = 'c9385411-c4fe-47af-a56c-d9f65b166b91';
    final message = ChatMessage(
      id: '4ae62ad4-142c-48de-9e5c-4e331367b85b',
      roomId: room,
      senderKey: generated['public_key'] as String,
      nickname: 'Smoke test',
      text: 'Native cache test: नमस्ते 🔐',
      sentAt: DateTime.utc(2026, 11, 26),
      isMine: true,
    );
    await first.save(room, {
      'group_state': group['group_state'],
      'epoch': 0,
    }, message: message);
    await first.close();

    final directory = await getApplicationSupportDirectory();
    final file = File(p.join(directory.path, 'veil.db'));
    final header = await file.open();
    final prefix = await header.read(16);
    await header.close();
    expect(
      base64Encode(prefix) !=
          base64Encode(utf8.encode('SQLite format 3\u0000')),
      isTrue,
      reason: 'The cache must not have a plaintext SQLite header',
    );

    final unauthenticated = sqlite3.open(file.path);
    try {
      expect(
        () => unauthenticated.select('SELECT count(*) FROM sqlite_master'),
        throwsA(isA<SqliteException>()),
      );
    } finally {
      unauthenticated.dispose();
    }
    final wrongKey = sqlite3.open(file.path);
    try {
      wrongKey.execute("PRAGMA key = 'incorrect-test-key'");
      expect(
        () => wrongKey.select('SELECT count(*) FROM sqlite_master'),
        throwsA(isA<SqliteException>()),
      );
    } finally {
      wrongKey.dispose();
    }

    final reopened = LocalStore(secure, crypto);
    await reopened.initialize();
    try {
      final saved = await reopened.state(room);
      expect(saved?['group_state'] == group['group_state'], isTrue);
      final messages = await reopened.history(room);
      expect(messages.length, 1);
      expect(messages.single.text, message.text);
      final info = await crypto.call('members', {
        'group_state': saved!['group_state'],
      });
      expect(info['group_id'], room);
      expect(info['own_key'] == generated['public_key'], isTrue);
    } finally {
      await reopened.close();
    }
  });
}
