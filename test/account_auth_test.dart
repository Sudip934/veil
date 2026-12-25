import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:veil/security/seed_phrase.dart';
import 'package:veil/services/account_auth_service.dart';

const _uid = '00000000-0000-4000-8000-000000000101';
const _url = 'https://accounts-tests.invalid';
const _pkceKey = 'supabase.auth.token-code-verifier';

class _Transport extends http.BaseClient {
  final requests =
      <
        ({
          String path,
          String method,
          Map<String, dynamic> body,
          Map<String, String> query,
        })
      >[];
  bool anonymous = true;
  String? email, authMethod;
  int edgeStatus = 200;

  Map<String, dynamic> get user => {
    'id': _uid,
    'app_metadata': {if (authMethod != null) 'veil_auth_method': authMethod},
    'user_metadata': <String, dynamic>{},
    'aud': 'authenticated',
    'created_at': '2026-11-27T00:00:00Z',
    'is_anonymous': anonymous,
    'email': email,
  };

  Map<String, dynamic> get session => {
    'access_token': 'test-only-access-token',
    'token_type': 'bearer',
    'refresh_token': 'test-only-refresh-token',
    'expires_in': 3600,
    'user': user,
  };

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final raw = request is http.Request ? request.body : '';
    final body = raw.isEmpty
        ? <String, dynamic>{}
        : jsonDecode(raw) as Map<String, dynamic>;
    requests.add((
      path: request.url.path,
      method: request.method,
      body: body,
      query: request.url.queryParameters,
    ));
    Object? response;
    var status = 200;
    switch (request.url.path) {
      case '/auth/v1/signup':
        anonymous = true;
        email = null;
        authMethod = null;
        response = session;
      case '/functions/v1/seed-account':
        if (edgeStatus != 200) {
          status = edgeStatus;
          response = {'error': 'internal detail must not leak'};
        } else {
          authMethod = 'phrase';
          email = '${body['account_id']}@seed.veil.invalid';
          anonymous = false;
          response = {'created': true, 'user_id': _uid};
        }
      case '/auth/v1/token':
        email = body['email'] as String?;
        authMethod = 'phrase';
        anonymous = false;
        response = session;
      case '/auth/v1/logout':
        response = <String, dynamic>{};
      default:
        throw StateError('Unexpected endpoint: ${request.url.path}');
    }
    return http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode(response))),
      status,
      request: request,
      headers: {'content-type': 'application/json'},
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const secure = FlutterSecureStorage();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  Future<
    ({AccountAuthService service, _Transport transport, SupabaseClient client})
  >
  setup() async {
    final transport = _Transport();
    final client = SupabaseClient(
      _url,
      'test-only',
      httpClient: transport,
      authOptions: const AuthClientOptions(
        autoRefreshToken: false,
        pkceAsyncStorage: SecurePkceStorage(secure),
      ),
    );
    addTearDown(client.dispose);
    return (
      service: AccountAuthService(
        client,
        projectUrl: _url,
        publishableKey: 'test-only',
      ),
      transport: transport,
      client: client,
    );
  }

  test(
    'PKCE storage persists in the device vault and removes only its own key',
    () async {
      const first = SecurePkceStorage(secure);
      await secure.write(key: 'supabase_session', value: 'fixture-session');
      expect(await first.getItem(key: _pkceKey), isNull);
      await first.setItem(key: _pkceKey, value: 'fixture-verifier');
      const reopened = SecurePkceStorage(secure);
      expect(await reopened.getItem(key: _pkceKey), 'fixture-verifier');
      await reopened.removeItem(key: _pkceKey);
      expect(await first.getItem(key: _pkceKey), isNull);
      expect(await secure.read(key: 'supabase_session'), 'fixture-session');
    },
  );

  test(
    'passphrase signup never transmits raw phrase and authenticates via seed-account',
    () async {
      final f = await setup();
      final phrase = SeedPhrase.generate();
      await f.service.signUpPhrase(phrase: phrase);

      expect(f.service.isAccount, isTrue);
      expect(f.service.method, AccountMethod.phrase);
      expect(f.client.auth.currentUser?.id, _uid);

      // Raw words must never appear in any network payload.
      final serializedRequests = jsonEncode(
        f.transport.requests.map((r) => r.body).toList(),
      );
      expect(serializedRequests.contains(phrase), isFalse);

      final seedReq = f.transport.requests.singleWhere(
        (r) => r.path == '/functions/v1/seed-account',
      );
      expect(seedReq.body['account_id'], startsWith('v1.'));
      expect(seedReq.body['password'], startsWith('Veil1!'));
    },
  );

  test('passphrase sign-in and local-only sign-out', () async {
    final f = await setup();
    final phrase = SeedPhrase.generate();
    await f.service.signInPhrase(phrase: phrase);
    expect(f.service.isAccount, isTrue);
    expect(f.service.method, AccountMethod.phrase);

    // Cannot create a second account while signed in.
    await expectLater(
      f.service.signUpPhrase(phrase: SeedPhrase.generate()),
      throwsStateError,
    );

    await f.service.signOut();
    expect(f.service.isAccount, isFalse);
    expect(f.service.method, AccountMethod.none);
    expect(
      f.transport.requests
          .singleWhere((r) => r.path == '/auth/v1/logout')
          .query['scope'],
      'local',
    );
  });

  test('edge errors do not leak raw server error details', () async {
    final f = await setup();
    f.transport.edgeStatus = 409;
    await expectLater(
      f.service.signUpPhrase(phrase: SeedPhrase.generate()),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          isNot(contains('internal detail')),
        ),
      ),
    );
  });
}
