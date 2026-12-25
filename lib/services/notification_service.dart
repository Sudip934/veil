import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/chat_models.dart';
import '../providers.dart' show appServiceProvider;
import 'preferences.dart';

/// Privacy-preserving local notification payload: never exposes message text,
/// attachments, or sender identities on the lock screen.
class MessageNotification {
  const MessageNotification({required this.title, required this.body});
  final String title;
  final String body;

  factory MessageNotification.privateCount(int count) => MessageNotification(
    title: 'Veil',
    body: 'You have $count new ${count == 1 ? 'message' : 'messages'}.',
  );
}

abstract interface class NotificationPlatform {
  Future<void> initialize();
  Future<bool> requestPermission();
  Future<void> show(int id, MessageNotification content);
  Future<void> cancelAll();
}

class LocalNotificationPlatform implements NotificationPlatform {
  final _plugin = FlutterLocalNotificationsPlugin();

  @override
  Future<void> initialize() async {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    await _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('ic_notification'),
        iOS: DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
        ),
      ),
    );
    if (Platform.isAndroid) {
      await _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.createNotificationChannel(
            const AndroidNotificationChannel(
              'veil_messages_v1',
              'Messages',
              description: 'Private message notifications',
              importance: Importance.high,
            ),
          );
    }
  }

  @override
  Future<bool> requestPermission() async {
    if (Platform.isAndroid) {
      return await _plugin
              .resolvePlatformSpecificImplementation<
                AndroidFlutterLocalNotificationsPlugin
              >()
              ?.requestNotificationsPermission() ??
          false;
    }
    if (Platform.isIOS) {
      return await _plugin
              .resolvePlatformSpecificImplementation<
                IOSFlutterLocalNotificationsPlugin
              >()
              ?.requestPermissions(alert: true, badge: true, sound: true) ??
          false;
    }
    return false;
  }

  @override
  Future<void> show(int id, MessageNotification content) async {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    await _plugin.show(
      id: id,
      title: content.title,
      body: content.body,
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          'veil_messages_v1',
          'Messages',
          channelDescription: 'Private message notifications',
          importance: Importance.high,
          priority: Priority.high,
          visibility: NotificationVisibility.secret,
          onlyAlertOnce: true,
          icon: 'ic_notification',
        ),
        iOS: DarwinNotificationDetails(
          presentAlert: true,
          presentSound: true,
          threadIdentifier: 'veil_messages',
        ),
      ),
    );
  }

  @override
  Future<void> cancelAll() async {
    if (Platform.isAndroid || Platform.isIOS) {
      await _plugin.cancelAll();
    }
  }
}

final notificationPlatformProvider = Provider<NotificationPlatform>(
  (ref) => LocalNotificationPlatform(),
);

final notificationsProvider =
    StateNotifierProvider<NotificationsController, NotificationsState>((ref) {
      final service = ref.read(appServiceProvider);
      final controller = NotificationsController(
        preferences: ref.watch(preferencesProvider),
        platform: ref.watch(notificationPlatformProvider),
        canNotify: () => service.hasLocalProfile,
      );
      void incoming(DmConversation conv, ChatMessage message) =>
          unawaited(controller.receiveDm(conv, message));
      service.onIncomingDmMessage = incoming;
      ref.onDispose(() {
        if (identical(service.onIncomingDmMessage, incoming)) {
          service.onIncomingDmMessage = null;
        }
      });
      return controller;
    });

class NotificationsState {
  const NotificationsState({
    this.enabled = false,
    this.busy = false,
    this.error,
  });
  final bool enabled;
  final bool busy;
  final String? error;
}

class NotificationsController extends StateNotifier<NotificationsState>
    with WidgetsBindingObserver {
  NotificationsController({
    required SharedPreferences? preferences,
    required this._platform,
    bool Function()? canNotify,
  }) : _preferences = preferences,
       _canNotify = canNotify ?? (() => true),
       super(
         NotificationsState(
           enabled: preferences?.getBool(_enabledKey) ?? false,
         ),
       ) {
    WidgetsBinding.instance.addObserver(this);
  }

  static const _enabledKey = 'veil.notifications.enabled.v1';
  final SharedPreferences? _preferences;
  final NotificationPlatform _platform;
  final bool Function() _canNotify;
  bool _accountChanging = false;
  Future<void>? _initializing;
  final _seen = <String>{};
  int _pendingCount = 0;

  Future<void> _initialize() =>
      _initializing ??= _platform.initialize().catchError((Object error) {
        _initializing = null;
        throw error;
      });

  bool get _isBackground =>
      WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed;

  Future<void> setEnabled(bool value) async {
    if (_accountChanging || !mounted || !_canNotify() || state.busy) return;
    if (value == state.enabled) return;
    final previous = state;
    state = NotificationsState(enabled: value, busy: true);
    try {
      if (value) {
        await _initialize();
        if (!await _platform.requestPermission()) {
          throw StateError(
            'Notifications are disabled in system settings. Enable them to receive alerts.',
          );
        }
      } else {
        _pendingCount = 0;
        await _platform.cancelAll();
      }
      await _preferences?.setBool(_enabledKey, value);
      if (mounted) state = NotificationsState(enabled: value);
    } catch (error) {
      if (mounted) {
        state = NotificationsState(
          enabled: previous.enabled,
          error: error.toString().replaceFirst('Bad state: ', ''),
        );
      }
    }
  }

  Future<void> receiveDm(DmConversation conv, ChatMessage message) async {
    if (_accountChanging ||
        !_canNotify() ||
        !state.enabled ||
        message.isMine ||
        !_seen.add(message.id) ||
        !_isBackground) {
      return;
    }
    if (_seen.length > 500) _seen.remove(_seen.first);
    _pendingCount++;
    try {
      await _initialize();
      await _platform.show(1, MessageNotification.privateCount(_pendingCount));
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_accountChanging) return;
    if (state == AppLifecycleState.resumed && _pendingCount > 0) {
      _pendingCount = 0;
      unawaited(_platform.cancelAll().catchError((Object _) {}));
    }
  }

  Future<void> prepareForAccountChange() async {
    _accountChanging = true;
    _pendingCount = 0;
    _seen.clear();
    if (mounted) state = const NotificationsState(enabled: false);
    try {
      await _preferences?.setBool(_enabledKey, false);
      await _platform.cancelAll();
    } catch (_) {}
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
