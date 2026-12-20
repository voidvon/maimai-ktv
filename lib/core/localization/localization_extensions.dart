import 'package:flutter/widgets.dart';

import '../../features/ktv/application/download_manager_models.dart';
import '../../features/update/application/update_controller.dart';
import '../../features/update/domain/app_update_info.dart';
import '../../features/update/domain/app_version.dart';
import '../../features/update/domain/update_check_result.dart';
import '../../l10n/generated/app_localizations.dart';

extension AppLocalizationsContext on BuildContext {
  AppLocalizations get l10n => AppLocalizations.of(this);

  String pitchShiftLabel(int semitones) {
    if (semitones == 0) {
      return l10n.originalKey;
    }
    final String value = semitones > 0 ? '+$semitones' : '$semitones';
    return l10n.pitchShiftValue(value);
  }

  String localizedDownloadPhaseLabel(String rawPhaseLabel) {
    return switch (rawPhaseLabel.trim()) {
      '排队等待下载' => l10n.downloadPhaseQueued,
      '准备下载' => l10n.downloadPhasePreparing,
      '下载中' => l10n.downloading,
      '缓存云端文件' => l10n.downloadPhaseCaching,
      '缓存完成' => l10n.downloadPhaseCacheComplete,
      '保存到本地' => l10n.downloadPhaseSaving,
      '继续下载' => l10n.downloadPhaseResuming,
      '继续保存到本地' => l10n.downloadPhaseResumingSave,
      '已暂停，等待继续' => l10n.downloadPhasePausedWaiting,
      '缓存已暂停' => l10n.downloadPhaseCachePaused,
      '下载失败，点击继续重试' => l10n.downloadPhaseFailedRetry,
      '下载完成' => l10n.downloadComplete,
      _ => rawPhaseLabel,
    };
  }

  String localizedDownloadSourceLabel(String sourceId) {
    return switch (sourceId) {
      'baidu_pan' => l10n.baiduNetdisk,
      'webdav' => 'WebDAV',
      'smb' => 'SMB',
      'local' => l10n.local,
      _ => sourceId,
    };
  }

  String localizedDownloadErrorSummary(
    String? errorMessage, {
    String? fallback,
  }) {
    final String resolvedFallback = fallback ?? l10n.downloadFailed;
    return switch (classifyDownloadError(errorMessage)) {
      DownloadErrorKind.none || DownloadErrorKind.unknown => resolvedFallback,
      DownloadErrorKind.authExpired => l10n.downloadErrorAuthExpired,
      DownloadErrorKind.retryable => l10n.downloadErrorRetryLater,
      DownloadErrorKind.fileUnavailable => l10n.downloadErrorFileUnavailable,
      DownloadErrorKind.serviceUnavailable =>
        l10n.downloadErrorServiceUnavailable,
    };
  }

  String localizedSongTitle(String title) {
    final String normalized = title.trim();
    if (normalized.isEmpty || normalized == '未知歌曲') {
      return l10n.unknownSong;
    }
    return title;
  }

  String localizedArtistName(String artist) {
    final String normalized = artist.trim();
    if (normalized.isEmpty || normalized == '未识别歌手' || normalized == '未知歌手') {
      return l10n.unknownArtist;
    }
    return artist;
  }

  String localizedUpdateSummary(UpdateController controller) {
    if (controller.isChecking) {
      return l10n.updateChecking;
    }
    final UpdateCheckResult? result = controller.lastResult;
    if (result == null) {
      final AppVersion? currentVersion = controller.currentVersion;
      if (currentVersion != null) {
        return l10n.currentVersionLabel(currentVersion.displayVersion);
      }
      if (controller.isInitializing) {
        return l10n.updateReadingVersion;
      }
      return l10n.updateInitialMessage;
    }
    return localizedUpdateDetails(result);
  }

  String localizedUpdateActionLabel(UpdateController controller) {
    final UpdateCheckResult? result = controller.lastResult;
    final AppUpdateInfo? updateInfo = result?.updateInfo;
    if (result == null || !result.isUpdateAvailable || updateInfo == null) {
      return l10n.viewReleasePage;
    }
    if (updateInfo.platform == AppUpdatePlatform.android &&
        updateInfo.target.mode == AppUpdateInstallMode.apk) {
      return l10n.downloadAndInstall;
    }
    return l10n.goToUpdate;
  }

  String localizedUpdateDetails(UpdateCheckResult? result) {
    if (result == null) {
      return l10n.updateInitialMessage;
    }
    switch (result.state) {
      case UpdateCheckState.idle:
        return l10n.updateInitialMessage;
      case UpdateCheckState.upToDate:
        return l10n.updateStatusCurrent;
      case UpdateCheckState.updateAvailable:
        final AppUpdateInfo? updateInfo = result.updateInfo;
        if (updateInfo != null) {
          return l10n.newVersionAvailable(updateInfo.version.displayVersion);
        }
        return l10n.updateStatusAvailable;
      case UpdateCheckState.unavailable:
        final String message = result.message?.trim() ?? '';
        if (result.updateInfo != null || message == '检测到新版本，但当前平台暂未提供更新包') {
          return l10n.updatePackageMissing;
        }
        if (message == '当前平台尚未发布可用更新') {
          return l10n.updatePlatformUnavailable;
        }
        return l10n.updateStatusUnavailable;
      case UpdateCheckState.failed:
        return l10n.updateStatusFailed;
    }
  }

  String localizedUpdateActionError(String errorMessage) {
    final String normalized = errorMessage.trim();
    if (normalized == '没有可用的更新入口') {
      return l10n.updateActionNoEntry;
    }
    if (normalized == '无法打开发布页') {
      return l10n.updateActionCannotOpenReleasePage;
    }
    const String readPrefix = '读取版本信息失败：';
    if (normalized.startsWith(readPrefix)) {
      return l10n.updateActionReadVersionFailed(
        normalized.substring(readPrefix.length),
      );
    }
    const String openUpdatePrefix = '打开更新入口失败：';
    if (normalized.startsWith(openUpdatePrefix)) {
      return l10n.updateActionOpenUpdateFailed(
        normalized.substring(openUpdatePrefix.length),
      );
    }
    const String openReleasePrefix = '打开发布页失败：';
    if (normalized.startsWith(openReleasePrefix)) {
      return l10n.updateActionOpenReleasePageFailed(
        normalized.substring(openReleasePrefix.length),
      );
    }
    return errorMessage;
  }
}
