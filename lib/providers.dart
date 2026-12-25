import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'models/chat_models.dart';
import 'services/app_service.dart';
export 'models/chat_models.dart';
export 'services/app_service.dart';

final appServiceProvider = Provider<AppService>((ref) {
  final service = AppService();
  ref.onDispose(() => unawaited(service.dispose()));
  return service;
});

final bootstrapProvider = FutureProvider<BootstrapSession>(
  (ref) => ref.watch(appServiceProvider).initialize(),
);

/// Local-first conversations controller: paints cached SQLCipher conversations
/// immediately with zero network wait, then merges fresh remote sync seamlessly.
class DmConversationsNotifier
    extends StateNotifier<AsyncValue<List<DmConversation>>> {
  DmConversationsNotifier(this._service) : super(const AsyncValue.loading()) {
    unawaited(load());
  }

  final AppService _service;
  bool _syncing = false;
  bool get syncing => _syncing;

  Future<void> load({bool forceRemote = true}) async {
    try {
      final cached = await _service.cachedDmConversations();
      if (mounted && (cached.isNotEmpty || state is AsyncLoading)) {
        state = AsyncValue.data(cached);
      }
    } catch (_) {}

    if (!forceRemote || _syncing) return;
    _syncing = true;
    try {
      final remote = await _service.listDmConversations();
      if (mounted) state = AsyncValue.data(remote);
    } catch (err, st) {
      // Keep cached conversations visible if offline/slow.
      if (mounted && !state.hasValue) {
        state = AsyncValue.error(err, st);
      }
    } finally {
      _syncing = false;
    }
  }

  Future<bool> togglePin(String conversationId) async {
    final nowPinned = await _service.togglePinConversation(conversationId);
    final current = state.asData?.value ?? const <DmConversation>[];
    final updated = [
      for (final c in current)
        c.id == conversationId ? c.copyWith(pinned: nowPinned) : c,
    ]..sort((a, b) {
        if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
        return b.sortTime.compareTo(a.sortTime);
      });
    if (mounted) state = AsyncValue.data(updated);
    return nowPinned;
  }

  Future<void> deleteLocal(String conversationId) async {
    final current = state.asData?.value ?? const <DmConversation>[];
    if (mounted) {
      state = AsyncValue.data(
        current.where((c) => c.id != conversationId).toList(),
      );
    }
    await _service.deleteConversationLocal(conversationId);
  }

  Future<void> setMute(String conversationId, DateTime? until) async {
    await _service.setConversationMute(conversationId, until);
    final current = state.asData?.value ?? const <DmConversation>[];
    if (mounted) {
      state = AsyncValue.data([
        for (final c in current)
          c.id == conversationId
              ? c.copyWith(mutedUntil: until, clearMute: until == null)
              : c,
      ]);
    }
  }

  Future<void> togglePinBatch(Iterable<String> ids) async {
    final idSet = ids.toSet();
    final current = state.asData?.value ?? const <DmConversation>[];
    final allPinned = current
        .where((c) => idSet.contains(c.id))
        .every((c) => c.pinned);
    for (final id in idSet) {
      final conv = current.where((c) => c.id == id).firstOrNull;
      if (conv != null && conv.pinned == allPinned) {
        await _service.togglePinConversation(id);
      }
    }
    await load(forceRemote: false);
  }

  Future<void> setMuteBatch(Iterable<String> ids, DateTime? until) async {
    for (final id in ids) {
      await _service.setConversationMute(id, until);
    }
    await load(forceRemote: false);
  }

  Future<void> deleteLocalBatch(Iterable<String> ids) async {
    final idSet = ids.toSet();
    final current = state.asData?.value ?? const <DmConversation>[];
    if (mounted) {
      state = AsyncValue.data(
        current.where((c) => !idSet.contains(c.id)).toList(),
      );
    }
    for (final id in idSet) {
      await _service.deleteConversationLocal(id);
    }
  }
}

final dmConversationsProvider =
    StateNotifierProvider<
      DmConversationsNotifier,
      AsyncValue<List<DmConversation>>
    >((ref) {
      final service = ref.watch(appServiceProvider);
      return DmConversationsNotifier(service);
    });

/// Local-first contacts controller: displays cached SQLCipher contacts instantly,
/// then refreshes in the background.
class ContactsNotifier extends StateNotifier<AsyncValue<List<UserProfile>>> {
  ContactsNotifier(this._service) : super(const AsyncValue.loading()) {
    unawaited(load());
  }

  final AppService _service;
  bool _syncing = false;

  Future<void> load({bool forceRemote = true}) async {
    try {
      final cached = await _service.cachedContacts();
      if (mounted && (cached.isNotEmpty || state is AsyncLoading)) {
        state = AsyncValue.data(cached);
      }
    } catch (_) {}

    if (!forceRemote || _syncing) return;
    _syncing = true;
    try {
      final remote = await _service.listContacts();
      if (mounted) state = AsyncValue.data(remote);
    } catch (err, st) {
      if (mounted && !state.hasValue) {
        state = AsyncValue.error(err, st);
      }
    } finally {
      _syncing = false;
    }
  }

  Future<void> addOptimistic(UserProfile user) async {
    final previous = state;
    final current = state.asData?.value ?? const <UserProfile>[];
    state = AsyncValue.data([
      user,
      ...current.where((c) => c.userId != user.userId),
    ]);
    try {
      await _service.addContact(user);
      unawaited(load());
    } catch (_) {
      if (mounted) state = previous;
      rethrow;
    }
  }

  Future<void> removeOptimistic(String userId) async {
    final previous = state;
    final current = state.asData?.value ?? const <UserProfile>[];
    state = AsyncValue.data(
      current.where((c) => c.userId != userId).toList(),
    );
    try {
      await _service.removeContact(userId);
    } catch (_) {
      if (mounted) state = previous;
      rethrow;
    }
  }

  Future<void> removeBatch(Iterable<String> userIds) async {
    final idSet = userIds.toSet();
    final previous = state;
    final current = state.asData?.value ?? const <UserProfile>[];
    state = AsyncValue.data(
      current.where((c) => !idSet.contains(c.userId)).toList(),
    );
    try {
      for (final id in idSet) {
        await _service.removeContact(id);
      }
    } catch (_) {
      if (mounted) state = previous;
      rethrow;
    }
  }
}

final contactsProvider =
    StateNotifierProvider<ContactsNotifier, AsyncValue<List<UserProfile>>>((
      ref,
    ) {
      final service = ref.watch(appServiceProvider);
      return ContactsNotifier(service);
    });

final chatStateProvider = StreamProvider<ChatRoomState>(
  (ref) => ref.watch(appServiceProvider).states,
);

class ThemeModeNotifier extends StateNotifier<ThemeMode> {
  ThemeModeNotifier() : super(ThemeMode.system) {
    unawaited(_load());
  }

  static const _prefKey = 'veil_theme_mode';

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefKey);
      final parsed = switch (raw) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };
      if (mounted && state != parsed) state = parsed;
    } catch (_) {}
  }

  Future<void> setMode(ThemeMode mode) async {
    state = mode;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefKey, mode.name);
    } catch (_) {}
  }
}

final themeModeProvider = StateNotifierProvider<ThemeModeNotifier, ThemeMode>(
  (ref) => ThemeModeNotifier(),
);
