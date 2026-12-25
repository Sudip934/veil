import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';
import 'notification_service.dart';

/// Invoke before an operation can replace the Supabase session.
Future<void> prepareAccountAuthentication(WidgetRef ref) async {
  await ref.read(notificationsProvider.notifier).prepareForAccountChange();
  await ref.read(appServiceProvider).prepareAccountChange();
}

/// Complete profile switch and refresh local-first providers.
Future<void> completeAccountAuthentication(WidgetRef ref) async {
  await ref.read(appServiceProvider).reloadAccount();
  ref.invalidate(notificationsProvider);
  ref.invalidate(dmConversationsProvider);
  ref.invalidate(contactsProvider);
  ref.invalidate(bootstrapProvider);
}
