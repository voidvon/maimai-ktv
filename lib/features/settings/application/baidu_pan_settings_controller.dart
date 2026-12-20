import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../media_library/data/baidu_pan/baidu_pan_api_client.dart';
import '../../media_library/data/baidu_pan/baidu_pan_auth_repository.dart';
import '../../media_library/data/baidu_pan/baidu_pan_models.dart';
import '../../media_library/data/baidu_pan/baidu_pan_source_config_store.dart';
import 'cloud_source_settings_controller.dart';

class BaiduPanSettingsController
    extends
        CloudSourceSettingsController<
          BaiduPanSourceConfig,
          BaiduPanAuthToken,
          BaiduPanUserInfo,
          BaiduPanQuotaInfo
        > {
  BaiduPanSettingsController({
    required BaiduPanAppCredentials appCredentials,
    required BaiduPanApiClient apiClient,
    required BaiduPanAuthRepository authRepository,
    required BaiduPanSourceConfigStore sourceConfigStore,
  }) : super(
         providerLabel: '百度网盘',
         appCredentials: appCredentials,
         authRepository: authRepository,
         sourceConfigStore: sourceConfigStore,
         loadUserInfo: apiClient.getUserInfo,
         loadQuotaInfo: apiClient.getQuota,
         configFactory: (String rootPath) {
           return BaiduPanSourceConfig(
             sourceRootId: 'baidu_pan:$rootPath',
             rootPath: rootPath,
             displayName: '百度网盘',
           );
         },
       ) {
    _authRepository = authRepository;
  }

  late final BaiduPanAuthRepository _authRepository;
  Timer? _deviceLoginTimer;
  BaiduPanDeviceCodeSession? _deviceCodeSession;
  bool _isPreparingDeviceLogin = false;
  bool _isPollingDeviceLogin = false;
  Future<void>? _deviceLoginPreparation;
  int _deviceLoginGeneration = 0;

  BaiduPanDeviceCodeSession? get deviceCodeSession => _deviceCodeSession;
  bool get isPreparingDeviceLogin => _isPreparingDeviceLogin;
  bool get hasActiveDeviceLogin =>
      _deviceCodeSession != null && !_deviceCodeSession!.isExpired;
  bool get supportsQrLogin => !kIsWeb;

  @override
  String get expiredSessionMessage => '百度网盘登录已过期，请重新扫码登录。';

  @override
  bool isAuthorizationError(Object error) {
    if (error is BaiduPanUnauthorizedException ||
        error is BaiduPanTokenExpiredException) {
      return true;
    }
    final String message = error.toString().toLowerCase();
    if (message.contains('baidupanunauthorizedexception') ||
        message.contains('baidupantokenexpiredexception') ||
        message.contains('未授权') ||
        message.contains('授权已过期') ||
        message.contains('access_denied') ||
        message.contains('expired_token')) {
      return true;
    }
    if (error is HttpException) {
      return message.contains('401') || message.contains('403');
    }
    return false;
  }

  @override
  Future<void> load() async {
    await super.load();
    if (!isDisposed && !isAuthorized && supportsQrLogin) {
      await ensureDeviceLoginSession(
        preserveErrorMessage: errorMessage != null,
      );
    }
  }

  Future<void> ensureDeviceLoginSession({
    bool forceRefresh = false,
    bool preserveErrorMessage = false,
  }) async {
    if (isDisposed) {
      return;
    }
    if (isAuthorized || !isAppConfigured || !supportsQrLogin) {
      _deviceLoginTimer?.cancel();
      _deviceCodeSession = null;
      _isPreparingDeviceLogin = false;
      return;
    }
    final BaiduPanDeviceCodeSession? currentSession = _deviceCodeSession;
    if (!forceRefresh && currentSession != null && !currentSession.isExpired) {
      _startDeviceLoginPolling();
      notifyListeners();
      return;
    }
    final Future<void>? inFlightPreparation = _deviceLoginPreparation;
    if (!forceRefresh && inFlightPreparation != null) {
      await inFlightPreparation;
      return;
    }

    final int generation = ++_deviceLoginGeneration;
    final Future<void> preparation = _prepareDeviceLoginSession(
      generation,
      preserveErrorMessage: preserveErrorMessage,
    );
    _deviceLoginPreparation = preparation;
    try {
      await preparation;
    } finally {
      if (identical(_deviceLoginPreparation, preparation)) {
        _deviceLoginPreparation = null;
      }
    }
  }

  Future<void> _prepareDeviceLoginSession(
    int generation, {
    required bool preserveErrorMessage,
  }) async {
    _deviceLoginTimer?.cancel();
    _deviceCodeSession = null;
    _isPreparingDeviceLogin = true;
    if (!preserveErrorMessage) {
      setErrorMessage(null);
    }
    notifyListeners();
    try {
      final BaiduPanDeviceCodeSession session = await _authRepository
          .createDeviceCodeSession();
      if (isDisposed || generation != _deviceLoginGeneration || isAuthorized) {
        return;
      }
      _deviceCodeSession = session;
      _startDeviceLoginPolling();
    } catch (error) {
      if (isDisposed || generation != _deviceLoginGeneration) {
        return;
      }
      setErrorMessage('生成百度网盘登录二维码失败：$error');
    } finally {
      if (!isDisposed && generation == _deviceLoginGeneration) {
        _isPreparingDeviceLogin = false;
        notifyListeners();
      }
    }
  }

  @override
  Future<void> logout() async {
    await super.logout();
    if (!isDisposed && !isAuthorized && supportsQrLogin) {
      await ensureDeviceLoginSession(forceRefresh: true);
    }
  }

  void _startDeviceLoginPolling() {
    if (isDisposed) {
      return;
    }
    final BaiduPanDeviceCodeSession? session = _deviceCodeSession;
    if (session == null || session.isExpired) {
      return;
    }
    _deviceLoginTimer?.cancel();
    _deviceLoginTimer = Timer.periodic(
      Duration(seconds: session.intervalSeconds),
      (Timer timer) {
        unawaited(_pollDeviceLogin(session, timer));
      },
    );
  }

  Future<void> _pollDeviceLogin(
    BaiduPanDeviceCodeSession session,
    Timer timer,
  ) async {
    if (isDisposed || _isPollingDeviceLogin) {
      return;
    }
    if (!identical(_deviceCodeSession, session)) {
      timer.cancel();
      return;
    }
    if (session.isExpired) {
      timer.cancel();
      _deviceCodeSession = null;
      setErrorMessage('百度网盘登录二维码已过期，请刷新二维码后重试。');
      notifyListeners();
      return;
    }

    _isPollingDeviceLogin = true;
    try {
      final BaiduPanAuthToken? token = await _authRepository
          .loginWithDeviceCode(session.deviceCode);
      if (isDisposed || token == null) {
        return;
      }
      timer.cancel();
      _deviceCodeSession = null;
      await applyAuthorizedToken(token);
    } catch (error) {
      if (isDisposed) {
        return;
      }
      timer.cancel();
      _deviceCodeSession = null;
      setErrorMessage('百度网盘登录失败：$error');
    } finally {
      _isPollingDeviceLogin = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _deviceLoginGeneration += 1;
    _deviceLoginTimer?.cancel();
    super.dispose();
  }
}
