import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'design/veil_theme.dart';
import 'providers.dart'
    show AppService, appServiceProvider, bootstrapProvider, themeModeProvider;
import 'screens/splash_screen.dart';
import 'services/account_lifecycle.dart';
import 'services/notification_service.dart';
import 'services/push_token_service.dart';
import 'widgets/common_widgets.dart' show VeilButton, VeilSpinner;

final _rootNavigator = GlobalKey<NavigatorState>();

class _VeilBouncyScrollBehavior extends MaterialScrollBehavior {
  const _VeilBouncyScrollBehavior();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics());
}

class CipherChatApp extends ConsumerWidget {
  const CipherChatApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = ref.watch(themeModeProvider);
    return MaterialApp(
      title: 'Veil',
      navigatorKey: _rootNavigator,
      debugShowCheckedModeBanner: false,
      scrollBehavior: const _VeilBouncyScrollBehavior(),
      theme: VeilTheme.light,
      darkTheme: VeilTheme.dark,
      themeMode: themeMode,
      themeAnimationDuration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 220),
      themeAnimationCurve: Curves.easeOutCubic,
      builder: (context, child) {
        final dark = Theme.of(context).brightness == Brightness.dark;
        final bg = dark
            ? VeilColors.dark.background
            : VeilColors.light.background;
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
            statusBarBrightness: dark ? Brightness.dark : Brightness.light,
            systemNavigationBarColor: bg,
            systemNavigationBarIconBrightness: dark
                ? Brightness.light
                : Brightness.dark,
            systemNavigationBarDividerColor: Colors.transparent,
            systemNavigationBarContrastEnforced: false,
            systemStatusBarContrastEnforced: false,
          ),
          child: _AccountLifecycleGate(
            child: child ?? const SizedBox.shrink(),
          ),
        );
      },
      home: const SplashScreen(),
    );
  }
}

class _AccountLifecycleGate extends ConsumerStatefulWidget {
  const _AccountLifecycleGate({required this.child});
  final Widget child;
  @override
  ConsumerState<_AccountLifecycleGate> createState() =>
      _AccountLifecycleGateState();
}

class _AccountLifecycleGateState extends ConsumerState<_AccountLifecycleGate> {
  AppService? _service;
  bool _blocked = false, _resolving = false;
  String? _error;

  void _unexpectedAccountChange() {
    if (!mounted) return;
    setState(() {
      _blocked = true;
      _error = null;
    });
    unawaited(_resolveAccountChange());
  }

  Future<void> _resolveAccountChange() async {
    if (_resolving || !mounted) return;
    _resolving = true;
    try {
      try {
        await prepareAccountAuthentication(ref);
      } catch (_) {}
      await completeAccountAuthentication(ref);
      _rootNavigator.currentState?.popUntil((route) => route.isFirst);
      if (mounted) {
        setState(() {
          _blocked = false;
          _error = null;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Session changed. Reconnect to open your local vault.',
        );
      }
    } finally {
      _resolving = false;
    }
  }

  @override
  void dispose() {
    _service?.onUnexpectedAccountChange = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final service = ref.watch(appServiceProvider);
    if (!identical(service, _service)) {
      _service?.onUnexpectedAccountChange = null;
      _service = service;
      service.onUnexpectedAccountChange = _unexpectedAccountChange;
    }
    final session = ref.watch(bootstrapProvider).asData?.value;
    if (!_blocked && session != null && !session.requiresAccount) {
      ref.watch(notificationsProvider);
      unawaited(PushTokenService.initialize(service));
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        Offstage(offstage: _blocked, child: widget.child),
        if (_blocked)
          Positioned.fill(
            child: Scaffold(
              body: SafeArea(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: _error == null
                        ? const VeilSpinner()
                        : Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(_error!, textAlign: TextAlign.center),
                              const SizedBox(height: 16),
                              VeilButton(
                                label: 'Try again',
                                onPressed: _resolveAccountChange,
                              ),
                            ],
                          ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
