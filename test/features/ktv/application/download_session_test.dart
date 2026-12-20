import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:maimai_ktv/core/models/song.dart';
import 'package:maimai_ktv/features/ktv/application/download_manager_models.dart';
import 'package:maimai_ktv/features/ktv/application/download_session.dart';
import 'package:maimai_ktv/features/ktv/application/download_task_store.dart';
import 'package:maimai_ktv/features/media_library/data/cloud/cloud_playback_cache.dart';
import 'package:maimai_ktv/features/media_library/data/cloud/cloud_song_download_service.dart';

import '../../../test_support/ktv_test_doubles.dart';

void main() {
  group('DownloadSession', () {
    test(
      'initialize normalizes in-flight tasks, prunes stale tasks, and persists only changes',
      () async {
        final Song downloadedSong = buildRemoteSong(
          title: '已下载',
          artist: '歌手',
          sourceId: 'webdav',
          sourceSongId: '/downloaded.mp4',
        );
        final Song inFlightSong = buildRemoteSong(
          title: '下载中',
          artist: '歌手',
          sourceId: 'webdav',
          sourceSongId: '/inflight.mp4',
        );
        final Song failedSong = buildRemoteSong(
          title: '失败任务',
          artist: '歌手',
          sourceId: 'webdav',
          sourceSongId: '/failed.mp4',
        );
        final _TrackingDownloadTaskStore store =
            _TrackingDownloadTaskStore(<DownloadingSongItem>[
              DownloadingSongItem(
                songId: downloadedSong.songId,
                sourceId: downloadedSong.sourceId,
                sourceSongId: downloadedSong.sourceSongId,
                title: downloadedSong.title,
                artist: downloadedSong.artist,
                startedAtMillis: 1,
                updatedAtMillis: 1,
                status: DownloadTaskStatus.downloading,
              ),
              DownloadingSongItem(
                songId: 'unknown-song',
                sourceId: 'missing_source',
                sourceSongId: '/unknown.mp4',
                title: '未知源',
                artist: '歌手',
                startedAtMillis: 2,
                updatedAtMillis: 2,
                status: DownloadTaskStatus.paused,
              ),
              DownloadingSongItem(
                songId: inFlightSong.songId,
                sourceId: inFlightSong.sourceId,
                sourceSongId: inFlightSong.sourceSongId,
                title: inFlightSong.title,
                artist: inFlightSong.artist,
                startedAtMillis: 3,
                updatedAtMillis: 3,
                status: DownloadTaskStatus.downloading,
                progress: 0.4,
                phaseLabel: '下载中',
                errorMessage: 'old error',
              ),
              DownloadingSongItem(
                songId: failedSong.songId,
                sourceId: failedSong.sourceId,
                sourceSongId: failedSong.sourceSongId,
                title: failedSong.title,
                artist: failedSong.artist,
                startedAtMillis: 4,
                updatedAtMillis: 4,
                status: DownloadTaskStatus.failed,
                phaseLabel: '下载失败，点击继续重试',
                errorMessage: 'network timeout',
              ),
            ]);
        final DownloadSession session = DownloadSession(
          songDownloadServices: <String, CloudSongDownloadService>{
            'webdav': _RecordingDownloadService(
              sourceId: 'webdav',
              downloadedSongs: <CloudDownloadedSongRecord>[
                CloudDownloadedSongRecord(
                  sourceId: 'webdav',
                  sourceSongId: downloadedSong.sourceSongId,
                  title: downloadedSong.title,
                  artist: downloadedSong.artist,
                  savedPath: '/tmp/downloaded.mp4',
                  savedAtMillis: 10,
                ),
              ],
            ),
          },
          downloadTaskStore: store,
          readPreferredDirectory: () => '/music',
          onTasksChanged: () {},
        );
        addTearDown(session.dispose);

        await session.initialize();

        expect(session.hasDownloadServices, isTrue);
        expect(session.downloadableSourceIds, <String>{'webdav'});
        expect(session.isSongDownloaded(downloadedSong), isTrue);
        expect(
          session.downloadedPathForSong(downloadedSong),
          '/tmp/downloaded.mp4',
        );
        expect(session.downloadingSongs, hasLength(2));

        final DownloadingSongItem normalizedInFlight = session
            .findDownloadTaskForSong(inFlightSong)!;
        expect(normalizedInFlight.status, DownloadTaskStatus.paused);
        expect(normalizedInFlight.phaseLabel, '已暂停，等待继续');
        expect(normalizedInFlight.errorMessage, isNull);
        expect(session.isSongDownloading(inFlightSong), isFalse);
        expect(
          session.downloadTaskStatusForSong(inFlightSong),
          DownloadTaskStatus.paused,
        );

        final DownloadingSongItem normalizedFailed = session
            .findDownloadTaskForSong(failedSong)!;
        expect(normalizedFailed.status, DownloadTaskStatus.paused);
        expect(normalizedFailed.phaseLabel, '下载失败，点击继续重试');
        expect(normalizedFailed.errorMessage, 'network timeout');

        expect(store.saveCount, 1);
        expect(store.lastSavedTasks, hasLength(2));

        // Second initialize with already normalized paused tasks avoids extra writes.
        final _TrackingDownloadTaskStore cleanStore =
            _TrackingDownloadTaskStore(<DownloadingSongItem>[
              normalizedInFlight,
            ]);
        final DownloadSession cleanSession = DownloadSession(
          songDownloadServices: <String, CloudSongDownloadService>{
            'webdav': _RecordingDownloadService(sourceId: 'webdav'),
          },
          downloadTaskStore: cleanStore,
          readPreferredDirectory: () => null,
          onTasksChanged: () {},
        );
        addTearDown(cleanSession.dispose);

        await cleanSession.initialize();
        expect(cleanStore.saveCount, 0);
      },
    );

    test(
      'queues downloads in FIFO order and handles cancelling/pausing waiting tasks',
      () async {
        final _RecordingDownloadService downloader = _RecordingDownloadService(
          sourceId: 'webdav',
        );
        final DownloadSession session = DownloadSession(
          songDownloadServices: <String, CloudSongDownloadService>{
            'webdav': downloader,
          },
          downloadTaskStore: _TrackingDownloadTaskStore(),
          readPreferredDirectory: () => '/music',
          onTasksChanged: () {},
          maxConcurrentDownloads: 1,
        );
        addTearDown(session.dispose);

        final Song song1 = buildRemoteSong(
          title: '歌曲1',
          artist: '歌手',
          sourceId: 'webdav',
          sourceSongId: '/song-1.mp4',
        );
        final Song song2 = buildRemoteSong(
          title: '歌曲2',
          artist: '歌手',
          sourceId: 'webdav',
          sourceSongId: '/song-2.mp4',
        );
        final Song song3 = buildRemoteSong(
          title: '歌曲3',
          artist: '歌手',
          sourceId: 'webdav',
          sourceSongId: '/song-3.mp4',
        );
        final Song song4 = buildRemoteSong(
          title: '歌曲4',
          artist: '歌手',
          sourceId: 'webdav',
          sourceSongId: '/song-4.mp4',
        );

        final Future<CloudSongDownloadResult> download1 = session
            .downloadSongToLocal(song1);
        final Future<CloudSongDownloadResult> download2 = session
            .downloadSongToLocal(song2);
        final Future<CloudSongDownloadResult> download3 = session
            .downloadSongToLocal(song3);
        final Future<CloudSongDownloadResult> download4 = session
            .downloadSongToLocal(song4);
        await pumpEventQueue();

        expect(downloader.startedSongIds, <String>['/song-1.mp4']);
        expect(session.findDownloadTaskForSong(song2)?.phaseLabel, '排队等待下载');
        expect(session.findDownloadTaskForSong(song3)?.phaseLabel, '排队等待下载');
        expect(session.findDownloadTaskForSong(song4)?.phaseLabel, '排队等待下载');
        expect(session.isSongDownloading(song1), isTrue);
        expect(session.downloadingSongIds, hasLength(4));

        final Future<Object?> download2Error = download2.then<Object?>(
          (_) => null,
          onError: (Object error) => error,
        );
        final Future<Object?> download3Error = download3.then<Object?>(
          (_) => null,
          onError: (Object error) => error,
        );

        session.cancelDownload(
          sourceId: song2.sourceId,
          sourceSongId: song2.sourceSongId,
        );
        session.pauseDownload(
          sourceId: song3.sourceId,
          sourceSongId: song3.sourceSongId,
        );

        expect(await download2Error, isA<CloudDownloadCancelledException>());
        expect(await download3Error, isA<CloudDownloadPausedException>());
        expect(session.findDownloadTaskForSong(song2), isNull);
        expect(
          session.findDownloadTaskForSong(song3)?.status,
          DownloadTaskStatus.paused,
        );
        expect(downloader.deletedPartialSongIds, <String>['/song-2.mp4']);

        downloader.complete('/song-1.mp4');
        await download1;
        await pumpEventQueue();

        expect(downloader.startedSongIds, <String>[
          '/song-1.mp4',
          '/song-4.mp4',
        ]);
        expect(
          session.findDownloadTaskForSong(song4)?.phaseLabel,
          isNot('排队等待下载'),
        );

        downloader.complete('/song-4.mp4');
        await download4;

        expect(session.downloadedSongs, hasLength(2));
        expect(session.downloadingSongs, hasLength(1));
        expect(session.downloadingSongs.single.sourceSongId, '/song-3.mp4');

        // Cancelling a paused task without an active token cleans up partials.
        session.cancelDownload(
          sourceId: song3.sourceId,
          sourceSongId: song3.sourceSongId,
        );
        await pumpEventQueue();
        expect(session.downloadingSongs, isEmpty);
        expect(downloader.deletedPartialSongIds, <String>[
          '/song-2.mp4',
          '/song-3.mp4',
        ]);
      },
    );

    test(
      'throttles rapid progress ticks on downloadProgressListenable and notifies completion callbacks',
      () async {
        final _RecordingDownloadService downloader = _RecordingDownloadService(
          sourceId: 'webdav',
        );
        int taskNotifications = 0;
        int progressNotifications = 0;
        final List<String> savedDirectories = <String>[];
        final List<String> downloadedKeys = <String>[];

        final DownloadSession session = DownloadSession(
          songDownloadServices: <String, CloudSongDownloadService>{
            'webdav': downloader,
          },
          downloadTaskStore: _TrackingDownloadTaskStore(),
          readPreferredDirectory: () => '/preferred',
          onTasksChanged: () => taskNotifications += 1,
          onPreferredDirectoryDownloadSaved: savedDirectories.add,
          onSongDownloaded: downloadedKeys.add,
        );
        addTearDown(session.dispose);
        session.downloadProgressListenable.addListener(
          () => progressNotifications += 1,
        );

        final Song song = buildRemoteSong(
          title: '进度歌曲',
          artist: '歌手',
          sourceId: 'webdav',
          sourceSongId: '/progress.mp4',
        );

        final Future<CloudSongDownloadResult> download = session
            .downloadSongToLocal(song);
        await pumpEventQueue();

        final int taskAfterStart = taskNotifications;
        final int progressAfterStart = progressNotifications;
        expect(taskAfterStart, greaterThan(0));
        expect(progressAfterStart, greaterThan(0));

        downloader.emitProgress(
          '/progress.mp4',
          const CloudDownloadProgress(phaseLabel: '下载中', value: 0.1),
        );
        downloader.emitProgress(
          '/progress.mp4',
          const CloudDownloadProgress(phaseLabel: '下载中', value: 0.35),
        );
        downloader.emitProgress(
          '/progress.mp4',
          const CloudDownloadProgress(phaseLabel: '下载中', value: 0.72),
        );
        // Immediate check: throttled notification has not fired yet.
        expect(progressNotifications, progressAfterStart);
        expect(taskNotifications, taskAfterStart);

        await Future<void>.delayed(const Duration(milliseconds: 220));

        expect(taskNotifications, taskAfterStart);
        expect(progressNotifications, progressAfterStart + 1);
        expect(session.downloadProgressForSong(song), closeTo(0.72, 0.001));
        expect(
          session.downloadingSongProgressByKey[session.buildDownloadKeyForSong(
            song,
          )],
          closeTo(0.72, 0.001),
        );

        downloader.complete('/progress.mp4', usedPreferredDirectory: true);
        await download;

        expect(taskNotifications, greaterThan(taskAfterStart));
        expect(progressNotifications, greaterThan(progressAfterStart + 1));
        expect(savedDirectories, <String>['/preferred']);
        expect(downloadedKeys, <String>[session.buildDownloadKeyForSong(song)]);
        expect(session.downloadProgressForSong(song), isNull);
        expect(session.downloadTaskStatusForSong(song), isNull);
        expect(session.isSongDownloading(song), isFalse);
        expect(session.isSongDownloaded(song), isTrue);
      },
    );

    test(
      'deleteDownloadedSong removes tracked song and notifies listener',
      () async {
        final _RecordingDownloadService downloader = _RecordingDownloadService(
          sourceId: 'webdav',
          downloadedSongs: <CloudDownloadedSongRecord>[
            const CloudDownloadedSongRecord(
              sourceId: 'webdav',
              sourceSongId: '/delete-me.mp4',
              title: '待删除',
              artist: '歌手',
              savedPath: '/tmp/delete-me.mp4',
              savedAtMillis: 100,
            ),
          ],
        );
        int taskNotifications = 0;
        final DownloadSession session = DownloadSession(
          songDownloadServices: <String, CloudSongDownloadService>{
            'webdav': downloader,
          },
          downloadTaskStore: _TrackingDownloadTaskStore(),
          readPreferredDirectory: () => null,
          onTasksChanged: () => taskNotifications += 1,
        );
        addTearDown(session.dispose);

        final Song song = buildRemoteSong(
          title: '待删除',
          artist: '歌手',
          sourceId: 'webdav',
          sourceSongId: '/delete-me.mp4',
        );
        await session.initialize();
        expect(session.isSongDownloaded(song), isTrue);

        await session.deleteDownloadedSong(
          sourceId: song.sourceId,
          sourceSongId: song.sourceSongId,
        );

        expect(downloader.deletedDownloadedSongIds, <String>['/delete-me.mp4']);
        expect(session.isSongDownloaded(song), isFalse);
        expect(session.downloadedPathForSong(song), isNull);
        expect(session.downloadedSongs, isEmpty);
        expect(session.downloadedSongKeys, isEmpty);
        expect(taskNotifications, 1);

        await expectLater(
          session.deleteDownloadedSong(
            sourceId: 'missing',
            sourceSongId: '/none.mp4',
          ),
          throwsStateError,
        );
      },
    );

    test(
      'dispose pauses active tokens, cancels waiting downloads, and suppresses late notifications',
      () async {
        final _RecordingDownloadService downloader = _RecordingDownloadService(
          sourceId: 'webdav',
        );
        int taskNotifications = 0;
        int progressNotifications = 0;
        int downloadedCallbacks = 0;
        final DownloadSession session = DownloadSession(
          songDownloadServices: <String, CloudSongDownloadService>{
            'webdav': downloader,
          },
          downloadTaskStore: _TrackingDownloadTaskStore(),
          readPreferredDirectory: () => '/music',
          onTasksChanged: () => taskNotifications += 1,
          onSongDownloaded: (_) => downloadedCallbacks += 1,
          maxConcurrentDownloads: 1,
        );
        session.downloadProgressListenable.addListener(
          () => progressNotifications += 1,
        );

        final Song activeSong = buildRemoteSong(
          title: '活跃下载',
          artist: '歌手',
          sourceId: 'webdav',
          sourceSongId: '/active.mp4',
        );
        final Song waitingSong = buildRemoteSong(
          title: '等待下载',
          artist: '歌手',
          sourceId: 'webdav',
          sourceSongId: '/waiting.mp4',
        );

        final Future<CloudSongDownloadResult> activeDownload = session
            .downloadSongToLocal(activeSong);
        final Future<CloudSongDownloadResult> waitingDownload = session
            .downloadSongToLocal(waitingSong);
        await pumpEventQueue();

        final Future<Object?> waitingError = waitingDownload.then<Object?>(
          (_) => null,
          onError: (Object error) => error,
        );

        downloader.emitProgress(
          '/active.mp4',
          const CloudDownloadProgress(phaseLabel: '下载中', value: 0.5),
        );
        final int taskBeforeDispose = taskNotifications;
        final int progressBeforeDispose = progressNotifications;

        session.dispose();

        expect(downloader.tokens['/active.mp4']?.isPaused, isTrue);
        expect(await waitingError, isA<CloudDownloadPausedException>());

        // Completing the active download after dispose must not throw or notify.
        downloader.complete('/active.mp4');
        await activeDownload;
        await Future<void>.delayed(const Duration(milliseconds: 220));

        expect(taskNotifications, taskBeforeDispose);
        expect(progressNotifications, progressBeforeDispose);
        expect(downloadedCallbacks, 0);
        await expectLater(
          session.downloadSongToLocal(activeSong),
          throwsStateError,
        );
      },
    );

    test('validates resumeDownload and supportsDownload edge cases', () async {
      final DownloadSession session = DownloadSession(
        songDownloadServices: <String, CloudSongDownloadService>{
          'webdav': _RecordingDownloadService(sourceId: 'webdav'),
        },
        downloadTaskStore: _TrackingDownloadTaskStore(),
        readPreferredDirectory: () => null,
        onTasksChanged: () {},
      );
      addTearDown(session.dispose);

      final Song unsupportedSong = buildRemoteSong(
        title: '不支持',
        artist: '歌手',
        sourceId: 'other',
        sourceSongId: '/other.mp4',
      );
      final Song supportedSong = buildRemoteSong(
        title: '支持',
        artist: '歌手',
        sourceId: 'webdav',
        sourceSongId: '/supported.mp4',
      );

      expect(session.supportsDownload(unsupportedSong), isFalse);
      expect(session.supportsDownload(supportedSong), isTrue);
      await expectLater(
        session.downloadSongToLocal(unsupportedSong),
        throwsStateError,
      );
      await expectLater(
        session.resumeDownload(
          sourceId: 'webdav',
          sourceSongId: '/missing.mp4',
        ),
        throwsStateError,
      );
      await expectLater(
        session.resumeDownload(
          sourceId: 'webdav',
          sourceSongId: '/different.mp4',
          song: supportedSong,
        ),
        throwsArgumentError,
      );
    });
  });
}

