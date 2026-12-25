import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import '../providers.dart';
import '../widgets/common_widgets.dart';
import 'settings_screen.dart';

class AppearanceScreen extends ConsumerWidget {
  const AppearanceScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(themeModeProvider);
    final notifier = ref.read(themeModeProvider.notifier);
    final colors = context.veil;

    Widget option({
      required ThemeMode value,
      required IconData icon,
      required String title,
      required String subtitle,
    }) {
      final selected = mode == value;
      return SettingsRow(
        icon: icon,
        title: title,
        subtitle: subtitle,
        onTap: () => notifier.setMode(value),
        trailing: Icon(
          selected
              ? PhosphorIconsFill.checkCircle
              : PhosphorIconsRegular.circle,
          size: 20,
          color: selected ? colors.accent : colors.muted.withValues(alpha: 0.5),
        ),
      );
    }

    return SettingsPage(
      title: 'Appearance',
      children: [
        const VeilSectionLabel('THEME'),
        const SizedBox(height: 10),
        VeilGroupedCard(
          children: [
            option(
              value: ThemeMode.system,
              icon: PhosphorIconsRegular.deviceMobile,
              title: 'System',
              subtitle: 'Match your device setting',
            ),
            option(
              value: ThemeMode.light,
              icon: PhosphorIconsRegular.sun,
              title: 'Light',
              subtitle: 'Soft gray canvas with crisp white cards',
            ),
            option(
              value: ThemeMode.dark,
              icon: PhosphorIconsRegular.moon,
              title: 'Dark',
              subtitle: 'Deep charcoal surfaces for low-light reading',
            ),
          ],
        ),
      ],
    );
  }
}
