import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import '../providers.dart';
import '../services/notification_service.dart';
import '../services/push_token_service.dart';
import '../widgets/common_widgets.dart';
import 'settings_screen.dart';

class NotificationsSettingsScreen extends ConsumerWidget {
  const NotificationsSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(notificationsProvider);
    final controller = ref.read(notificationsProvider.notifier);
    final colors = context.veil;
    final hasPushToken = PushTokenService.currentToken != null;

    return SettingsPage(
      title: 'Notifications',
      children: [
        const VeilSectionLabel('PRIVATE ALERTS'),
        const SizedBox(height: 10),
        VeilGroupedCard(
          children: [
            SettingsRow(
              icon: PhosphorIconsRegular.bell,
              title: 'Private message alerts',
              subtitle: state.enabled
                  ? 'Shows count only — no sender or text'
                  : 'Off',
              onTap: state.busy
                  ? null
                  : () => controller.setEnabled(!state.enabled),
              trailing: state.busy
                  ? const VeilSpinner(size: 18)
                  : Switch.adaptive(
                      value: state.enabled,
                      activeTrackColor: colors.accent,
                      onChanged: state.busy ? null : controller.setEnabled,
                    ),
            ),
            SettingsRow(
              icon: PhosphorIconsRegular.cloudCheck,
              title: 'Closed-app encrypted wakeup',
              subtitle: hasPushToken
                  ? 'Active · zero-metadata FCM/APNs ping'
                  : 'Ready · waiting for FCM / APNs token',
              onTap: () async {
                final synced = await PushTokenService.syncNow(
                  ref.read(appServiceProvider),
                );
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        synced
                            ? 'Push wakeup token synced securely'
                            : 'Local alerts active. Attach FCM/APNs credentials for closed-app wakeup.',
                      ),
                    ),
                  );
                }
              },
            ),
          ],
        ),
        const SizedBox(height: 16),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            'Zero-metadata notifications: alerts never transmit sender usernames, message text, or media previews. Background wakeup pings only signal your device to decrypt locally.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: colors.muted,
              height: 1.55,
            ),
          ),
        ),
        if (state.error != null) ...[
          const SizedBox(height: 16),
          StatusNotice(message: state.error!, isError: true),
        ],
      ],
    );
  }
}
