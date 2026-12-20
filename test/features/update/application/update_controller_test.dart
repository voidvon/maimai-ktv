import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:maimai_ktv/features/update/application/app_version_source.dart';
import 'package:maimai_ktv/features/update/application/update_controller.dart';
import 'package:maimai_ktv/features/update/application/update_platform_adapter.dart';
import 'package:maimai_ktv/features/update/application/update_platform_info_source.dart';
import 'package:maimai_ktv/features/update/application/update_service.dart';
import 'package:maimai_ktv/features/update/data/update_manifest_client.dart';
import 'package:maimai_ktv/features/update/domain/app_update_info.dart';
import 'package:maimai_ktv/features/update/domain/app_version.dart';

void main() {
  test(
    'dispose during in-flight checkForUpdates exits cleanly without notifying',
    () async {
      final Completer<String> manifestCompleter = Completer<String>();
      final UpdateController controller = _buildController(
        manifestLoader: (Uri _) => manifestCompleter.future,
      );
      int notifications = 0;
      controller.addListener(() => notifications += 1);

      final Future<void> checkFuture = controller.checkForUpdates();
      expect(controller.isChecking, isTrue);
      expect(notifications, 1);

      controller.dispose();
      manifestCompleter.complete(_manifestJson);
      await checkFuture;

      expect(notifications, 1);
      expect(controller.lastResult, isNull);
      expect(controller.lastCheckedAt, isNull);
      expect(controller.currentVersion, isNull);
    },
  );

  test(
    'dispose during in-flight initialize exits cleanly without notifying',
    () async {
      final Completer<AppVersion> versionCompleter = Completer<AppVersion>();
      final UpdateController controller = _buildController(
        versionSource: _CompleterVersionSource(versionCompleter.future),
      );
      int notifications = 0;
      controller.addListener(() => notifications += 1);

      final Future<void> initFuture = controller.initialize();
      expect(controller.isInitializing, isTrue);
      expect(notifications, 1);

      controller.dispose();
      versionCompleter.complete(
        AppVersion(displayVersion: '1.0.0', buildNumber: 1),
      );
      await initFuture;

      expect(notifications, 1);
      expect(controller.currentVersion, isNull);
      expect(controller.actionErrorMessage, isNull);
    },
  );

  test('dispose during in-flight openReleasePage exits cleanly', () async {
    final Completer<bool> openReleaseCompleter = Completer<bool>();
    final UpdateController controller = _buildController(
      platformAdapter: _FakeUpdatePlatformAdapter(
        onOpenReleasePage: () => openReleaseCompleter.future,
      ),
    );
    int notifications = 0;
    controller.addListener(() => notifications += 1);

    final Future<void> openFuture = controller.openReleasePage();
    expect(controller.isOpeningUpdate, isTrue);
    expect(notifications, 1);

    controller.dispose();
    openReleaseCompleter.complete(false);
    await openFuture;

    expect(notifications, 1);
    expect(controller.actionErrorMessage, isNull);

    await controller.initialize();
    await controller.checkForUpdates();
    await controller.openUpdate();
    await controller.openReleasePage();
    expect(notifications, 1);
  });

  test(
    'dispose during in-flight openUpdate exits cleanly without notifying',
    () async {
      final Completer<bool> openUpdateCompleter = Completer<bool>();
      final UpdateController controller = _buildController(
        platformAdapter: _FakeUpdatePlatformAdapter(
          onOpenUpdate: () => openUpdateCompleter.future,
        ),
      );
      int notifications = 0;
      controller.addListener(() => notifications += 1);

      await controller.checkForUpdates();
      final int notificationsAfterCheck = notifications;

      final Future<void> openFuture = controller.openUpdate();
      expect(controller.isOpeningUpdate, isTrue);
      expect(notifications, notificationsAfterCheck + 1);

      controller.dispose();
      openUpdateCompleter.complete(false);
      await openFuture;

      expect(notifications, notificationsAfterCheck + 1);
      expect(controller.actionErrorMessage, isNull);
    },
  );
}

const String _manifestJson = '''
{
  "version": "1.0.0-alpha.8",
  "buildNumber": 8,
  "downloads": {
    "android": {
      "mode": "apk",
      "url": "https://example.com/app.apk"
    }
  }
}
''';

UpdateController _buildController({
  AppVersionSource? versionSource,
  UpdateManifestLoader? manifestLoader,
  UpdatePlatformAdapter? platformAdapter,
}) {
  return UpdateController(
    updateService: UpdateService(
      versionSource:
          versionSource ??
          _FixedVersionSource(
            AppVersion(displayVersion: '1.0.0-alpha.7', buildNumber: 7),
          ),
      manifestClient: UpdateManifestClient(
        manifestUri: Uri.parse('https://example.com/latest.json'),
        loader: manifestLoader ?? (Uri _) async => _manifestJson,
      ),
      platform: AppUpdatePlatform.android,
      platformInfoSource: const _FakePlatformInfoSource(<String>[]),
    ),
    platformAdapter: platformAdapter ?? _FakeUpdatePlatformAdapter(),
  );
}

class _FixedVersionSource implements AppVersionSource {
  const _FixedVersionSource(this.version);

  final AppVersion version;

  @override
  Future<AppVersion> readCurrentVersion() async => version;
}

class _CompleterVersionSource implements AppVersionSource {
  const _CompleterVersionSource(this.future);

  final Future<AppVersion> future;

  @override
  Future<AppVersion> readCurrentVersion() => future;
}

class _FakePlatformInfoSource implements UpdatePlatformInfoSource {
  const _FakePlatformInfoSource(this.supportedAbis);

  final List<String> supportedAbis;

  @override
  Future<List<String>> readAndroidSupportedAbis() async => supportedAbis;
}

class _FakeUpdatePlatformAdapter implements UpdatePlatformAdapter {
  _FakeUpdatePlatformAdapter({this.onOpenReleasePage, this.onOpenUpdate});

  final Future<bool> Function()? onOpenReleasePage;
  final Future<bool> Function()? onOpenUpdate;

  @override
  Future<bool> openReleasePage() async {
    final Future<bool> Function()? callback = onOpenReleasePage;
    if (callback != null) {
      return callback();
    }
    return true;
  }

  @override
  Future<bool> openUpdate(AppUpdateInfo updateInfo) async {
    final Future<bool> Function()? callback = onOpenUpdate;
    if (callback != null) {
      return callback();
    }
    return true;
  }
}
