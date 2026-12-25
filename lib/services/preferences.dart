import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Non-secret device preferences. Identity and keys remain in secure storage.
final preferencesProvider = Provider<SharedPreferences?>((ref) => null);
