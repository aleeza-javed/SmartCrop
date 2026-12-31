import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Runtime-configurable backend address.
///
/// The APK ships with a sensible LAN default, but the Mac's IP changes when
/// the network changes (home ↔ university). Persisting the address here lets
/// the user update it from Profile without rebuilding the APK.
class ServerConfigService {
  ServerConfigService._();

  static final ServerConfigService instance = ServerConfigService._();

  static const String prefKey = 'backend_base_url';
  static const String defaultBaseUrl = 'http://10.240.252.91:5000';

  /// Current effective base URL, without a trailing slash. Every API call
  /// reads this through `CropApiService.baseUrl`, so a change applies to the
  /// next request without restarting the app.
  final ValueNotifier<String> baseUrl = ValueNotifier<String>(defaultBaseUrl);

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getString(prefKey);
      final normalized = stored == null ? null : normalize(stored);
      if (normalized != null) {
        baseUrl.value = normalized;
      }
    } catch (e) {
      // Keep the default rather than blocking app startup.
      debugPrint('ServerConfigService: load failed: $e');
    }
  }

  /// Validates and persists [raw]. Returns false when the text is not a
  /// usable http(s) base URL.
  Future<bool> set(String raw) async {
    final normalized = normalize(raw);
    if (normalized == null) return false;

    baseUrl.value = normalized;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(prefKey, normalized);
    } catch (e) {
      // The in-memory value still applies for this session.
      debugPrint('ServerConfigService: save failed: $e');
    }
    return true;
  }

  Future<void> reset() => set(defaultBaseUrl);

  /// Accepts `192.168.18.84:5000`, `http://192.168.18.84:5000/`, and
  /// `https://api.example.com`. Missing schemes default to `http`, which is
  /// what the Flask backend uses on the LAN.
  static String? normalize(String raw) {
    var value = raw.trim();
    if (value.isEmpty || RegExp(r'\s').hasMatch(value)) return null;
    if (!value.contains('://')) value = 'http://$value';

    final uri = Uri.tryParse(value);
    if (uri == null) return null;
    if (uri.scheme != 'http' && uri.scheme != 'https') return null;
    if (uri.host.isEmpty) return null;
    if (uri.hasQuery || uri.hasFragment) return null;

    var result = uri.toString();
    while (result.endsWith('/')) {
      result = result.substring(0, result.length - 1);
    }
    return result;
  }
}
