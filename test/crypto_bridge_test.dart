import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated_io.dart'
    show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:veil/services/crypto_service.dart';
import 'package:veil/src/rust/frb_generated.dart';

// Keep failure output free of private identity, key and MLS snapshot contents.
void _check(bool condition, String message) {
  if (!condition) fail(message);
}

Future<void> _mustReject(
  Future<Object?> operation,
  String failureMessage,
) async {
  var rejected = false;
  try {
    await operation;
  } catch (_) {
    rejected = true;
  }
  // A throws matcher would dump the returned secret snapshot on unexpected
  // success. Report only a fixed explanation instead.
  _check(rejected, failureMessage);
}

String _field(Map<String, dynamic> response, String name) {
  final value = response[name];
  if (value is! String) fail('Native response is missing the $name field.');
  return value;
}

String _reloadSnapshot(String snapshot) {
  // Simulate writing and reopening the opaque snapshot after an app restart.
  // Every native operation also reconstructs its provider from these bytes.
  final persisted = jsonEncode({'group_state': snapshot});
  return (jsonDecode(persisted) as Map<String, dynamic>)['group_state']
      as String;
}

String _flipCiphertext(String ciphertext) {
  final bytes = base64Decode(ciphertext);
  _check(bytes.isNotEmpty, 'Native ciphertext must not be empty.');
  bytes[bytes.length - 1] ^= 1;
  return base64Encode(bytes);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final libraryPath = Platform.environment['VEIL_TEST_LIBRARY'];
  final nativeEnabled = libraryPath != null && libraryPath.trim().isNotEmpty;
  const skipReason =
      'Native bridge integration requires VEIL_TEST_LIBRARY '
      'pointing to the generated, built Veil Rust library for this host.';

  group('real generated Flutter Rust bridge', () {
    var initialized = false;

    setUpAll(() async {
      _check(
        File(libraryPath!).existsSync(),
        'The configured Veil native test library does not exist.',
      );
      await RustLib.init(externalLibrary: ExternalLibrary.open(libraryPath));
      initialized = true;
    });

    tearDownAll(() {
      if (initialized) RustLib.dispose();
    });

    test(
      'two peers resume snapshots, exchange JSON and authenticate rotation',
      () async {
        var crypto = CryptoService();
        final alice = await crypto.call('generate_identity');
        final bob = await crypto.call('generate_identity');
        final aliceKey = _field(alice, 'public_key');
        final bobKey = _field(bob, 'public_key');
        _check(aliceKey != bobKey, 'Generated device public keys must differ.');
        _check(
          base64Decode(aliceKey).length == 32,
          'Ed25519 device public keys must contain 32 bytes.',
        );

        final freshBob = await crypto.call('fresh_key_package', {
          'identity': _field(bob, 'identity'),
        });
        const roomId = '18bd690e-3a57-4ad4-974c-a5323ca134ac';
        final created = await crypto.call('create_mls_group', {
          'identity': _field(alice, 'identity'),
          'room_id': roomId,
        });
        final admitted = await crypto.call('add_member', {
          'group_state': _field(created, 'group_state'),
          'key_package': _field(freshBob, 'key_package'),
          'expected_member': bobKey,
        });
        final joined = await crypto.call('join_group', {
          'identity': _field(freshBob, 'identity'),
          'welcome': _field(admitted, 'welcome'),
        });
        var aliceState = _reloadSnapshot(_field(admitted, 'group_state'));
        var bobState = _reloadSnapshot(_field(joined, 'group_state'));
        final members = await crypto.call('members', {'group_state': bobState});
        final memberKeys = List<String>.from(members['members'] as List);
        _check(
          memberKeys.length == 2 &&
              memberKeys.contains(aliceKey) &&
              memberKeys.contains(bobKey),
          'Joined group must contain both devices.',
        );
        _check(
          members['group_id'] == roomId && members['epoch'] == 1,
          'Joined group must have the expected UUID and admission epoch.',
        );

        final firstPayload = jsonEncode({
          'id': '85b53b7a-e836-4947-b204-5d75ca4bda32',
          'room_id': roomId,
          'nickname': 'Test Alice',
          'text': 'Bridge hello: नमस्ते 👋',
          'sent_at': '2026-11-26T12:00:00.000Z',
        });
        final firstSent = await crypto.call('encrypt_message', {
          'group_state': aliceState,
          'plaintext': firstPayload,
        });
        aliceState = _reloadSnapshot(_field(firstSent, 'group_state'));
        final firstCiphertext = _field(firstSent, 'ciphertext');
        _check(
          !utf8
              .decode(base64Decode(firstCiphertext), allowMalformed: true)
              .contains('Bridge hello'),
          'The MLS wire must not contain plaintext.',
        );
        await _mustReject(
          crypto.call('decrypt_message', {
            'group_state': bobState,
            'ciphertext': _flipCiphertext(firstCiphertext),
          }),
          'A tampered MLS application ciphertext must be rejected.',
        );
        final firstReceived = await crypto.call('decrypt_message', {
          'group_state': bobState,
          'ciphertext': firstCiphertext,
        });
        bobState = _reloadSnapshot(_field(firstReceived, 'group_state'));
        _check(
          firstReceived['plaintext'] == firstPayload,
          'The JSON payload must survive native bridge encryption.',
        );
        _check(
          firstReceived['sender'] == aliceKey,
          'The authenticated MLS sender must be Alice’s device key.',
        );
        await _mustReject(
          crypto.call('decrypt_message', {
            'group_state': bobState,
            'ciphertext': firstCiphertext,
          }),
          'A previously consumed application ciphertext must be rejected.',
        );

        // A new Dart wrapper uses only the persisted states, with no peer handles.
        crypto = CryptoService();
        final replyPayload = jsonEncode({
          'room_id': roomId,
          'nickname': 'Test Bob',
          'text': 'Reply after snapshot restore',
          'sent_at': '2026-11-26T12:00:01.000Z',
        });
        final replySent = await crypto.call('encrypt_message', {
          'group_state': bobState,
          'plaintext': replyPayload,
        });
        bobState = _reloadSnapshot(_field(replySent, 'group_state'));
        final replyReceived = await crypto.call('decrypt_message', {
          'group_state': aliceState,
          'ciphertext': _field(replySent, 'ciphertext'),
        });
        aliceState = _reloadSnapshot(_field(replyReceived, 'group_state'));
        _check(
          replyReceived['plaintext'] == replyPayload &&
              replyReceived['sender'] == bobKey,
          'A restored sender and receiver must authenticate Bob’s JSON reply.',
        );

        final rotated = await crypto.call('update_group', {
          'group_state': aliceState,
        });
        final committed = await crypto.call('process_commit', {
          'group_state': bobState,
          'commit': _field(rotated, 'commit'),
          'expected_sender': aliceKey,
        });
        aliceState = _reloadSnapshot(_field(rotated, 'group_state'));
        bobState = _reloadSnapshot(_field(committed, 'group_state'));
        final epoch = await crypto.call('members', {'group_state': bobState});
        _check(
          epoch['epoch'] == 2,
          'A valid creator update must advance the epoch.',
        );
        final afterRotation = await crypto.call('encrypt_message', {
          'group_state': aliceState,
          'plaintext': jsonEncode({'text': 'Authenticated new epoch'}),
        });
        final rotatedPlain = await crypto.call('decrypt_message', {
          'group_state': bobState,
          'ciphertext': _field(afterRotation, 'ciphertext'),
        });
        _check(
          rotatedPlain['sender'] == aliceKey &&
              rotatedPlain['plaintext'] ==
                  jsonEncode({'text': 'Authenticated new epoch'}),
          'Peers must exchange messages after a persisted creator rotation.',
        );
        await _mustReject(
          crypto.call('decrypt_message', {
            'group_state': _field(rotatedPlain, 'group_state'),
            'ciphertext': firstCiphertext,
          }),
          'An application ciphertext from a past epoch must be rejected.',
        );
        // The returned identity snapshot records the consumed one-time package.
        await _mustReject(
          crypto.call('join_group', {
            'identity': _field(joined, 'identity'),
            'welcome': _field(admitted, 'welcome'),
          }),
          'A consumed one-time KeyPackage must not accept the Welcome again.',
        );
      },
      timeout: const Timeout(Duration(seconds: 90)),
    );

    test(
      'password keys and wrapper AEAD reject tamper and context changes',
      () async {
        final crypto = CryptoService();
        final salt = await crypto.random(16);
        final keys = await crypto.call('derive_private_room_keys', {
          'password': 'test-only correct horse battery staple',
          'salt': salt,
        });
        final authKey = _field(keys, 'auth_key');
        final roomKey = _field(keys, 'room_secret_key');
        _check(
          base64Decode(authKey).length == 32 &&
              base64Decode(roomKey).length == 32 &&
              authKey != roomKey,
          'Password derivation must produce distinct 32-byte purpose keys.',
        );
        final verified = await crypto.call('verify_key', {'auth_key': authKey});
        _check(
          verified['verifier'] == keys['verifier'],
          'The native authentication-key verifier must be consistent.',
        );

        const aad = 'metadata:18bd690e-3a57-4ad4-974c-a5323ca134ac';
        const payload = {
          'name': 'Synthetic private server',
          'description': '桥接',
        };
        final first = await crypto.seal(roomKey, payload, aad);
        final second = await crypto.seal(roomKey, payload, aad);
        _check(first != second, 'AEAD must generate a fresh random nonce.');
        final reopened = await CryptoService().open(roomKey, first, aad);
        _check(
          reopened['name'] == payload['name'] &&
              reopened['description'] == payload['description'],
          'The JSON AEAD wrapper must round-trip Unicode room metadata.',
        );
        await _mustReject(
          crypto.open(roomKey, _flipCiphertext(first), aad),
          'The AEAD wrapper must reject a tampered ciphertext.',
        );
        await _mustReject(
          crypto.open(roomKey, first, '$aad:other-room'),
          'The AEAD wrapper must bind ciphertext to its room context.',
        );
        await _mustReject(
          crypto.open(authKey, first, aad),
          'The authentication key must not decrypt room-secret ciphertext.',
        );
      },
      timeout: const Timeout(Duration(seconds: 90)),
    );
  }, skip: nativeEnabled ? false : skipReason);
}
