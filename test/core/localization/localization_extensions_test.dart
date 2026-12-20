import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maimai_ktv/core/localization/localization_extensions.dart';
import 'package:maimai_ktv/core/models/artist.dart';
import 'package:maimai_ktv/features/ktv/presentation/songbook_right_column_widgets.dart';
import 'package:maimai_ktv/features/update/application/app_version_source.dart';
import 'package:maimai_ktv/features/update/application/update_controller.dart';
import 'package:maimai_ktv/features/update/application/update_platform_adapter.dart';
import 'package:maimai_ktv/features/update/application/update_service.dart';
import 'package:maimai_ktv/features/update/data/update_manifest_client.dart';
import 'package:maimai_ktv/features/update/domain/app_update_info.dart';
import 'package:maimai_ktv/features/update/domain/app_version.dart';
import 'package:maimai_ktv/features/update/domain/update_check_result.dart';
import 'package:maimai_ktv/l10n/generated/app_localizations.dart';

final RegExp _cjkPattern = RegExp(r'[\u4e00-\u9fff]');

Future<BuildContext> _pumpLocalizedContext(
  WidgetTester tester,
  Locale locale, {
  Widget? child,
}) async {
  late BuildContext capturedContext;
  await tester.pumpWidget(
    MaterialApp(
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      home: Scaffold(
        body: Builder(
          builder: (BuildContext context) {
            capturedContext = context;
            return child ?? const SizedBox.shrink();
          },
        ),
      ),
    ),
  );
  return capturedContext;
}

