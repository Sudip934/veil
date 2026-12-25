import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil/services/account_storage.dart';
import 'package:veil/services/crypto_service.dart';
import 'package:veil/services/local_store.dart';

const _alice = '00000000-0000-4000-8000-000000000001';
const _bob = '00000000-0000-4000-8000-000000000002';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const raw = FlutterSecureStorage();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test(
    'incoming email links cannot adopt the previous device profile',
    () async {
      FlutterSecureStorage.setMockInitialValues({
        'identity_v1': 'alice-private-identity',
        'supabase_session': jsonEncode({
          'user': {'id': _alice},
        }),
      });
      final accounts = AccountStorage(raw);
      await accounts.bindLegacyStoredSession();
      await raw.write(
        key: 'supabase_session',
        value: jsonEncode({
          'user': {'id': _bob},
        }),
      );
      await accounts.bindLegacyProfile(_bob);
      expect((await accounts.profileFor(_alice)).usesLegacyProfile, isTrue);
      expect(
        await (await accounts.profileFor(_bob)).secure.read(key: 'identity_v1'),
        isNull,
      );
    },
  );

  test('malformed persisted sessions leave legacy data orphaned', () async {
    FlutterSecureStorage.setMockInitialValues({
      'identity_v1': 'unowned-private-identity',
      'supabase_session': '{malformed',
    });
    final accounts = AccountStorage(raw);
    await accounts.bindLegacyStoredSession();
    await accounts.bindLegacyProfile(_bob);
    expect((await accounts.profileFor(_bob)).usesLegacyProfile, isFalse);
    expect(await raw.read(key: 'identity_v1'), 'unowned-private-identity');
  });

  test(
    'the existing authenticated device keeps its original encrypted profile',
    () async {
      FlutterSecureStorage.setMockInitialValues({
        'identity_v1': 'alice-private-identity',
        'nickname': 'Local Alice',
        'cache_key_v1': 'alice-cache-key',
        'room_key_room': 'alice-room-secret',
      });
      final accounts = AccountStorage(raw);
      await accounts.bindLegacyProfile(_alice);
      final alice = await accounts.profileFor(_alice);
      final bob = await accounts.profileFor(_bob);
      expect(alice.usesLegacyProfile, isTrue);
      expect(alice.databaseName, 'veil.db');
      expect(await alice.secure.read(key: 'nickname'), 'Local Alice');
      expect(await bob.secure.read(key: 'identity_v1'), isNull);
      expect(await bob.secure.read(key: 'room_key_room'), isNull);
      expect(bob.databaseName, 'veil_$_bob.db');
      expect(bob.usesLegacyProfile, isFalse);
    },
  );

  test(
    'an unowned legacy identity cannot be adopted by a later login',
    () async {
      FlutterSecureStorage.setMockInitialValues({
        'identity_v1': 'orphaned-secret',
      });
      await AccountStorage(raw).bindLegacyProfile(null);
      final reopened = AccountStorage(raw);
      await reopened.bindLegacyProfile(_bob);
      final bob = await reopened.profileFor(_bob);
      expect(bob.usesLegacyProfile, isFalse);
      expect(await bob.secure.read(key: 'identity_v1'), isNull);
      expect(await raw.read(key: 'identity_v1'), 'orphaned-secret');
    },
  );

  test(
    'names, keys, bulk reads and deletes remain inside each account',
    () async {
      final accounts = AccountStorage(raw);
      await accounts.bindLegacyProfile(null);
      final alice = await accounts.profileFor(_alice);
      final bob = await accounts.profileFor(_bob);
      for (final key in [
        'nickname',
        'identity_v1',
        'cache_key_v1',
        'room_key_room',
        'room_auth_room',
        'creator_room',
      ]) {
        await alice.secure.write(key: key, value: 'alice-$key');
        await bob.secure.write(key: key, value: 'bob-$key');
      }
      expect(await alice.secure.containsKey(key: 'nickname'), isTrue);
      expect(await alice.secure.read(key: 'nickname'), 'alice-nickname');
      expect(await bob.secure.read(key: 'nickname'), 'bob-nickname');
      expect(await raw.read(key: 'nickname'), isNull);
      expect(
        (await alice.secure.readAll()).values.every(
          (v) => v.startsWith('alice-'),
        ),
        isTrue,
      );
      await alice.secure.deleteAll();
      expect(await alice.secure.readAll(), isEmpty);
      expect((await bob.secure.readAll()).length, 6);
      expect(await raw.read(key: 'veil.account.legacy_owner.v1'), 'none');
      expect(alice.databaseName, isNot(bob.databaseName));
    },
  );

  test('binding is durable and does not change with a new session', () async {
    FlutterSecureStorage.setMockInitialValues({'nickname': 'Original'});
    await AccountStorage(raw).bindLegacyProfile(_alice);
    await AccountStorage(raw).bindLegacyProfile(_bob);
    expect(
      (await AccountStorage(raw).profileFor(_alice)).usesLegacyProfile,
      isTrue,
    );
    expect(
      (await AccountStorage(raw).profileFor(_bob)).usesLegacyProfile,
      isFalse,
    );
  });

  test(
    'unsafe IDs, unbound profiles, and nonlocal DB paths fail closed',
    () async {
      final accounts = AccountStorage(raw);
      await expectLater(accounts.profileFor(_alice), throwsStateError);
      await accounts.bindLegacyProfile(null);
      await expectLater(accounts.profileFor('../outside'), throwsArgumentError);
      expect(
        () => LocalStore(raw, CryptoService(), databaseName: '../veil.db'),
        throwsArgumentError,
      );
      expect(LocalStore(raw, CryptoService()).databaseName, 'veil.db');
    },
  );
}
