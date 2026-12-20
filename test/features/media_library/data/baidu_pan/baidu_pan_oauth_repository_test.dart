import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maimai_ktv/features/media_library/data/baidu_pan/baidu_pan_auth_store.dart';
import 'package:maimai_ktv/features/media_library/data/baidu_pan/baidu_pan_models.dart';
import 'package:maimai_ktv/features/media_library/data/baidu_pan/baidu_pan_oauth_repository.dart';

void main() {
  test('buildAuthorizeUri includes expected baidu oauth params', () async {
    final BaiduPanOAuthRepository repository = BaiduPanOAuthRepository(
      appCredentials: const BaiduPanAppCredentials(
        appId: '122751914',
        appKey: 'app-key',
        secretKey: 'secret-key',
        signKey: 'sign-key',
      ),
      authStore: _FakeBaiduPanAuthStore(),
      httpClient: _FakeHttpClient.forJson(<String, Object?>{
        'access_token': 'token',
        'refresh_token': 'refresh',
        'expires_in': 3600,
      }),
    );

    final Uri uri = await repository.buildAuthorizeUri();

    expect(uri.host, 'openapi.baidu.com');
    expect(uri.queryParameters['response_type'], 'code');
    expect(uri.queryParameters['client_id'], 'app-key');
    expect(uri.queryParameters['redirect_uri'], 'oob');
    expect(uri.queryParameters['scope'], 'basic,netdisk');
    expect(uri.queryParameters['qrcode'], '1');
  });

  test('loginWithAuthorizationCode stores parsed token response', () async {
    final _FakeBaiduPanAuthStore authStore = _FakeBaiduPanAuthStore();
    final BaiduPanOAuthRepository repository = BaiduPanOAuthRepository(
      appCredentials: const BaiduPanAppCredentials(
        appId: '122751914',
        appKey: 'app-key',
        secretKey: 'secret-key',
        signKey: 'sign-key',
      ),
      authStore: authStore,
      httpClient: _FakeHttpClient.forJson(<String, Object?>{
        'access_token': 'token',
        'refresh_token': 'refresh',
        'expires_in': 3600,
        'scope': 'basic,netdisk',
      }),
    );

    await repository.loginWithAuthorizationCode('sample-code');

    expect(authStore.savedToken, isNotNull);
    expect(authStore.savedToken?.accessToken, 'token');
    expect(authStore.savedToken?.refreshToken, 'refresh');
    expect(authStore.savedToken?.scope, 'basic,netdisk');
  });

  test('createDeviceCodeSession parses qrcode session response', () async {
    final BaiduPanOAuthRepository repository = BaiduPanOAuthRepository(
      appCredentials: const BaiduPanAppCredentials(
        appId: '122751914',
        appKey: 'app-key',
        secretKey: 'secret-key',
        signKey: 'sign-key',
      ),
      authStore: _FakeBaiduPanAuthStore(),
      httpClient: _FakeHttpClient(
        getResponses: <_FakeResponseData>[
          _FakeResponseData(<String, Object?>{
            'device_code': 'device-code',
            'user_code': 'user-code',
            'verification_url': 'https://openapi.baidu.com/device',
            'qrcode_url': 'https://openapi.baidu.com/device/qrcode/demo',
            'expires_in': 300,
            'interval': 5,
          }),
        ],
      ),
    );

    final BaiduPanDeviceCodeSession session = await repository
        .createDeviceCodeSession();

    expect(session.deviceCode, 'device-code');
    expect(session.userCode, 'user-code');
    expect(session.verificationUrl, 'https://openapi.baidu.com/device');
    expect(session.qrcodeUrl, 'https://openapi.baidu.com/device/qrcode/demo');
    expect(session.intervalSeconds, 5);
    expect(session.isExpired, isFalse);
  });

  test(
    'loginWithDeviceCode stores token when authorization completed',
    () async {
      final _FakeBaiduPanAuthStore authStore = _FakeBaiduPanAuthStore();
      final BaiduPanOAuthRepository repository = BaiduPanOAuthRepository(
        appCredentials: const BaiduPanAppCredentials(
          appId: '122751914',
          appKey: 'app-key',
          secretKey: 'secret-key',
          signKey: 'sign-key',
        ),
        authStore: authStore,
        httpClient: _FakeHttpClient(
          postResponses: <_FakeResponseData>[
            _FakeResponseData(<String, Object?>{
              'access_token': 'token',
              'refresh_token': 'refresh',
              'expires_in': 3600,
            }),
          ],
        ),
      );

      final BaiduPanAuthToken? token = await repository.loginWithDeviceCode(
        'device-code',
      );

      expect(token, isNotNull);
      expect(authStore.savedToken?.accessToken, 'token');
      expect(authStore.savedToken?.refreshToken, 'refresh');
    },
  );

  test(
    'loginWithDeviceCode returns null while authorization pending',
    () async {
      final _FakeBaiduPanAuthStore authStore = _FakeBaiduPanAuthStore();
      final BaiduPanOAuthRepository repository = BaiduPanOAuthRepository(
        appCredentials: const BaiduPanAppCredentials(
          appId: '122751914',
          appKey: 'app-key',
          secretKey: 'secret-key',
          signKey: 'sign-key',
        ),
        authStore: authStore,
        httpClient: _FakeHttpClient(
          postResponses: <_FakeResponseData>[
            _FakeResponseData(<String, Object?>{
              'error': 'authorization_pending',
              'error_description': 'pending',
            }, statusCode: 400),
          ],
        ),
      );

      final BaiduPanAuthToken? token = await repository.loginWithDeviceCode(
        'device-code',
      );

      expect(token, isNull);
      expect(authStore.savedToken, isNull);
    },
  );

  test(
    'concurrent getValidAccessToken calls trigger only one refresh POST',
    () async {
      final Completer<void> refreshGate = Completer<void>();
      final _FakeBaiduPanAuthStore authStore = _FakeBaiduPanAuthStore(
        savedToken: _expiringToken(),
      );
      final _FakeHttpClient httpClient = _FakeHttpClient(
        postResponses: <_FakeResponseData>[
          _FakeResponseData(<String, Object?>{
            'access_token': 'refreshed-access-token',
            'refresh_token': 'refreshed-refresh-token',
            'expires_in': 3600,
          }),
        ],
        postGate: refreshGate.future,
      );
      final BaiduPanOAuthRepository repository = _buildRepository(
        authStore: authStore,
        httpClient: httpClient,
      );

      final Future<String> first = repository.getValidAccessToken();
      final Future<String> second = repository.getValidAccessToken();
      final Future<bool> hasSession = repository.hasValidSession();
      await Future<void>.delayed(Duration.zero);
      refreshGate.complete();

      final List<Object> results = await Future.wait<Object>(<Future<Object>>[
        first,
        second,
        hasSession,
      ]);

      expect(results, <Object>[
        'refreshed-access-token',
        'refreshed-access-token',
        true,
      ]);
      expect(httpClient.postCount, 1);
      expect(authStore.writeCount, 1);
      expect(authStore.savedToken?.accessToken, 'refreshed-access-token');
      expect(authStore.savedToken?.refreshToken, 'refreshed-refresh-token');
    },
  );

  test(
    'logout during in-flight refresh prevents persisting stale token',
    () async {
      final Completer<void> refreshGate = Completer<void>();
      final _FakeBaiduPanAuthStore authStore = _FakeBaiduPanAuthStore(
        savedToken: _expiringToken(),
      );
      final _FakeHttpClient httpClient = _FakeHttpClient(
        postResponses: <_FakeResponseData>[
          _FakeResponseData(<String, Object?>{
            'access_token': 'stale-refreshed-token',
            'refresh_token': 'stale-refresh-token',
            'expires_in': 3600,
          }),
        ],
        postGate: refreshGate.future,
      );
      final BaiduPanOAuthRepository repository = _buildRepository(
        authStore: authStore,
        httpClient: httpClient,
      );

      final Future<String> refreshFuture = repository.getValidAccessToken();
      await Future<void>.delayed(Duration.zero);
      await repository.logout();
      refreshGate.complete();

      await expectLater(
        refreshFuture,
        throwsA(isA<BaiduPanUnauthorizedException>()),
      );
      expect(authStore.savedToken, isNull);
      expect(authStore.writeCount, 0);
    },
  );

  test('hasValidSession logs refresh error and returns false', () async {
    final List<String> loggedMessages = <String>[];
    final DebugPrintCallback previousDebugPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message != null) {
        loggedMessages.add(message);
      }
    };
    addTearDown(() => debugPrint = previousDebugPrint);

    final _FakeBaiduPanAuthStore authStore = _FakeBaiduPanAuthStore(
      savedToken: _expiringToken(),
    );
    final BaiduPanOAuthRepository repository = _buildRepository(
      authStore: authStore,
      httpClient: _FakeHttpClient(
        postResponses: <_FakeResponseData>[
          _FakeResponseData(<String, Object?>{
            'error': 'invalid_grant',
            'error_description': 'refresh token expired',
            'access_token': 'super-secret-access',
            'refresh_token': 'super-secret-refresh',
            'session_secret': 'super-secret-session',
          }, statusCode: 400),
        ],
      ),
    );

    final bool valid = await repository.hasValidSession();

    expect(valid, isFalse);
    expect(loggedMessages, hasLength(1));
    expect(
      loggedMessages.single,
      contains('Failed to refresh Baidu Pan session:'),
    );
    expect(loggedMessages.single, contains('invalid_grant'));
    expect(loggedMessages.single, isNot(contains('super-secret-access')));
    expect(loggedMessages.single, isNot(contains('super-secret-refresh')));
    expect(loggedMessages.single, isNot(contains('super-secret-session')));
  });

  test(
    'error messages redact access_token, refresh_token, and session_secret',
    () async {
      const String secretAccess = 'secret-access-value';
      const String secretRefresh = 'secret-refresh-value';
      const String secretSession = 'secret-session-value';

      final BaiduPanOAuthRepository incompleteTokenRepo = _buildRepository(
        authStore: _FakeBaiduPanAuthStore(),
        httpClient: _FakeHttpClient(
          postResponses: <_FakeResponseData>[
            _FakeResponseData(<String, Object?>{
              'access_token': secretAccess,
              'session_secret': secretSession,
              'expires_in': 3600,
            }),
          ],
        ),
      );

      await expectLater(
        incompleteTokenRepo.loginWithAuthorizationCode('code'),
        throwsA(
          predicate<Object>((Object error) {
            final String message = error.toString();
            return message.contains('refresh_token') &&
                !message.contains(secretAccess) &&
                !message.contains(secretSession);
          }),
        ),
      );

      final BaiduPanOAuthRepository httpErrorRepo = _buildRepository(
        authStore: _FakeBaiduPanAuthStore(),
        httpClient: _FakeHttpClient(
          postResponses: <_FakeResponseData>[
            _FakeResponseData(<String, Object?>{
              'error': 'invalid_request',
              'error_description': 'bad grant',
              'access_token': secretAccess,
              'refresh_token': secretRefresh,
              'session_secret': secretSession,
            }, statusCode: 400),
          ],
        ),
      );

      await expectLater(
        httpErrorRepo.loginWithAuthorizationCode('code'),
        throwsA(
          predicate<Object>((Object error) {
            final String message = error.toString();
            return message.contains('400') &&
                message.contains('invalid_request') &&
                message.contains('bad grant') &&
                !message.contains(secretAccess) &&
                !message.contains(secretRefresh) &&
                !message.contains(secretSession);
          }),
        ),
      );

      final BaiduPanOAuthRepository rawErrorRepo = _buildRepository(
        authStore: _FakeBaiduPanAuthStore(),
        httpClient: _FakeHttpClient(
          postResponses: <_FakeResponseData>[
            _FakeResponseData.raw(
              'access_token=$secretAccess&refresh_token=$secretRefresh&session_secret=$secretSession',
              statusCode: 502,
            ),
          ],
        ),
      );

      await expectLater(
        rawErrorRepo.loginWithAuthorizationCode('code'),
        throwsA(
          predicate<Object>((Object error) {
            final String message = error.toString();
            return message.contains('502') &&
                !message.contains(secretAccess) &&
                !message.contains(secretRefresh) &&
                !message.contains(secretSession);
          }),
        ),
      );

      final BaiduPanOAuthRepository deviceCodeRepo = _buildRepository(
        authStore: _FakeBaiduPanAuthStore(),
        httpClient: _FakeHttpClient(
          getResponses: <_FakeResponseData>[
            _FakeResponseData(<String, Object?>{
              'device_code': 'secret-device-code',
              'session_secret': secretSession,
            }),
          ],
        ),
      );

      await expectLater(
        deviceCodeRepo.createDeviceCodeSession(),
        throwsA(
          predicate<Object>((Object error) {
            final String message = error.toString();
            return message.contains('user_code') &&
                message.contains('verification_url') &&
                message.contains('qrcode_url') &&
                message.contains('expires_in') &&
                !message.contains('secret-device-code') &&
                !message.contains(secretSession);
          }),
        ),
      );
    },
  );
}