void main() {
  const Locale zhLocale = Locale('zh');
  const Locale zhHantLocale = Locale.fromSubtags(
    languageCode: 'zh',
    scriptCode: 'Hant',
  );
  const Locale enLocale = Locale('en');

  group('localizedDownloadPhaseLabel', () {
    const List<String> knownPhases = <String>[
      '排队等待下载',
      '准备下载',
      '下载中',
      '缓存云端文件',
      '缓存完成',
      '保存到本地',
      '继续下载',
      '继续保存到本地',
      '已暂停，等待继续',
      '缓存已暂停',
      '下载失败，点击继续重试',
      '下载完成',
    ];

    testWidgets('localizes all known phases in English with no CJK leaks', (
      WidgetTester tester,
    ) async {
      final BuildContext context = await _pumpLocalizedContext(
        tester,
        enLocale,
      );

      for (final String phase in knownPhases) {
        final String localized = context.localizedDownloadPhaseLabel(phase);
        expect(localized, isNotEmpty);
        expect(
          _cjkPattern.hasMatch(localized),
          isFalse,
          reason: 'Expected no CJK in "$localized" for phase "$phase"',
        );
      }
      expect(context.localizedDownloadPhaseLabel('自定义阶段'), '自定义阶段');
    });

    testWidgets('localizes phases in Traditional and Simplified Chinese', (
      WidgetTester tester,
    ) async {
      final BuildContext hantContext = await _pumpLocalizedContext(
        tester,
        zhHantLocale,
      );
      expect(hantContext.localizedDownloadPhaseLabel('排队等待下载'), '排隊等待下載');
      expect(hantContext.localizedDownloadPhaseLabel('缓存云端文件'), '快取雲端檔案');
      expect(hantContext.localizedDownloadPhaseLabel('保存到本地'), '儲存到本機');
      expect(
        hantContext.localizedDownloadPhaseLabel('下载失败，点击继续重试'),
        '下載失敗，點擊繼續重試',
      );
      expect(hantContext.localizedDownloadPhaseLabel('下载完成'), '下載完成');

      final BuildContext zhContext = await _pumpLocalizedContext(
        tester,
        zhLocale,
      );
      expect(zhContext.localizedDownloadPhaseLabel('排队等待下载'), '排队等待下载');
      expect(zhContext.localizedDownloadPhaseLabel('下载中'), '正在下载');
    });
  });

  group('localizedDownloadSourceLabel', () {
    testWidgets('maps known sources across locales', (
      WidgetTester tester,
    ) async {
      final BuildContext enContext = await _pumpLocalizedContext(
        tester,
        enLocale,
      );
      expect(
        enContext.localizedDownloadSourceLabel('baidu_pan'),
        'Baidu Netdisk',
      );
      expect(enContext.localizedDownloadSourceLabel('local'), 'Local');
      expect(enContext.localizedDownloadSourceLabel('webdav'), 'WebDAV');
      expect(enContext.localizedDownloadSourceLabel('smb'), 'SMB');
      expect(enContext.localizedDownloadSourceLabel('custom'), 'custom');

      final BuildContext hantContext = await _pumpLocalizedContext(
        tester,
        zhHantLocale,
      );
      expect(hantContext.localizedDownloadSourceLabel('baidu_pan'), '百度網盤');
      expect(hantContext.localizedDownloadSourceLabel('local'), '本機');

      final BuildContext zhContext = await _pumpLocalizedContext(
        tester,
        zhLocale,
      );
      expect(zhContext.localizedDownloadSourceLabel('baidu_pan'), '百度网盘');
      expect(zhContext.localizedDownloadSourceLabel('local'), '本地');
    });
  });

  group('localizedDownloadErrorSummary', () {
    testWidgets('classifies and localizes download errors across locales', (
      WidgetTester tester,
    ) async {
      final BuildContext enContext = await _pumpLocalizedContext(
        tester,
        enLocale,
      );
      expect(
        enContext.localizedDownloadErrorSummary(
          'BaiduPanUnauthorizedException: 未授权',
        ),
        'Session expired. Please sign in again.',
      );
      expect(
        enContext.localizedDownloadErrorSummary('SocketException: reset'),
        'Download failed. Please try again later.',
      );
      expect(
        enContext.localizedDownloadErrorSummary('StateError: 缺少可下载 dlink'),
        'Download failed. File unavailable.',
      );
      expect(
        enContext.localizedDownloadErrorSummary('StateError: 下载服务未启用'),
        'Download failed. Service unavailable.',
      );
      expect(
        enContext.localizedDownloadErrorSummary('unclassified failure'),
        'Download failed',
      );
      expect(
        enContext.localizedDownloadErrorSummary(null, fallback: 'Custom'),
        'Custom',
      );

      final BuildContext hantContext = await _pumpLocalizedContext(
        tester,
        zhHantLocale,
      );
      expect(
        hantContext.localizedDownloadErrorSummary('下载失败: 401'),
        '登入已失效，請重新登入',
      );
      expect(
        hantContext.localizedDownloadErrorSummary('下载失败: 503'),
        '下載失敗，請稍後重試',
      );
      expect(hantContext.localizedDownloadErrorSummary('文件不存在'), '下載失敗，檔案不可用');
      expect(
        hantContext.localizedDownloadErrorSummary('下载服务未启用'),
        '下載失敗，下載服務不可用',
      );

      final BuildContext zhContext = await _pumpLocalizedContext(
        tester,
        zhLocale,
      );
      expect(
        zhContext.localizedDownloadErrorSummary('下载失败: 401'),
        '登录已失效，请重新登录',
      );
    });
  });

  group('localizedSongTitle and localizedArtistName', () {
    testWidgets('translates only empty and fallback unknown labels', (
      WidgetTester tester,
    ) async {
      final BuildContext enContext = await _pumpLocalizedContext(
        tester,
        enLocale,
      );
      expect(enContext.localizedSongTitle(''), 'Unknown song');
      expect(enContext.localizedSongTitle('未知歌曲'), 'Unknown song');
      expect(enContext.localizedSongTitle('晴天'), '晴天');
      expect(enContext.localizedArtistName(''), 'Unknown artist');
      expect(enContext.localizedArtistName('未识别歌手'), 'Unknown artist');
      expect(enContext.localizedArtistName('未知歌手'), 'Unknown artist');
      expect(enContext.localizedArtistName('周杰伦'), '周杰伦');

      final BuildContext hantContext = await _pumpLocalizedContext(
        tester,
        zhHantLocale,
      );
      expect(hantContext.localizedSongTitle('未知歌曲'), '未知歌曲');
      expect(hantContext.localizedArtistName('未识别歌手'), '未識別歌手');
      expect(hantContext.localizedArtistName('未知歌手'), '未識別歌手');

      final BuildContext zhContext = await _pumpLocalizedContext(
        tester,
        zhLocale,
      );
      expect(zhContext.localizedSongTitle(''), '未知歌曲');
      expect(zhContext.localizedArtistName(''), '未识别歌手');
    });

    testWidgets('SongTile and ArtistTile localize unknown fallbacks in EN', (
      WidgetTester tester,
    ) async {
      await _pumpLocalizedContext(
        tester,
        enLocale,
        child: Column(
          children: const <Widget>[
            SizedBox(
              height: 56,
              width: 240,
              child: SongTile(title: '未知歌曲', subtitle: '未识别歌手 · Mandarin'),
            ),
            SizedBox(
              height: 96,
              width: 120,
              child: ArtistTile(
                artist: Artist(
                  name: '未识别歌手',
                  songCount: 3,
                  searchIndex: 'weishibiegeshou',
                ),
              ),
            ),
          ],
        ),
      );

      expect(find.text('Unknown song'), findsOneWidget);
      expect(find.text('Unknown artist · Mandarin'), findsOneWidget);
      expect(find.text('Unknown artist'), findsOneWidget);
      expect(find.text('Unk'), findsOneWidget);
      expect(find.textContaining('未识别'), findsNothing);
      expect(find.textContaining('未知歌曲'), findsNothing);
    });
  });

  group('localized update helpers', () {
    final AppVersion currentVersion = AppVersion(
      displayVersion: '1.0.0',
      buildNumber: 1,
    );
    final AppUpdateInfo androidApkUpdate = AppUpdateInfo(
      platform: AppUpdatePlatform.android,
      version: AppVersion(displayVersion: '1.2.0', buildNumber: 2),
      publishedAt: DateTime.utc(2026, 1, 1),
      requiredUpdate: false,
      notes: const <String>[],
      target: AppUpdateTarget(
        mode: AppUpdateInstallMode.apk,
        url: Uri.parse('https://example.com/app.apk'),
      ),
    );
    final AppUpdateInfo desktopUpdate = AppUpdateInfo(
      platform: AppUpdatePlatform.macos,
      version: AppVersion(displayVersion: '1.2.0', buildNumber: 2),
      publishedAt: DateTime.utc(2026, 1, 1),
      requiredUpdate: false,
      notes: const <String>[],
      target: AppUpdateTarget(
        mode: AppUpdateInstallMode.external,
        url: Uri.parse('https://example.com/release'),
      ),
    );

    UpdateController createController({
      UpdateService? service,
      UpdatePlatformAdapter? adapter,
    }) {
      return UpdateController(
        updateService:
            service ??
            _FakeUpdateService(
              currentVersion: currentVersion,
              result: UpdateCheckResult(
                state: UpdateCheckState.upToDate,
                currentVersion: currentVersion,
                updateInfo: androidApkUpdate,
                message: '当前已经是最新版本',
              ),
            ),
        platformAdapter: adapter ?? _FakeUpdatePlatformAdapter(),
      );
    }

    testWidgets('localizes summary states in English with zero CJK leaks', (
      WidgetTester tester,
    ) async {
      final BuildContext enContext = await _pumpLocalizedContext(
        tester,
        enLocale,
      );

      final UpdateController idleController = createController();
      addTearDown(idleController.dispose);
      expect(
        enContext.localizedUpdateSummary(idleController),
        'View the current version or check for updates manually.',
      );
      expect(
        enContext.localizedUpdateActionLabel(idleController),
        'View releases',
      );

      final Completer<AppVersion> initCompleter = Completer<AppVersion>();
      final UpdateController initController = createController(
        service: _FakeUpdateService(
          currentVersion: currentVersion,
          versionCompleter: initCompleter,
        ),
      );
      addTearDown(initController.dispose);
      final Future<void> initFuture = initController.initialize();
      expect(
        enContext.localizedUpdateSummary(initController),
        'Reading version information',
      );
      initCompleter.complete(currentVersion);
      await initFuture;
      expect(
        enContext.localizedUpdateSummary(initController),
        'Current version 1.0.0',
      );

      final Completer<UpdateCheckResult> checkCompleter =
          Completer<UpdateCheckResult>();
      final UpdateController checkingController = createController(
        service: _FakeUpdateService(
          currentVersion: currentVersion,
          checkCompleter: checkCompleter,
        ),
      );
      addTearDown(checkingController.dispose);
      final Future<void> checkFuture = checkingController.checkForUpdates();
      expect(
        enContext.localizedUpdateSummary(checkingController),
        'Checking for updates',
      );
      checkCompleter.complete(
        UpdateCheckResult(
          state: UpdateCheckState.updateAvailable,
          currentVersion: currentVersion,
          updateInfo: androidApkUpdate,
          message: '发现新版本 1.2.0',
        ),
      );
      await checkFuture;
      expect(
        enContext.localizedUpdateSummary(checkingController),
        'New version available: 1.2.0',
      );
      expect(
        enContext.localizedUpdateActionLabel(checkingController),
        'Download and install',
      );

      final UpdateController desktopController = createController(
        service: _FakeUpdateService(
          currentVersion: currentVersion,
          result: UpdateCheckResult(
            state: UpdateCheckState.updateAvailable,
            currentVersion: currentVersion,
            updateInfo: desktopUpdate,
            message: '发现新版本 1.2.0',
          ),
        ),
      );
      addTearDown(desktopController.dispose);
      await desktopController.checkForUpdates();
      expect(
        enContext.localizedUpdateActionLabel(desktopController),
        'Go to update',
      );

      expect(
        enContext.localizedUpdateDetails(
          UpdateCheckResult(
            state: UpdateCheckState.upToDate,
            currentVersion: currentVersion,
            updateInfo: androidApkUpdate,
            message: '当前已经是最新版本',
          ),
        ),
        'Up to date',
      );
      expect(
        enContext.localizedUpdateDetails(
          UpdateCheckResult(
            state: UpdateCheckState.unavailable,
            currentVersion: currentVersion,
            message: '当前平台尚未发布可用更新',
          ),
        ),
        'No update is available for this platform yet',
      );
      expect(
        enContext.localizedUpdateDetails(
          UpdateCheckResult(
            state: UpdateCheckState.unavailable,
            currentVersion: currentVersion,
            updateInfo: androidApkUpdate,
            message: '检测到新版本，但当前平台暂未提供更新包',
          ),
        ),
        'A new version is available, but no package is provided for this platform yet',
      );
      expect(
        enContext.localizedUpdateDetails(
          UpdateCheckResult(
            state: UpdateCheckState.unavailable,
            currentVersion: currentVersion,
            message: '更新源尚未配置',
          ),
        ),
        'Online updates are unavailable',
      );
      expect(
        enContext.localizedUpdateDetails(
          UpdateCheckResult(
            state: UpdateCheckState.failed,
            currentVersion: currentVersion,
            message: '检查更新失败：network down',
          ),
        ),
        'Update check failed',
      );
      expect(
        enContext.localizedUpdateActionError('没有可用的更新入口'),
        'No update option is available',
      );
      expect(
        enContext.localizedUpdateActionError('无法打开发布页'),
        'Could not open the release page',
      );
      expect(
        enContext.localizedUpdateActionError('读取版本信息失败：boom'),
        'Failed to read version information: boom',
      );
      expect(
        enContext.localizedUpdateActionError('打开更新入口失败：boom'),
        'Failed to open the update link: boom',
      );
      expect(
        enContext.localizedUpdateActionError('打开发布页失败：boom'),
        'Failed to open the release page: boom',
      );
      expect(
        _cjkPattern.hasMatch(enContext.localizedUpdateSummary(idleController)),
        isFalse,
      );
    });

    testWidgets(
      'localizes update helpers in Traditional and Simplified Chinese',
      (WidgetTester tester) async {
        final BuildContext hantContext = await _pumpLocalizedContext(
          tester,
          zhHantLocale,
        );
        final UpdateController hantController = createController(
          service: _FakeUpdateService(
            currentVersion: currentVersion,
            result: UpdateCheckResult(
              state: UpdateCheckState.updateAvailable,
              currentVersion: currentVersion,
              updateInfo: androidApkUpdate,
              message: '发现新版本 1.2.0',
            ),
          ),
        );
        addTearDown(hantController.dispose);
        await hantController.checkForUpdates();
        expect(
          hantContext.localizedUpdateSummary(hantController),
          '發現新版本 1.2.0',
        );
        expect(hantContext.localizedUpdateActionLabel(hantController), '下載並安裝');
        expect(
          hantContext.localizedUpdateDetails(
            UpdateCheckResult(
              state: UpdateCheckState.unavailable,
              currentVersion: currentVersion,
              updateInfo: androidApkUpdate,
              message: '检测到新版本，但当前平台暂未提供更新包',
            ),
          ),
          '偵測到新版本，但目前平台暫未提供更新套件',
        );

        final BuildContext zhContext = await _pumpLocalizedContext(
          tester,
          zhLocale,
        );
        expect(zhContext.localizedUpdateSummary(hantController), '发现新版本 1.2.0');
        expect(zhContext.localizedUpdateActionLabel(hantController), '下载并安装');
      },
    );
  });
}

