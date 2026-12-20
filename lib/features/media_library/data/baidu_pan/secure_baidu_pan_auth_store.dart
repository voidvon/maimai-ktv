import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'baidu_pan_auth_store.dart';
import 'baidu_pan_models.dart';
import 'file_baidu_pan_auth_store.dart';

class SecureBaiduPanAuthStore implements BaiduPanAuthStore {
  SecureBaiduPanAuthStore({
    FlutterSecureStorage? secureStorage,
    this.tokenKey = 'baidu_pan_auth_token',
    BaiduPanAuthStore? legacyFileStore,
  }) : _secureStorage = secureStorage ?? const FlutterSecureStorage(),
       _legacyFileStore = legacyFileStore ?? FileBaiduPanAuthStore();

  final FlutterSecureStorage _secureStorage;
  final String tokenKey;
  final BaiduPanAuthStore? _legacyFileStore;

  @override
  Future<BaiduPanAuthToken?> readToken() async {
    final String? raw = await _secureStorage.read(key: tokenKey);
    if (raw != null && raw.trim().isNotEmpty) {
      final BaiduPanAuthToken? parsed = _decodeToken(raw);
      if (parsed != null) {
        return parsed;
      }
    }

    final BaiduPanAuthStore? legacy = _legacyFileStore;
    if (legacy == null) {
      return null;
    }
    final BaiduPanAuthToken? legacyToken = await legacy.readToken();
    if (legacyToken == null) {
      return null;
    }
    await _writeToSecureStorage(legacyToken);
    await legacy.clearToken();
    return legacyToken;
  }

  @override
  Future<void> writeToken(BaiduPanAuthToken token) async {
    await _writeToSecureStorage(token);
    await _legacyFileStore?.clearToken();
  }

  @override
  Future<void> clearToken() async {
    await _secureStorage.delete(key: tokenKey);
    await _legacyFileStore?.clearToken();
  }

  Future<void> _writeToSecureStorage(BaiduPanAuthToken token) {
    final String encoded = jsonEncode(<String, Object?>{
      'accessToken': token.accessToken,
      'refreshToken': token.refreshToken,
      'expiresAtMillis': token.expiresAtMillis,
      'scope': token.scope,
      'sessionKey': token.sessionKey,
      'sessionSecret': token.sessionSecret,
    });
    return _secureStorage.write(key: tokenKey, value: encoded);
  }

  BaiduPanAuthToken? _decodeToken(String raw) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (decoded is! Map) {
      return null;
    }
    final Map<String, Object?> json = decoded.map(
      (Object? key, Object? value) => MapEntry(key.toString(), value),
    );
    final Object? rawExpires = json['expiresAtMillis'];
    final int expiresAtMillis = rawExpires is int
        ? rawExpires
        : int.tryParse(rawExpires?.toString() ?? '') ?? 0;
    return BaiduPanAuthToken(
      accessToken: json['accessToken']?.toString() ?? '',
      refreshToken: json['refreshToken']?.toString() ?? '',
      expiresAtMillis: expiresAtMillis,
      scope: json['scope']?.toString(),
      sessionKey: json['sessionKey']?.toString(),
      sessionSecret: json['sessionSecret']?.toString(),
    );
  }
}