BaiduPanOAuthRepository _buildRepository({
  required BaiduPanAuthStore authStore,
  required HttpClient httpClient,
}) {
  return BaiduPanOAuthRepository(
    appCredentials: const BaiduPanAppCredentials(
      appId: '122751914',
      appKey: 'app-key',
      secretKey: 'secret-key',
      signKey: 'sign-key',
    ),
    authStore: authStore,
    httpClient: httpClient,
  );
}

BaiduPanAuthToken _expiringToken() {
  return BaiduPanAuthToken(
    accessToken: 'old-access-token',
    refreshToken: 'old-refresh-token',
    expiresAtMillis: DateTime.now()
        .add(const Duration(minutes: 1))
        .millisecondsSinceEpoch,
  );
}

class _FakeBaiduPanAuthStore implements BaiduPanAuthStore {
  _FakeBaiduPanAuthStore({this.savedToken});

  BaiduPanAuthToken? savedToken;
  int writeCount = 0;

  @override
  Future<void> clearToken() async {
    savedToken = null;
  }

  @override
  Future<BaiduPanAuthToken?> readToken() async => savedToken;

  @override
  Future<void> writeToken(BaiduPanAuthToken token) async {
    writeCount += 1;
    savedToken = token;
  }
}

class _FakeHttpClient implements HttpClient {
  _FakeHttpClient({
    List<_FakeResponseData>? getResponses,
    List<_FakeResponseData>? postResponses,
    this.postGate,
  }) : _getResponses = getResponses ?? <_FakeResponseData>[],
       _postResponses = postResponses ?? <_FakeResponseData>[];