class _FakeUpdateService extends UpdateService {
  _FakeUpdateService({
    required this.currentVersion,
    this.result,
    this.versionCompleter,
    this.checkCompleter,
  }) : super(
         versionSource: _FakeVersionSource(currentVersion),
         manifestClient: UpdateManifestClient(manifestUri: null),
         platform: AppUpdatePlatform.android,
       );

  final AppVersion currentVersion;
  final UpdateCheckResult? result;
  final Completer<AppVersion>? versionCompleter;
  final Completer<UpdateCheckResult>? checkCompleter;

  @override
  Future<AppVersion> readCurrentVersion() {
    if (versionCompleter != null) {
      return versionCompleter!.future;
    }
    return Future<AppVersion>.value(currentVersion);
  }

  @override
  Future<UpdateCheckResult> checkForUpdates({AppVersion? currentVersion}) {
    if (checkCompleter != null) {
      return checkCompleter!.future;
    }
    return Future<UpdateCheckResult>.value(
      result ??
          UpdateCheckResult(
            state: UpdateCheckState.upToDate,
            currentVersion: currentVersion ?? this.currentVersion,
          ),
    );
  }
}

class _FakeVersionSource implements AppVersionSource {
  const _FakeVersionSource(this.version);

  final AppVersion version;

  @override
  Future<AppVersion> readCurrentVersion() async => version;
}

class _FakeUpdatePlatformAdapter implements UpdatePlatformAdapter {
  @override
  Future<bool> openReleasePage() async => true;

  @override
  Future<bool> openUpdate(AppUpdateInfo updateInfo) async => true;
}
