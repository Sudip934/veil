import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:veil/providers.dart';
import 'package:veil/screens/home_screen.dart';
import 'package:veil/services/preferences.dart';
import 'package:veil/widgets/common_widgets.dart';

class _CachedStubService extends AppService {
  _CachedStubService({this.remoteCompleter});

  final Completer<List<DmConversation>>? remoteCompleter;
  final List<DmConversation> cached = [
    DmConversation(
      id: 'conv-1',
      peer: const UserProfile(
        userId: 'peer-1',
        username: 'sage_ridge',
        publicKey: 'pk-peer-1',
      ),
      createdAt: DateTime(2026, 12, 24, 12, 0),
    ),
  ];

  @override
  Future<List<DmConversation>> cachedDmConversations() async => cached;

  @override
  Future<List<DmConversation>> listDmConversations() =>
      remoteCompleter?.future ?? Future.value(cached);

  @override
  Future<List<UserProfile>> cachedContacts() async => const [];

  @override
  Future<List<UserProfile>> listContacts() async => const [];

  @override
  Future<void> dispose() async {}
}

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
    'HomeScreen paints cached conversations immediately even while backend sync is pending',
    (tester) async {
      final pendingRemote = Completer<List<DmConversation>>();
      final stub = _CachedStubService(remoteCompleter: pendingRemote);
      final prefs = await SharedPreferences.getInstance();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appServiceProvider.overrideWithValue(stub),
            preferencesProvider.overrideWithValue(prefs),
          ],
          child: MaterialApp(
            theme: VeilTheme.dark,
            home: const HomeScreen(username: 'alex_river'),
          ),
        ),
      );
      // One frame + microtask is enough to render cached SQLCipher chats.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('sage_ridge'), findsOneWidget);
      expect(find.text('Encrypted chat'), findsOneWidget);

      // Navigate to Contacts tab: pure username-only search (no Gmail/email).
      await tester.tap(find.text('Contacts'));
      await tester.pumpAndSettle();
      expect(find.text('CONTACTS'), findsOneWidget);
      expect(find.textContaining('Gmail'), findsNothing);

      // Navigate to Settings tab: App Lock is completely removed.
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      expect(find.text('App lock'), findsNothing);
      expect(find.textContaining('24-word passphrase'), findsOneWidget);

      pendingRemote.complete(stub.cached);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
