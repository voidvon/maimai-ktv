import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maimai_ktv/features/media_library/data/baidu_pan/baidu_pan_app_config.dart';
import 'package:maimai_ktv/features/media_library/data/baidu_pan/baidu_pan_auth_store.dart';
import 'package:maimai_ktv/features/media_library/data/baidu_pan/baidu_pan_models.dart';
import 'package:maimai_ktv/features/media_library/data/baidu_pan/secure_baidu_pan_auth_store.dart';

void main() {
  const BaiduPanAuthToken sampleToken = BaiduPanAuthToken(
    accessToken: 'access-abc',
    refreshToken: 'refresh-xyz',
    expiresAtMillis: 1893456000000,
    scope: 'basic,netdisk',
    sessionKey: 'session-key',
    sessionSecret: 'session-secret',
  );

  test('kBaiduPanAppCredentials does not embed plaintext credentials', () {
    expect(kBaiduPanAppCredentials.appId, isEmpty);
    expect(kBaiduPanAppCredentials.appKey, isEmpty);
    expect(kBaiduPanAppCredentials.secretKey, isEmpty);
    expect(kBaiduPanAppCredentials.signKey, isEmpty);
    expect(kBaiduPanAppCredentials.isComplete, isFalse);
  });

  test('writes, reads, and clears token in secure storage', () async {
    final _FakeFlutterSecureStorage storage = _FakeFlutterSecureStorage();
    final _MemoryBaiduPanAuthStore legacy = _MemoryBaiduPanAuthStore();
    final SecureBaiduPanAuthStore store = SecureBaiduPanAuthStore(
      secureStorage: storage,
      legacyFileStore: legacy,
    );

    await store.writeToken(sampleToken);
    final BaiduPanAuthToken? readBack = await store.readToken();

    expect(readBack, isNotNull);
    expect(readBack!.accessToken, 'access-abc');
    expect(readBack.refreshToken, 'refresh-xyz');
    expect(readBack.expiresAtMillis, 1893456000000);
    expect(readBack.scope, 'basic,netdisk');
    expect(readBack.sessionKey, 'session-key');
    expect(readBack.sessionSecret, 'session-secret');
    expect(legacy.clearCount, 1);

    await store.clearToken();
    expect(await store.readToken(), isNull);
    expect(storage.values, isEmpty);
    expect(legacy.clearCount, 2);
  });

  test(
    'migrates legacy token once and deletes legacy plaintext store',
    () async {
      final _FakeFlutterSecureStorage storage = _FakeFlutterSecureStorage();
      final _MemoryBaiduPanAuthStore legacy = _MemoryBaiduPanAuthStore(
        token: sampleToken,
      );
      final SecureBaiduPanAuthStore store = SecureBaiduPanAuthStore(
        secureStorage: storage,
        legacyFileStore: legacy,
      );

      final BaiduPanAuthToken? migrated = await store.readToken();

      expect(migrated?.accessToken, 'access-abc');
      expect(migrated?.refreshToken, 'refresh-xyz');
      expect(storage.values.containsKey('baidu_pan_auth_token'), isTrue);
      expect(legacy.token, isNull);
      expect(legacy.clearCount, 1);
      expect(legacy.readCount, 1);

      // Subsequent reads must come strictly from secure storage.
      final BaiduPanAuthToken? secondRead = await store.readToken();
      expect(secondRead?.accessToken, 'access-abc');
      expect(legacy.readCount, 1);
    },
  );

  test('writeToken clears pre-existing legacy plaintext token', () async {
    final _FakeFlutterSecureStorage storage = _FakeFlutterSecureStorage();
    final _MemoryBaiduPanAuthStore legacy = _MemoryBaiduPanAuthStore(
      token: sampleToken,
    );
    final SecureBaiduPanAuthStore store = SecureBaiduPanAuthStore(
      secureStorage: storage,
      legacyFileStore: legacy,
    );

    const BaiduPanAuthToken fresh = BaiduPanAuthToken(
      accessToken: 'access-new',
      refreshToken: 'refresh-new',
      expiresAtMillis: 1900000000000,
    );
    await store.writeToken(fresh);

    expect(legacy.token, isNull);
    expect(legacy.clearCount, 1);
    final Map<String, Object?> stored =
        jsonDecode(storage.values['baidu_pan_auth_token']!)
            as Map<String, Object?>;
    expect(stored['accessToken'], 'access-new');
  });

  test(
    'falls back to legacy token when secure storage JSON is corrupted',
    () async {
      final _FakeFlutterSecureStorage storage = _FakeFlutterSecureStorage()
        ..values['baidu_pan_auth_token'] = '{not valid json';
      final _MemoryBaiduPanAuthStore legacy = _MemoryBaiduPanAuthStore(
        token: sampleToken,
      );
      final SecureBaiduPanAuthStore store = SecureBaiduPanAuthStore(
        secureStorage: storage,
        legacyFileStore: legacy,
      );

      final BaiduPanAuthToken? recovered = await store.readToken();
      expect(recovered?.accessToken, 'access-abc');
      expect(legacy.token, isNull);
    },
  );
}

class _FakeFlutterSecureStorage extends Fake implements FlutterSecureStorage {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    return values[key];
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    values.remove(key);
  }
}

class _MemoryBaiduPanAuthStore implements BaiduPanAuthStore {
  _MemoryBaiduPanAuthStore({this.token});

  BaiduPanAuthToken? token;
  int readCount = 0;
  int clearCount = 0;

  @override
  Future<void> clearToken() async {
    clearCount += 1;
    token = null;
  }

  @override
  Future<BaiduPanAuthToken?> readToken() async {
    readCount += 1;
    return token;
  }

  @override
  Future<void> writeToken(BaiduPanAuthToken token) async {
    this.token = token;
  }
}
