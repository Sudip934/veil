import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:veil/app.dart';
import 'package:veil/design/veil_theme.dart';
import 'package:veil/providers.dart';
import 'package:veil/screens/home_screen.dart';
import 'package:veil/services/preferences.dart';

class _StubService extends AppService {
  @override
  Future<List<DmConversation>> cachedDmConversations() async => const [];
  @override
  Future<List<DmConversation>> listDmConversations() async => const [];
  @override
  Future<List<UserProfile>> cachedContacts() async => const [];
  @override
  Future<List<UserProfile>> listContacts() async => const [];
  @override
  Future<void> dispose() async {}
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('both device themes use Veil monochrome palette and Manrope font', () {
    for (final brightness in Brightness.values) {
      final theme = brightness == Brightness.dark
          ? VeilTheme.dark
          : VeilTheme.light;
      final colors = brightness == Brightness.dark
          ? VeilColors.dark
          : VeilColors.light;
      expect(theme.scaffoldBackgroundColor, colors.background);
      expect(theme.colorScheme.primary, colors.inverse);
      expect(theme.colorScheme.secondary, colors.accent);
      expect(theme.colorScheme.onSurface, colors.foreground);
      expect(theme.textTheme.bodyLarge?.fontFamily, 'Manrope');
    }
  });

  testWidgets('device brightness changes update live HomeScreen route', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final stub = _StubService();
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    Widget application() => ProviderScope(
      overrides: [
        appServiceProvider.overrideWithValue(stub),
        preferencesProvider.overrideWithValue(preferences),
        bootstrapProvider.overrideWith(
          (_) async => const BootstrapSession(
            username: 'alex_river',
            nickname: 'alex_river',
          ),
        ),
      ],
      child: const CipherChatApp(),
    );

    Brightness visibleBrightness(Type page) =>
        Theme.of(tester.element(find.byType(page))).brightness;
    SystemUiOverlayStyle overlay() => tester
        .widget<AnnotatedRegion<SystemUiOverlayStyle>>(
          find
              .byWidgetPredicate(
                (widget) => widget is AnnotatedRegion<SystemUiOverlayStyle>,
              )
              .first,
        )
        .value;

    await tester.pumpWidget(application());
    await tester.pumpAndSettle();
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
      ThemeMode.system,
    );
    expect(visibleBrightness(HomeScreen), Brightness.light);
    expect(overlay().statusBarIconBrightness, Brightness.dark);

    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await tester.pumpAndSettle();
    expect(visibleBrightness(HomeScreen), Brightness.dark);
    expect(overlay().systemNavigationBarColor, VeilColors.dark.background);
    expect(overlay().statusBarIconBrightness, Brightness.light);

    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    expect(visibleBrightness(HomeScreen), Brightness.light);
    expect(overlay().systemNavigationBarColor, VeilColors.light.background);
    expect(tester.takeException(), isNull);
  });
}