class _TrackingDownloadTaskStore extends DownloadTaskStore {
  _TrackingDownloadTaskStore([List<DownloadingSongItem>? initialTasks])
    : _tasks = List<DownloadingSongItem>.of(
        initialTasks ?? const <DownloadingSongItem>[],
      ),
      super(
        fileProvider: () async => File(
          '${Directory.systemTemp.path}/ktv-download-session-test-unused.json',
        ),
      );

  List<DownloadingSongItem> _tasks;
  int saveCount = 0;

  List<DownloadingSongItem> get lastSavedTasks =>
      List<DownloadingSongItem>.unmodifiable(_tasks);

  @override
  Future<List<DownloadingSongItem>> loadTasks() async {
    return List<DownloadingSongItem>.of(_tasks);
  }

  @override
  Future<void> saveTasks(List<DownloadingSongItem> tasks) async {
    saveCount += 1;
    _tasks = List<DownloadingSongItem>.of(tasks);
  }
}

class _RecordingDownloadService extends FakeCloudSongDownloadService {
  _RecordingDownloadService({required super.sourceId, super.downloadedSongs});

  final List<String> startedSongIds = <String>[];
  final List<String> deletedPartialSongIds = <String>[];
  final List<String> deletedDownloadedSongIds = <String>[];
  final Map<String, CloudDownloadCancellationToken> tokens =
      <String, CloudDownloadCancellationToken>{};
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
    startedSongIds.add(song.sourceSongId);
    if (cancellationToken != null) {
      tokens[song.sourceSongId] = cancellationToken;
    }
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

  void complete(String sourceSongId, {bool usedPreferredDirectory = false}) {
    _completers
        .remove(sourceSongId)
        ?.complete(
          CloudSongDownloadResult(
            savedPath: '/tmp$sourceSongId',
            usedPreferredDirectory: usedPreferredDirectory,
          ),
        );
  }

  @override
  Future<void> deletePartialDownload({
    required Song song,
    String? preferredDirectory,
  }) async {
    deletedPartialSongIds.add(song.sourceSongId);
  }

  @override
  Future<void> deleteDownloadedSong({required String sourceSongId}) async {
    deletedDownloadedSongIds.add(sourceSongId);
  }
}
