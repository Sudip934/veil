import 'dart:convert';
import '../src/rust/api.dart' as rust;
import '../src/rust/frb_generated.dart';

class CryptoService {
  bool _initialized = false;
  Future<void> initialize() async {
    if (_initialized) return;
    await RustLib.init();
    _initialized = true;
  }

  Future<Map<String, dynamic>> call(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    final response = await rust.cryptoCall(
      request: jsonEncode({'op': op, ...args}),
    );
    return Map<String, dynamic>.from(jsonDecode(response) as Map);
  }

  Future<String> random(int length) async =>
      (await call('random_bytes', {'length': length}))['bytes'] as String;
  Future<String> seal(String key, Object value, String aad) async =>
      (await call('seal', {
            'key': key,
            'plaintext': base64Encode(utf8.encode(jsonEncode(value))),
            'aad': aad,
          }))['ciphertext']
          as String;
  Future<Map<String, dynamic>> open(
    String key,
    String ciphertext,
    String aad,
  ) async => Map<String, dynamic>.from(
    jsonDecode(
          utf8.decode(
            base64Decode(
              (await call('open', {
                    'key': key,
                    'ciphertext': ciphertext,
                    'aad': aad,
                  }))['plaintext']
                  as String,
            ),
          ),
        )
        as Map,
  );
}