  factory _FakeHttpClient.forJson(Map<String, Object?> json) {
    return _FakeHttpClient(
      postResponses: <_FakeResponseData>[_FakeResponseData(json)],
    );
  }

  final List<_FakeResponseData> _getResponses;
  final List<_FakeResponseData> _postResponses;
  final Future<void>? postGate;
  int postCount = 0;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    return _FakeHttpClientRequest(_takeResponse(_getResponses));
  }

  @override
  Future<HttpClientRequest> postUrl(Uri url) async {
    postCount += 1;
    return _FakeHttpClientRequest(
      _takeResponse(_postResponses),
      closeGate: postGate,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  _FakeResponseData _takeResponse(List<_FakeResponseData> queue) {
    if (queue.isEmpty) {
      throw StateError('No queued fake response available');
    }
    return queue.removeAt(0);
  }
}

class _FakeHttpClientRequest implements HttpClientRequest {
  _FakeHttpClientRequest(this._responseData, {this.closeGate});

  final _FakeResponseData _responseData;
  final Future<void>? closeGate;
  int? _contentLength;

  @override
  final HttpHeaders headers = _FakeHttpHeaders();

  @override
  set contentLength(int value) {
    _contentLength = value;
  }

  @override
  Future<HttpClientResponse> close() async {
    if (closeGate != null) {
      await closeGate;
    }
    return _FakeHttpClientResponse(_responseData);
  }

  @override
  void add(List<int> data) {
    _contentLength ??= data.length;
  }

  @override
  void write(Object? object) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _FakeHttpClientResponse(this._responseData);

  final _FakeResponseData _responseData;

  @override
  int get statusCode => _responseData.statusCode;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.fromIterable(<List<int>>[
      _responseData.payload,
    ]).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpHeaders implements HttpHeaders {
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    final bool unusedPreserveHeaderCase = preserveHeaderCase;
    if (unusedPreserveHeaderCase) {
      return;
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeResponseData {
  _FakeResponseData(Map<String, Object?> json, {this.statusCode = 200})
    : payload = utf8.encode(jsonEncode(json));

  _FakeResponseData.raw(String body, {this.statusCode = 200})
    : payload = utf8.encode(body);

  final int statusCode;
  final List<int> payload;
}
