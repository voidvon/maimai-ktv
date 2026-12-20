import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maimai_ktv/core/models/song.dart';
import 'package:maimai_ktv/features/ktv/application/ktv_controller.dart';
import 'package:maimai_ktv/features/media_library/data/cloud/cloud_playback_cache.dart';
import 'package:maimai_ktv/features/media_library/data/cloud/cloud_song_download_service.dart';
import 'package:maimai_ktv/features/settings/presentation/download_manager_page.dart';
import 'package:maimai_ktv/features/song_profile/data/song_profile_repository.dart';
import 'package:maimai_ktv/l10n/generated/app_localizations.dart';

import '../../../test_support/ktv_test_doubles.dart';

void main() {
  testWidgets(
    'DownloadManagerPage updates progress ticks via downloadProgressListenable without notifying KtvController',
    (WidgetTester tester) async {
      final _TickingDownloadService downloader = _TickingDownloadService(
        sourceId: 'webdav',
      );
      final KtvController controller = KtvController(
        mediaLibraryRepository: createTestMediaLibraryRepository(),
        aggregatedLibraryRepository: FakeAggregatedLibraryRepository(),
        songProfileRepository: _NoopSongProfileRepository(),
        playerController: FakePlayerController(),
        songDownloadServices: <String, CloudSongDownloadService>{
          'webdav': downloader,
        },
        downloadTaskStore: MemoryDownloadTaskStore(),
        playbackSessionStore: MemoryPlaybackSessionStore(),
      );
      addTearDown(controller.dispose);

      final Song song = buildRemoteSong(
        title: '测试下载',
        artist: '歌手',
        sourceId: 'webdav',
        sourceSongId: '/tick.mp4',
      );

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          home: DownloadManagerPage(controller: controller),
        ),
      );

      final Future<CloudSongDownloadResult> download = controller
          .downloadSongToLocal(song);
      await tester.pump();
      await tester.pump();

      int mainNotifications = 0;
      controller.addListener(() => mainNotifications += 1);

      expect(find.textContaining('0%'), findsOneWidget);

      downloader.emitProgress(
        '/tick.mp4',
        const CloudDownloadProgress(phaseLabel: '下载中', value: 0.62),
      );
      await tester.pump(const Duration(milliseconds: 180));

      expect(mainNotifications, 0);
      expect(find.textContaining('62%'), findsOneWidget);

      downloader.complete('/tick.mp4');
      await download;
      await tester.pump();
    },
  );

  testWidgets(
    'DownloadManagerPage localizes phases, source labels, errors, and unknown fallbacks in English',
    (WidgetTester tester) async {
      final _TickingDownloadService downloader = _TickingDownloadService(
        sourceId: 'baidu_pan',
      );
      final KtvController controller = KtvController(
        mediaLibraryRepository: createTestMediaLibraryRepository(),
        aggregatedLibraryRepository: FakeAggregatedLibraryRepository(),
        songProfileRepository: _NoopSongProfileRepository(),
        playerController: FakePlayerController(),
        songDownloadServices: <String, CloudSongDownloadService>{
          'baidu_pan': downloader,
        },
        downloadTaskStore: MemoryDownloadTaskStore(),
        playbackSessionStore: MemoryPlaybackSessionStore(),
      );
      addTearDown(controller.dispose);

      final Song song = buildRemoteSong(
        title: '未知歌曲',
        artist: '未识别歌手',
        sourceId: 'baidu_pan',
        sourceSongId: '/en-test.mp4',
      );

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
          home: DownloadManagerPage(controller: controller),
        ),
      );

      final Future<CloudSongDownloadResult> download = controller
          .downloadSongToLocal(song);
      await tester.pump();
      await tester.pump();

      downloader.emitProgress(
        '/en-test.mp4',
        const CloudDownloadProgress(phaseLabel: '缓存云端文件', value: 0.42),
      );
      await tester.pump(const Duration(milliseconds: 180));

      expect(find.text('Unknown artist-Unknown song'), findsOneWidget);
      expect(find.text('Source: Baidu Netdisk'), findsOneWidget);
      expect(find.textContaining('Caching cloud file'), findsOneWidget);
      expect(find.textContaining('42%'), findsOneWidget);
      expect(find.textContaining('缓存云端文件'), findsNothing);
      expect(find.textContaining('未知歌曲'), findsNothing);
      expect(find.textContaining('未识别歌手'), findsNothing);
      expect(find.textContaining('百度网盘'), findsNothing);

      downloader.fail(
        '/en-test.mp4',
        StateError('BaiduPanUnauthorizedException: 未授权'),
      );
      await expectLater(download, throwsA(isA<StateError>()));
      await tester.pump();

      expect(
        find.textContaining('Session expired. Please sign in again.'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Download failed. Tap resume to retry'),
        findsOneWidget,
      );
      expect(find.textContaining('登录已失效'), findsNothing);
    },
  );

  testWidgets(
    'DownloadManagerPage localizes phases, source labels, errors, and unknown fallbacks in Traditional Chinese',
    (WidgetTester tester) async {
      final _TickingDownloadService downloader = _TickingDownloadService(
        sourceId: 'baidu_pan',
      );
      final KtvController controller = KtvController(
        mediaLibraryRepository: createTestMediaLibraryRepository(),
        aggregatedLibraryRepository: FakeAggregatedLibraryRepository(),
        songProfileRepository: _NoopSongProfileRepository(),
        playerController: FakePlayerController(),
        songDownloadServices: <String, CloudSongDownloadService>{
          'baidu_pan': downloader,
        },
        downloadTaskStore: MemoryDownloadTaskStore(),
        playbackSessionStore: MemoryPlaybackSessionStore(),
      );
      addTearDown(controller.dispose);

      final Song song = buildRemoteSong(
        title: '未知歌曲',
        artist: '未识别歌手',
        sourceId: 'baidu_pan',
        sourceSongId: '/hant-test.mp4',
      );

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
          home: DownloadManagerPage(controller: controller),
        ),
      );

      final Future<CloudSongDownloadResult> download = controller
          .downloadSongToLocal(song);
      await tester.pump();
      await tester.pump();

      downloader.emitProgress(
        '/hant-test.mp4',
        const CloudDownloadProgress(phaseLabel: '缓存云端文件', value: 0.42),
      );
      await tester.pump(const Duration(milliseconds: 180));

      expect(find.text('未識別歌手-未知歌曲'), findsOneWidget);
      expect(find.text('來源：百度網盤'), findsOneWidget);
      expect(find.textContaining('快取雲端檔案'), findsOneWidget);
      expect(find.textContaining('缓存云端文件'), findsNothing);
      expect(find.textContaining('未识别歌手'), findsNothing);
      expect(find.textContaining('百度网盘'), findsNothing);

      downloader.fail(
        '/hant-test.mp4',
        StateError('BaiduPanUnauthorizedException: 未授权'),
      );
      await expectLater(download, throwsA(isA<StateError>()));
      await tester.pump();

      expect(find.textContaining('登入已失效，請重新登入'), findsOneWidget);
      expect(find.textContaining('下載失敗，點擊繼續重試'), findsOneWidget);
      expect(find.textContaining('登录已失效'), findsNothing);
    },
  );
}

