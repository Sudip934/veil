import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'app_service.dart';

/// Bridges native Android (FCM) and iOS (APNs) push device tokens into
/// Supabase `public.device_push_tokens` for zero-metadata wakeup pings.
///
/// Safe to initialize even before Firebase `google-services.json` or APNs
/// entitlements are attached — native calls degrade gracefully without errors.
class PushTokenService {
  static const _channel = MethodChannel('dev.veil.veil/push');

  static bool _initialized = false;
  static String? _lastToken;

  static String? get currentToken => _lastToken;

  static Future<void> initialize(AppService service) async {
    if (_initialized) return;
    _initialized = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onToken') {
        final token = call.arguments as String?;
        if (token != null && token.trim().isNotEmpty) {
          _lastToken = token.trim();
          await _syncToken(service, _lastToken!);
        }
      }
    });
    await syncNow(service);
  }

  static Future<bool> syncNow(AppService service) async {
    try {
      final token = await _channel.invokeMethod<String>('getToken');
      if (token != null && token.trim().isNotEmpty) {
        _lastToken = token.trim();
        await _syncToken(service, _lastToken!);
        return true;
      }
    } catch (_) {}
    return false;
  }

  static Future<void> _syncToken(AppService service, String token) async {
    if (service.myProfile == null) return;
    final platform = Platform.isIOS ? 'ios' : 'android';
    try {
      await service.registerDevicePushToken(platform: platform, token: token);
    } catch (_) {}
  }
}
