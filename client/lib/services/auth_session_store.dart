import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Stores opt-in login sessions in the operating system's secure storage.
///
/// The keep-login preference is deliberately stored separately from the
/// credential itself. No password is persisted.
class AuthSessionStore {
  AuthSessionStore._();

  static final AuthSessionStore instance = AuthSessionStore._();

  static const _keepLoginKey = 'groupim.auth.keep_logged_in';
  static const _tokenKey = 'groupim.auth.token';
  static const _userIdKey = 'groupim.auth.user_id';
  static const _nicknameKey = 'groupim.auth.nickname';

  static const FlutterSecureStorage _secureStorage = FlutterSecureStorage();

  Future<bool> get keepLoggedIn async {
    final preferences = await SharedPreferences.getInstance();
    return preferences.getBool(_keepLoginKey) ?? false;
  }

  Future<void> saveSession({
    required String token,
    required String userId,
    required String nickname,
    required bool keepLoggedIn,
  }) async {
    if (!keepLoggedIn) {
      await clearSession();
      return;
    }

    if (token.isEmpty || userId.isEmpty) {
      throw ArgumentError('A valid token and user ID are required.');
    }

    try {
      await _secureStorage.write(key: _tokenKey, value: token);
      await _secureStorage.write(key: _userIdKey, value: userId);
      await _secureStorage.write(key: _nicknameKey, value: nickname);
      final preferences = await SharedPreferences.getInstance();
      await preferences.setBool(_keepLoginKey, true);
    } catch (_) {
      await clearSession();
      rethrow;
    }
  }

  Future<Map<String, String>?> readSession() async {
    if (!await keepLoggedIn) return null;

    final values = await Future.wait<String?>([
      _secureStorage.read(key: _tokenKey),
      _secureStorage.read(key: _userIdKey),
      _secureStorage.read(key: _nicknameKey),
    ]);
    final token = values[0] ?? '';
    final userId = values[1] ?? '';
    if (token.isEmpty || userId.isEmpty) {
      await clearSession();
      return null;
    }

    return {
      'token': token,
      'userId': userId,
      'nickname': values[2] ?? userId,
    };
  }

  Future<void> clearSession() async {
    await Future.wait<void>([
      _secureStorage.delete(key: _tokenKey),
      _secureStorage.delete(key: _userIdKey),
      _secureStorage.delete(key: _nicknameKey),
    ]);
    final preferences = await SharedPreferences.getInstance();
    await preferences.setBool(_keepLoginKey, false);
  }
}
