import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import '../providers.dart';
import '../services/account_lifecycle.dart';
import '../widgets/common_widgets.dart';
import 'account_entry_screen.dart';
import 'home_screen.dart';
import 'username_screen.dart';

class SplashScreen extends ConsumerWidget {
  const SplashScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final initialization = ref.watch(bootstrapProvider);
    final Widget child = initialization.when(
      data: (session) {
        if (session.requiresAccount) {
          return AccountEntryScreen(
            key: const ValueKey('entry'),
            onAuthenticated: () => completeAccountAuthentication(ref),
          );
        }
        final username = session.username ?? session.nickname;
        if (session.requiresUsername ||
            username == null ||
            username.trim().isEmpty) {
          return UsernameScreen(
            key: const ValueKey('username'),
            onSaved: (_) async {
              ref.invalidate(bootstrapProvider);
            },
          );
        }
        return HomeScreen(
          key: ValueKey('home_$username'),
          username: username,
        );
      },
      loading: () => const _IdentityLoading(key: ValueKey('loading')),
      error: (error, stack) => _IdentityError(
        key: const ValueKey('error'),
        message: userFacingError(error),
        onRetry: () => ref.invalidate(bootstrapProvider),
      ),
    );

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 220),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      child: child,
    );
  }
}

/// Seamless handoff from the native Android/iOS launch splash:
/// matches the centered monochrome Veil mark with zero secondary loading screen.
class _IdentityLoading extends StatelessWidget {
  const _IdentityLoading({super.key});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      backgroundColor: isDark ? context.veil.background : Colors.white,
      body: Center(
        child: VeilMark(
          size: 72,
          color: isDark ? Colors.white : const Color(0xFF111315),
        ),
      ),
    );
  }
}

class _IdentityError extends StatelessWidget {
  const _IdentityError({
    super.key,
    required this.message,
    required this.onRetry,
  });

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: VeilEntrance(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const VeilMark(size: 38),
                    const SizedBox(height: 22),
                    Text(
                      'Unable to connect',
                      style: theme.textTheme.headlineMedium,
                    ),
                    const SizedBox(height: 16),
                    StatusNotice(message: message, isError: true),
                    const SizedBox(height: 16),
                    VeilButton(
                      label: 'Try again',
                      onPressed: onRetry,
                      trailing: const VeilIcon(
                        icon: PhosphorIconsRegular.arrowRight,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
