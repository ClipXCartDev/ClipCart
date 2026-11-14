import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Secure JWT storage (decisions §6.4 — secure token storage).
class TokenStore {
  static const _kAccess = 'cc_access';
  static const _kRefresh = 'cc_refresh';
  final FlutterSecureStorage _s = const FlutterSecureStorage();

  Future<void> save(String access, String refresh) async {
    await _s.write(key: _kAccess, value: access);
    await _s.write(key: _kRefresh, value: refresh);
  }

  Future<String?> get access => _read(_kAccess);
  Future<String?> get refresh => _read(_kRefresh);

  /// A token that cannot be decrypted is no token.
  ///
  /// Android restored this app's data from a Google backup onto a new install,
  /// but not the Keystore key it was encrypted with, and the read threw. Nothing
  /// in the store can be read once that key is gone, so all of it goes; the
  /// next sign-in writes under the key the plugin has made in its place.
  Future<String?> _read(String key) async {
    try {
      return await _s.read(key: key);
    } catch (_) {
      try {
        await _s.deleteAll();
      } catch (_) {}
      return null;
    }
  }

  Future<void> clear() async {
    await _s.delete(key: _kAccess);
    await _s.delete(key: _kRefresh);
  }
}
