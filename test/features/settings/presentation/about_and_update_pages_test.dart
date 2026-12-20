import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maimai_ktv/features/settings/presentation/about_and_update_pages.dart';
import 'package:maimai_ktv/features/update/application/app_version_source.dart';
import 'package:maimai_ktv/features/update/application/update_controller.dart';
import 'package:maimai_ktv/features/update/application/update_platform_adapter.dart';
import 'package:maimai_ktv/features/update/application/update_service.dart';
import 'package:maimai_ktv/features/update/data/update_manifest_client.dart';
import 'package:maimai_ktv/features/update/domain/app_update_info.dart';
import 'package:maimai_ktv/features/update/domain/app_version.dart';
import 'package:maimai_ktv/features/update/domain/update_check_result.dart';
import 'package:maimai_ktv/l10n/generated/app_localizations.dart';

void main() {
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

  testWidgets('UpdatePage localizes details and action button in English', (
    WidgetTester tester,
  ) async {
    final UpdateController controller = UpdateController(
      updateService: _FakeUpdateService(
        currentVersion: currentVersion,
        result: UpdateCheckResult(
          state: UpdateCheckState.updateAvailable,
          currentVersion: currentVersion,
          updateInfo: androidApkUpdate,
          message: '发现新版本 1.2.0',
        ),
      ),
      platformAdapter: _FakeUpdatePlatformAdapter(),
    );
    addTearDown(controller.dispose);
    await controller.checkForUpdates();

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        home: UpdatePage(controller: controller),
      ),
    );
    await tester.pump();

    expect(find.textContaining('New version available: 1.2.0'), findsOneWidget);
    expect(find.text('Download and install'), findsOneWidget);
    expect(find.textContaining('发现新版本'), findsNothing);
    expect(find.textContaining('下载并安装'), findsNothing);
  });

  testWidgets(
    'UpdatePage localizes missing package details and action error in Traditional Chinese',
    (WidgetTester tester) async {
      final UpdateController controller = UpdateController(
        updateService: _FakeUpdateService(
          currentVersion: currentVersion,
          result: UpdateCheckResult(
            state: UpdateCheckState.unavailable,
            currentVersion: currentVersion,
            updateInfo: androidApkUpdate,
            message: '检测到新版本，但当前平台暂未提供更新包',
          ),
        ),
        platformAdapter: _FakeUpdatePlatformAdapter(openReleaseResult: false),
      );
      addTearDown(controller.dispose);
      await controller.checkForUpdates();
      await controller.openReleasePage();

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale.fromSubtags(
            languageCode: 'zh',
            scriptCode: 'Hant',
          ),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          home: UpdatePage(controller: controller),
        ),
      );
      await tester.pump();

      expect(find.textContaining('偵測到新版本，但目前平台暫未提供更新套件'), findsOneWidget);
      expect(find.text('查看發佈頁'), findsOneWidget);
      expect(find.text('無法開啟發佈頁'), findsOneWidget);
      expect(find.textContaining('检测到新版本'), findsNothing);
      expect(find.textContaining('无法打开发布页'), findsNothing);
    },
  );
}

class _FakeUpdateService extends UpdateService {
  _FakeUpdateService({required this.currentVersion, required this.result})
    : super(
        versionSource: _FakeVersionSource(currentVersion),
        manifestClient: UpdateManifestClient(manifestUri: null),
        platform: AppUpdatePlatform.android,
      );

  final AppVersion currentVersion;
  final UpdateCheckResult result;

  @override
  Future<AppVersion> readCurrentVersion() async => currentVersion;

  @override
  Future<UpdateCheckResult> checkForUpdates({
    AppVersion? currentVersion,
  }) async => result;
}

class _FakeVersionSource implements AppVersionSource {
  const _FakeVersionSource(this.version);

  final AppVersion version;

  @override
  Future<AppVersion> readCurrentVersion() async => version;
}

class _FakeUpdatePlatformAdapter implements UpdatePlatformAdapter {
  _FakeUpdatePlatformAdapter({this.openReleaseResult = true});

  final bool openReleaseResult;

  @override
  Future<bool> openReleasePage() async => openReleaseResult;

  @override
  Future<bool> openUpdate(AppUpdateInfo updateInfo) async => true;
}