class _NoopSongProfileRepository extends SongProfileRepository {
  @override
  Future<void> close() async {}
}

class _TickingDownloadService extends FakeCloudSongDownloadService {
  _TickingDownloadService({required super.sourceId});

  final Map<String, Completer<CloudSongDownloadResult>> _completers =
      <String, Completer<CloudSongDownloadResult>>{};
  final Map<String, void Function(CloudDownloadProgress)> _progressCallbacks =
      <String, void Function(CloudDownloadProgress)>{};

  @override
  Future<CloudSongDownloadResult> downloadSong({
    required Song song,
    String? preferredDirectory,
    void Function(CloudDownloadProgress progress)? onProgress,
    CloudDownloadCancellationToken? cancellationToken,
  }) {
    final Completer<CloudSongDownloadResult> completer =
        Completer<CloudSongDownloadResult>();
    _completers[song.sourceSongId] = completer;
    if (onProgress != null) {
      _progressCallbacks[song.sourceSongId] = onProgress;
    }
    return completer.future;
  }

  void emitProgress(String sourceSongId, CloudDownloadProgress progress) {
    _progressCallbacks[sourceSongId]?.call(progress);
  }

  void complete(String sourceSongId) {
    _completers
        .remove(sourceSongId)
        ?.complete(
          CloudSongDownloadResult(
            savedPath: '/tmp$sourceSongId',
            usedPreferredDirectory: false,
          ),
        );
  }

  void fail(String sourceSongId, Object error) {
    _completers.remove(sourceSongId)?.completeError(error);
  }
}
