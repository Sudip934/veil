import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:veil/app.dart';
import 'package:veil/providers.dart';
import 'package:veil/screens/account_entry_screen.dart';
import 'package:veil/screens/home_screen.dart';
import 'package:veil/screens/username_screen.dart';
import 'package:veil/security/seed_phrase.dart';
import 'package:veil/services/account_auth_service.dart';
import 'package:veil/services/notification_service.dart';
import 'package:veil/services/preferences.dart';
import 'package:veil/widgets/common_widgets.dart';

class _Auth extends AccountAuthService {
  _Auth()
    : super(
        SupabaseClient(
          'https://test.supabase.co',
          'public-key',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
        ),
        projectUrl: 'https://test.supabase.co',
        publishableKey: 'public-key',
      );
  bool signedIn = false, fail = false;
  int logins = 0, signups = 0;

  @override
  bool get isAccount => signedIn;

  @override
  AccountMethod get method =>
      signedIn ? AccountMethod.phrase : AccountMethod.none;

  @override
  Future<void> signInPhrase({required String phrase}) async {
    logins++;
    if (fail) throw StateError('Invalid recovery phrase.');
    signedIn = true;
  }

  @override
  Future<void> signUpPhrase({required String phrase}) async {
    signups++;
    if (fail) throw StateError('Registration failed.');
    signedIn = true;
  }
}

class _Service extends AppService {
  _Service(this.auth);
  final _Auth auth;
  Completer<BootstrapSession>? pendingReload;
  Set<String> takenUsernames = {'taken_name'};

  @override
  AccountAuthService get accounts => auth;
  @override
  bool get hasAccount => auth.isAccount;
  @override
  bool get hasLocalProfile => auth.isAccount;

  BootstrapSession get session => BootstrapSession(
    requiresAccount: !auth.isAccount,
    username: nickname.isEmpty ? null : nickname,
    nickname: nickname.isEmpty ? null : nickname,
    requiresUsername: auth.isAccount && nickname.isEmpty,
  );

  @override
  Future<BootstrapSession> initialize() async => session;
  @override
  Future<BootstrapSession> reloadAccount() async =>
      pendingReload == null ? session : await pendingReload!.future;
  @override
  Future<void> prepareAccountChange() async {}

  @override
  Future<List<DmConversation>> cachedDmConversations() async => const [];
  @override
  Future<List<DmConversation>> listDmConversations() async => const [];
  @override
  Future<List<UserProfile>> cachedContacts() async => const [];
  @override
  Future<List<UserProfile>> listContacts() async => const [];

  @override
  Future<bool> checkUsernameAvailable(String raw) async =>
      !takenUsernames.contains(AppService.normalizeUsername(raw));

  @override
  Future<UserProfile> claimOrUpdateUsername(
    String raw, {
    bool isRandom = false,
    String? displayName,
  }) async {
    final clean = AppService.normalizeUsername(raw);
    if (takenUsernames.contains(clean)) {
      throw StateError('That username is already picked');
    }
    nickname = clean;
    final profile = UserProfile(
      userId: 'user-1',
      username: clean,
      displayName: (displayName ?? '').trim(),
      publicKey: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=',
      usernameUpdatedAt: DateTime.now().toUtc(),
      freeUsernameChangeAvailable: isRandom,
    );
    myProfile = profile;
    return profile;
  }

  @override
  Future<void> dispose() async {}
}

class _Notifications implements NotificationPlatform {
  @override
  Future<void> initialize() async {}
  @override
  Future<bool> requestPermission() async => false;
  @override
  Future<void> show(int id, MessageNotification content) async {}
  @override
  Future<void> cancelAll() async {}
}

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Future<_Service> mount(
    WidgetTester tester, {
    Brightness brightness = Brightness.light,
    bool actualApp = false,
    bool authenticated = false,
    String username = '',
    VoidCallback? done,
  }) async {
    final auth = (await tester.runAsync(() async => _Auth()))!;
    auth.signedIn = authenticated;
    addTearDown(() => tester.runAsync(auth.client.dispose));
    final service = _Service(auth);
    service.nickname = username;
    final preferences = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appServiceProvider.overrideWithValue(service),
          bootstrapProvider.overrideWith((_) => service.initialize()),
          preferencesProvider.overrideWithValue(preferences),
          notificationPlatformProvider.overrideWithValue(_Notifications()),
        ],
        child: actualApp
            ? const CipherChatApp()
            : MaterialApp(
                theme: brightness == Brightness.dark
                    ? VeilTheme.dark
                    : VeilTheme.light,
                home: AccountEntryScreen(
                  onAuthenticated: () async => done?.call(),
                ),
              ),
      ),
    );
    await tester.pumpAndSettle();
    return service;
  }

  Future<void> tap(WidgetTester tester, String text) async {
    final target = find.text(text);
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  for (final brightness in Brightness.values) {
    testWidgets('$brightness passphrase-only onboarding fits 320px and large text', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await mount(tester, brightness: brightness);
      expect(tester.takeException(), isNull);
      expect(find.text('Create account'), findsOneWidget);
      expect(find.text('Sign in with 24-word phrase'), findsOneWidget);
      expect(find.text('Email'), findsNothing);
      expect(find.text('Forgot password?'), findsNothing);
      await tap(tester, 'Sign in with 24-word phrase');
      expect(find.text('Enter 24 words'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('failed phrase sign-in stays on form; valid phrase completes once', (
    tester,
  ) async {
    var complete = 0;
    final service = await mount(tester, done: () => complete++);
    await tap(tester, 'Sign in with 24-word phrase');
    final phrase = SeedPhrase.generate();
    await tester.enterText(find.byType(TextField), phrase);

    service.auth.fail = true;
    await tap(tester, 'Sign in');
    expect(complete, 0);
    expect(find.text('Invalid recovery phrase.'), findsOneWidget);

    service.auth.fail = false;
    await tap(tester, 'Sign in');
    expect(complete, 1);
    expect(service.auth.logins, 2);
  });

  testWidgets('passphrase sign-in leads to username picker then HomeScreen', (
    tester,
  ) async {
    await mount(tester, actualApp: true);
    await tap(tester, 'Sign in with 24-word phrase');
    await tester.enterText(find.byType(TextField), SeedPhrase.generate());
    await tap(tester, 'Sign in');
    expect(find.byType(UsernameScreen), findsOneWidget);
    expect(find.byType(HomeScreen), findsNothing);

    await tester.enterText(find.byType(TextField).first, 'Alex');
    await tester.enterText(find.byType(TextField).last, 'taken_name');
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();
    expect(find.text('Username already taken'), findsOneWidget);

    await tester.enterText(find.byType(TextField).last, 'alex_river');
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();
    expect(find.text('Username available'), findsOneWidget);

    await tap(tester, 'Continue');
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'unexpected account change hides old routes until profile reload',
    (tester) async {
      final service = await mount(
        tester,
        actualApp: true,
        authenticated: true,
        username: 'alex_river',
      );
      expect(find.byType(HomeScreen), findsOneWidget);
      service.auth.signedIn = false;
      final reload = Completer<BootstrapSession>();
      service.pendingReload = reload;
      service.onUnexpectedAccountChange!();
      await tester.pump();
      expect(find.byType(HomeScreen), findsNothing);
      expect(find.byType(AccountEntryScreen), findsNothing);
      expect(find.byType(VeilSpinner), findsOneWidget);
      reload.complete(service.session);
      await tester.pumpAndSettle();
      expect(find.byType(AccountEntryScreen), findsOneWidget);
      expect(find.byType(HomeScreen), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
