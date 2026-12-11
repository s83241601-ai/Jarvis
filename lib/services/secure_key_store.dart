import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Private storage for API keys.
///
/// Keys live in the Android Keystore-backed encrypted store, not in plain
/// SharedPreferences. A key never goes into a log, a crash report or an export.
///
/// Failures are soft: if the platform store is missing (unit tests, desktop),
/// the caller falls back to the existing SharedPreferences value, so the app
/// still starts.
class SecureKeyStore {
  SecureKeyStore._();

  static const FlutterSecureStorage _storage = FlutterSecureStorage();
  static const String _prefix = 'jarvis.secure.';
  static const Duration _timeout = Duration(seconds: 5);

  /// Unit tests have no platform channel. Skip the call so a test never hangs.
  static final bool _disabled =
      Platform.environment['FLUTTER_TEST'] == 'true';

  static Future<String> read(String name) async {
    if (_disabled) return '';
    try {
      return await _storage
              .read(key: '$_prefix$name')
              .timeout(_timeout) ??
          '';
    } catch (e) {
      debugPrint('[SecureKeyStore] read failed for $name: $e');
      return '';
    }
  }

  /// Returns true when the value reached the encrypted store.
  static Future<bool> write(String name, String value) async {
    if (_disabled) return false;
    try {
      if (value.isEmpty) {
        await _storage.delete(key: '$_prefix$name').timeout(_timeout);
      } else {
        await _storage
            .write(key: '$_prefix$name', value: value)
            .timeout(_timeout);
      }
      return true;
    } catch (e) {
      debugPrint('[SecureKeyStore] write failed for $name: $e');
      return false;
    }
  }

  static Future<void> delete(String name) async {
    if (_disabled) return;
    try {
      await _storage.delete(key: '$_prefix$name').timeout(_timeout);
    } catch (_) {}
  }
}
