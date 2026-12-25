import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import '../providers.dart' show appServiceProvider;
import '../widgets/common_widgets.dart';
import 'account_screen.dart';
import 'notification_settings_screen.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    void open(Widget screen) => Navigator.of(
      context,
    ).push(VeilPageRoute<void>(builder: (_) => screen));
    return SettingsPage(
      title: 'Settings',
      children: [
        VeilGroupedCard(
          children: [
            SettingsRow(
              icon: PhosphorIconsRegular.key,
              title: 'Account',
              subtitle: ref.read(appServiceProvider).accountLabel,
              onTap: () => open(const AccountScreen()),
            ),
            SettingsRow(
              icon: PhosphorIconsRegular.bell,
              title: 'Notifications',
              subtitle: 'Local only · hidden content',
              onTap: () => open(const NotificationsSettingsScreen()),
            ),
          ],
        ),
      ],
    );
  }
}

/// A shared, compact scaffold for settings that can grow without a new layout.
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.title, required this.children});
  final String title;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 16, 12),
                child: Row(
                  children: [
                    VeilIconButton(
                      icon: PhosphorIconsRegular.arrowLeft,
                      tooltip: 'Back',
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        title,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                  children: children,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class SettingsRow extends StatelessWidget {
  const SettingsRow({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.onTap,
    this.trailing,
  });
  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => VeilTap(
    label: title,
    onTap: onTap,
    borderRadius: BorderRadius.zero,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        children: [
          VeilIcon(icon: icon),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: Theme.of(context).textTheme.titleSmall),
                if (subtitle != null) ...[
                  const SizedBox(height: 3),
                  Text(
                    subtitle!,
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall?.copyWith(color: context.veil.muted),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          trailing ??
              VeilIcon(
                icon: PhosphorIconsRegular.caretRight,
                color: context.veil.muted,
              ),
        ],
      ),
    ),
  );
}
