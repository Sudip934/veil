import 'package:flutter_test/flutter_test.dart';
import 'package:veil/security/payload_codec.dart';

void main() {
  test('short payloads stay uncompressed to avoid gzip header overhead', () {
    final payload = {'v': 2, 'id': '1', 'text': 'hi'};
    final encoded = PayloadCodec.encodeForEncryption(payload);
    expect(encoded.startsWith('gz:'), isFalse);
    expect(PayloadCodec.decodeFromDecryption(encoded), equals(payload));
  });

  test('longer payloads compress with gzip and round-trip cleanly', () {
    final payload = {
      'v': 2,
      'id': 'msg-12345678',
      'sender': 'alice_test',
      'text':
          'This is a longer encrypted message that repeats words and phrases '
          'to verify on-device gzip compression reduces wire size before '
          'OpenMLS encryption without losing any data at all. ' *
          3,
      'ts': '2026-12-25T12:00:00Z',
    };
    final encoded = PayloadCodec.encodeForEncryption(payload);
    expect(encoded.startsWith('gz:'), isTrue);
    expect(PayloadCodec.decodeFromDecryption(encoded), equals(payload));
  });

  test('decodes legacy uncompressed JSON payloads', () {
    const legacy = '{"v":2,"id":"old","text":"hello"}';
    final decoded = PayloadCodec.decodeFromDecryption(legacy);
    expect(decoded?['text'], equals('hello'));
  });
}
