// "Use saved readings when the sensor is offline" (default OFF).
//
// The setting is persisted in plain SharedPreferences, so it exists and
// sticks in release builds too. The monitor reads [enabled] on every
// freshness check and UI surfaces listen to the notifier, so flipping the
// mode takes effect on the next snapshot without a restart.
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class SavedReadingsService {
  SavedReadingsService._();

  static final SavedReadingsService instance = SavedReadingsService._();

  /// SharedPreferences key. Deliberately public so resets/exports can see
  /// what persisted state the app owns.
  static const String prefKey = 'saved_readings_enabled';

  /// UI and monitor subscribe to this instead of polling the store.
  final ValueNotifier<bool> enabled = ValueNotifier(false);

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      enabled.value = prefs.getBool(prefKey) ?? false;
    } catch (e) {
      // A failed settings read keeps the default (OFF) rather than
      // blocking the app.
      debugPrint('SavedReadingsService: load failed: $e');
    }
  }

  Future<void> set(bool on) async {
    enabled.value = on;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(prefKey, on);
    } catch (e) {
      // In-memory toggle still applies this session.
      debugPrint('SavedReadingsService: save failed: $e');
    }
  }
}
