import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../../../core/models/song.dart';
import '../../media_library/data/cloud/cloud_playback_cache.dart';
import '../../media_library/data/cloud/cloud_song_download_service.dart';
import 'download_concurrency_limiter.dart';
import 'download_manager_models.dart';
import 'download_task_store.dart';

typedef PreferredDirectoryReader = String? Function();
typedef PreferredDirectoryDownloadSavedCallback =
    void Function(String directory);
typedef SongDownloadedCallback = void Function(String downloadKey);

/// Manages cloud song download orchestration, task persistence, throttling,
/// concurrency limiting, cancellation tokens, and downloaded song tracking.
class DownloadSession {
  DownloadSession({
    required Map<String, CloudSongDownloadService> songDownloadServices,
    required DownloadTaskStore downloadTaskStore,
    required PreferredDirectoryReader readPreferredDirectory,
    required VoidCallback onTasksChanged,
    PreferredDirectoryDownloadSavedCallback? onPreferredDirectoryDownloadSaved,
    SongDownloadedCallback? onSongDownloaded,
    int maxConcurrentDownloads = 2,
  }) : _songDownloadServices =
           Map<String, CloudSongDownloadService>.unmodifiable(
             songDownloadServices,
           ),
       _downloadTaskStore = downloadTaskStore,
       _readPreferredDirectory = readPreferredDirectory,
       _onTasksChanged = onTasksChanged,
       _onPreferredDirectoryDownloadSaved = onPreferredDirectoryDownloadSaved,
       _onSongDownloaded = onSongDownloaded,
       _downloadLimiter = DownloadConcurrencyLimiter(
         maxConcurrent: maxConcurrentDownloads,
       );

  final Map<String, CloudSongDownloadService> _songDownloadServices;
  final DownloadTaskStore _downloadTaskStore;
  final PreferredDirectoryReader _readPreferredDirectory;
  final VoidCallback _onTasksChanged;
  final PreferredDirectoryDownloadSavedCallback?
  _onPreferredDirectoryDownloadSaved;
  final SongDownloadedCallback? _onSongDownloaded;
  final DownloadConcurrencyLimiter _downloadLimiter;
  final _DownloadProgressNotifier _downloadProgressNotifier =
      _DownloadProgressNotifier();

  final Set<String> _downloadedSongKeys = <String>{};
  final Map<String, DownloadingSongItem> _downloadTasksByKey =
      <String, DownloadingSongItem>{};
  final Map<String, DownloadedSongItem> _downloadedSongsByKey =
      <String, DownloadedSongItem>{};
  final Map<String, CloudDownloadCancellationToken>
  _downloadCancellationTokens = <String, CloudDownloadCancellationToken>{};

  Timer? _downloadProgressSave;
  Timer? _downloadProgressNotification;
  bool _disposed = false;

  bool get hasDownloadServices => _songDownloadServices.isNotEmpty;
  Listenable get downloadProgressListenable => _downloadProgressNotifier;

  Set<String> get downloadingSongIds => Set<String>.unmodifiable(
    _downloadTasksByKey.values
        .map((DownloadingSongItem item) => item.songId)
        .toSet(),
  );

  Map<String, double> get downloadingSongProgressByKey =>
      Map<String, double>.unmodifiable(<String, double>{
        for (final DownloadingSongItem item in _downloadTasksByKey.values)
          if (item.isDownloading || item.isPaused || item.isFailed)
            buildDownloadKey(
              sourceId: item.sourceId,
              sourceSongId: item.sourceSongId,
            ): item.progress
                .clamp(0, 1)
                .toDouble(),
      });

  Map<String, DownloadTaskStatus> get downloadTaskStatusByKey =>
      Map<String, DownloadTaskStatus>.unmodifiable(<String, DownloadTaskStatus>{
        for (final DownloadingSongItem item in _downloadTasksByKey.values)
          buildDownloadKey(
            sourceId: item.sourceId,
            sourceSongId: item.sourceSongId,
          ): item.status,
      });

  Set<String> get downloadedSongKeys =>
      UnmodifiableSetView<String>(_downloadedSongKeys);

  Set<String> get downloadableSourceIds =>
      Set<String>.unmodifiable(_songDownloadServices.keys.toSet());

  List<DownloadingSongItem> get downloadingSongs {
    final List<DownloadingSongItem> items = _downloadTasksByKey.values.toList(
      growable: false,
    );
    items.sort(compareDownloadingSongItems);
    return items;
  }

  List<DownloadedSongItem> get downloadedSongs {
    final List<DownloadedSongItem> items = _downloadedSongsByKey.values.toList(
      growable: false,
    );
    items.sort(
      (DownloadedSongItem a, DownloadedSongItem b) =>
          b.savedAtMillis.compareTo(a.savedAtMillis),
    );
    return items;
  }

  static String buildDownloadKey({
    required String sourceId,
    required String sourceSongId,
  }) {
    return '$sourceId::${sourceSongId.trim()}';
  }

  String buildDownloadKeyForSong(Song song) {
    return buildDownloadKey(
      sourceId: song.sourceId,
      sourceSongId: song.sourceSongId,
    );
  }

  bool supportsDownload(Song song) {
    return _songDownloadServices.containsKey(song.sourceId);
  }

  bool isSongDownloaded(Song song) {
    return _downloadedSongKeys.contains(buildDownloadKeyForSong(song));
  }

  bool isSongDownloading(Song song) {
    return _downloadTasksByKey[buildDownloadKeyForSong(song)]?.isDownloading ??
        false;
  }

  double? downloadProgressForSong(Song song) {
    final DownloadingSongItem? item =
        _downloadTasksByKey[buildDownloadKeyForSong(song)];
    if (item == null ||
        !(item.isDownloading || item.isPaused || item.isFailed)) {
      return null;
    }
    return item.progress.clamp(0, 1).toDouble();
  }

  DownloadTaskStatus? downloadTaskStatusForSong(Song song) {
    return _downloadTasksByKey[buildDownloadKeyForSong(song)]?.status;
  }

  String? downloadedPathForKey(String downloadKey) {
    return _downloadedSongsByKey[downloadKey]?.savedPath;
  }

  String? downloadedPathForSong(Song song) {
    return downloadedPathForKey(buildDownloadKeyForSong(song));
  }

  DownloadingSongItem? findDownloadTaskForSong(Song song) {
    return _downloadTasksByKey[buildDownloadKeyForSong(song)];
  }

  Future<void> initialize() async {
    if (_disposed || _songDownloadServices.isEmpty) {
      return;
    }
    final Map<String, DownloadedSongItem> loadedSongs =
        <String, DownloadedSongItem>{};
    for (final CloudSongDownloadService service
        in _songDownloadServices.values) {
      final List<CloudDownloadedSongRecord> records = await service
          .loadDownloadedSongs();
      if (_disposed) return;
      for (final CloudDownloadedSongRecord record in records) {
        final String key = buildDownloadKey(
          sourceId: record.sourceId,
          sourceSongId: record.sourceSongId,
        );
        loadedSongs[key] = DownloadedSongItem.fromRecord(record);
      }
    }
    final List<DownloadingSongItem> storedTasks = await _downloadTaskStore
        .loadTasks();
    if (_disposed) return;

    _downloadedSongKeys
      ..clear()
      ..addAll(loadedSongs.keys);
    _downloadedSongsByKey
      ..clear()
      ..addAll(loadedSongs);
    _downloadTasksByKey.clear();

    bool shouldPersistTasks = false;
    for (final DownloadingSongItem task in storedTasks) {
      final String key = buildDownloadKey(
        sourceId: task.sourceId,
        sourceSongId: task.sourceSongId,
      );
      if (!_songDownloadServices.containsKey(task.sourceId) ||
          _downloadedSongKeys.contains(key)) {
        shouldPersistTasks = true;
        continue;
      }
      final DownloadingSongItem normalizedTask = task.copyWith(
        updatedAtMillis: DateTime.now().millisecondsSinceEpoch,
        status: DownloadTaskStatus.paused,
        phaseLabel: task.isDownloading ? '已暂停，等待继续' : task.phaseLabel,
        clearErrorMessage: task.isDownloading,
      );
      if (normalizedTask.status != task.status ||
          normalizedTask.phaseLabel != task.phaseLabel ||
          normalizedTask.errorMessage != task.errorMessage) {
        shouldPersistTasks = true;
      }
      _downloadTasksByKey[key] = normalizedTask;
    }
    if (shouldPersistTasks) {
      await _persistDownloadTasks();
    }
  }

  Future<CloudSongDownloadResult> downloadSongToLocal(Song song) async {
    if (_disposed) throw StateError('下载控制器已关闭');
    if (!supportsDownload(song)) throw StateError('下载服务未启用');
    final String downloadKey = buildDownloadKeyForSong(song);
    final DownloadingSongItem? existingTask = _downloadTasksByKey[downloadKey];
    if (existingTask != null) {
      if (existingTask.isDownloading) {
        throw StateError('这首歌曲正在下载中');
      }
      return resumeDownload(
        sourceId: song.sourceId,
        sourceSongId: song.sourceSongId,
        song: song,
      );
    }

    final int now = DateTime.now().millisecondsSinceEpoch;
    final DownloadingSongItem task = DownloadingSongItem(
      songId: song.songId,
      sourceId: song.sourceId,
      sourceSongId: song.sourceSongId,
      title: song.title,
      artist: song.artist,
      startedAtMillis: now,
      updatedAtMillis: now,
      preferredDirectory: _readPreferredDirectory(),
    );
    _downloadTasksByKey[downloadKey] = task;
    return _runDownload(task: task, song: song);
  }

  Future<CloudSongDownloadResult> resumeDownload({
    required String sourceId,
    required String sourceSongId,
    Song? song,
  }) async {
    if (_disposed) throw StateError('下载控制器已关闭');
    if (song != null &&
        (song.sourceId != sourceId || song.sourceSongId != sourceSongId)) {
      throw ArgumentError('恢复歌曲与下载任务不匹配');
    }
    final String downloadKey = buildDownloadKey(
      sourceId: sourceId,
      sourceSongId: sourceSongId,
    );
    final DownloadingSongItem? existingTask = _downloadTasksByKey[downloadKey];
    if (existingTask == null) {
      throw StateError('未找到可恢复的下载任务');
    }
    if (existingTask.isDownloading) {
      throw StateError('这首歌曲正在下载中');
    }
    final int now = DateTime.now().millisecondsSinceEpoch;
    final DownloadingSongItem nextTask = existingTask.copyWith(
      updatedAtMillis: now,
      status: DownloadTaskStatus.downloading,
      phaseLabel: existingTask.progress >= 0.8 ? '继续保存到本地' : '继续下载',
      clearErrorMessage: true,
    );
    _downloadTasksByKey[downloadKey] = nextTask;
    return _runDownload(task: nextTask, song: song ?? existingTask.toSong());
  }

  Future<CloudSongDownloadResult> _runDownload({
    required DownloadingSongItem task,
    required Song song,
  }) async {
    final CloudSongDownloadService? downloader =
        _songDownloadServices[song.sourceId];
    if (downloader == null) {
      throw StateError('${song.sourceId} 下载服务未启用');
    }
    final String downloadKey = buildDownloadKeyForSong(song);
    final CloudDownloadCancellationToken cancellationToken =
        CloudDownloadCancellationToken();
    _downloadCancellationTokens[downloadKey] = cancellationToken;
    final String? preferredDirectory =
        task.preferredDirectory ?? _readPreferredDirectory();
    bool acquiredSlot = false;
    try {
      await _persistDownloadTasks();
      if (_disposed) {
        throw const CloudDownloadPausedException();
      }
      cancellationToken.throwIfCancelled();
      final bool willWait = _downloadLimiter.isWaiting;
      if (willWait) {
        final DownloadingSongItem? current = _downloadTasksByKey[downloadKey];
        if (current != null) {
          _downloadTasksByKey[downloadKey] = current.copyWith(
            updatedAtMillis: DateTime.now().millisecondsSinceEpoch,
            phaseLabel: '排队等待下载',
          );
        }
      }
      _notifyDownloadChanged();
      if (_disposed) {
        throw const CloudDownloadPausedException();
      }
      cancellationToken.throwIfCancelled();
      acquiredSlot = await _downloadLimiter.acquire(downloadKey);
      if (!acquiredSlot || _disposed) {
        cancellationToken.throwIfCancelled();
        throw const CloudDownloadPausedException();
      }
      cancellationToken.throwIfCancelled();
      if (willWait) {
        final DownloadingSongItem? current = _downloadTasksByKey[downloadKey];
        if (current != null) {
          _downloadTasksByKey[downloadKey] = current.copyWith(
            updatedAtMillis: DateTime.now().millisecondsSinceEpoch,
            phaseLabel: task.phaseLabel,
          );
          _notifyDownloadChanged();
        }
      }
      final CloudSongDownloadResult result = await downloader.downloadSong(
        song: song,
        preferredDirectory: preferredDirectory,
        cancellationToken: cancellationToken,
        onProgress: (CloudDownloadProgress progress) {
          final DownloadingSongItem? current = _downloadTasksByKey[downloadKey];
          if (_disposed || current == null) {
            return;
          }
          _downloadTasksByKey[downloadKey] = current.copyWith(
            updatedAtMillis: DateTime.now().millisecondsSinceEpoch,
            status: DownloadTaskStatus.downloading,
            progress: progress.value,
            phaseLabel: progress.phaseLabel,
            clearErrorMessage: true,
          );
          _scheduleDownloadProgressUpdate();
        },
      );
      if (_disposed) {
        return result;
      }
      if (result.usedPreferredDirectory &&
          preferredDirectory != null &&
          preferredDirectory.trim().isNotEmpty) {
        _onPreferredDirectoryDownloadSaved?.call(preferredDirectory);
      }
      _downloadedSongKeys.add(downloadKey);
      _downloadedSongsByKey[downloadKey] = DownloadedSongItem(
        sourceId: song.sourceId,
        sourceSongId: song.sourceSongId,
        title: song.title,
        artist: song.artist,
        savedPath: result.savedPath,
        savedAtMillis: DateTime.now().millisecondsSinceEpoch,
      );
      _downloadTasksByKey.remove(downloadKey);
      await _persistDownloadTasks();
      if (!_disposed) {
        _notifyDownloadChanged();
        _onSongDownloaded?.call(downloadKey);
      }
      return result;
    } on CloudDownloadPausedException {
      final DownloadingSongItem? current = _downloadTasksByKey[downloadKey];
      if (current != null && !_disposed) {
        _downloadTasksByKey[downloadKey] = current.copyWith(
          updatedAtMillis: DateTime.now().millisecondsSinceEpoch,
          status: DownloadTaskStatus.paused,
          phaseLabel: current.progress >= 0.8 ? '已暂停，等待继续' : '缓存已暂停',
          clearErrorMessage: true,
        );
        await _persistDownloadTasks();
      }
      _notifyDownloadChanged();
      rethrow;
    } on CloudDownloadCancelledException {
      final DownloadingSongItem? removedTask = _downloadTasksByKey.remove(
        downloadKey,
      );
      if (!acquiredSlot && removedTask != null) {
        unawaited(
          downloader.deletePartialDownload(
            song: removedTask.toSong(),
            preferredDirectory: preferredDirectory,
          ),
        );
      }
      if (!_disposed) {
        await _persistDownloadTasks();
      }
      _notifyDownloadChanged();
      rethrow;
    } catch (error) {
      final DownloadingSongItem? current = _downloadTasksByKey[downloadKey];
      if (current != null && !_disposed) {
        _downloadTasksByKey[downloadKey] = current.copyWith(
          updatedAtMillis: DateTime.now().millisecondsSinceEpoch,
          status: DownloadTaskStatus.failed,
          phaseLabel: '下载失败，点击继续重试',
          errorMessage: error.toString(),
        );
        await _persistDownloadTasks();
      }
      _notifyDownloadChanged();
      rethrow;
    } finally {
      if (identical(
        _downloadCancellationTokens[downloadKey],
        cancellationToken,
      )) {
        _downloadCancellationTokens.remove(downloadKey);
      }
      if (acquiredSlot) {
        _downloadLimiter.release();
      }
    }
  }

  void pauseDownload({required String sourceId, required String sourceSongId}) {
    if (_disposed) return;
    final String downloadKey = buildDownloadKey(
      sourceId: sourceId,
      sourceSongId: sourceSongId,
    );
    _downloadCancellationTokens[downloadKey]?.pause();
    _downloadLimiter.cancelWaiting(downloadKey);
  }

  void cancelDownload({
    required String sourceId,
    required String sourceSongId,
  }) {
    if (_disposed) return;
    final String downloadKey = buildDownloadKey(
      sourceId: sourceId,
      sourceSongId: sourceSongId,
    );
    final CloudDownloadCancellationToken? token =
        _downloadCancellationTokens[downloadKey];
    if (token != null) {
      token.cancel();
      _downloadLimiter.cancelWaiting(downloadKey);
      return;
    }
    final DownloadingSongItem? task = _downloadTasksByKey.remove(downloadKey);
    if (task != null) {
      final CloudSongDownloadService? downloader =
          _songDownloadServices[task.sourceId];
      if (downloader != null) {
        unawaited(
          downloader.deletePartialDownload(
            song: task.toSong(),
            preferredDirectory: task.preferredDirectory,
          ),
        );
      }
      unawaited(_persistDownloadTasks());
      _notifyDownloadChanged();
    }
  }

  Future<void> deleteDownloadedSong({
    required String sourceId,
    required String sourceSongId,
  }) async {
    final String downloadKey = buildDownloadKey(
      sourceId: sourceId,
      sourceSongId: sourceSongId,
    );
    final CloudSongDownloadService? downloader =
        _songDownloadServices[sourceId];
    if (downloader == null) {
      throw StateError('$sourceId 下载服务未启用');
    }
    await downloader.deleteDownloadedSong(sourceSongId: sourceSongId);
    _downloadedSongKeys.remove(downloadKey);
    _downloadedSongsByKey.remove(downloadKey);
    if (!_disposed) _onTasksChanged();
  }

  void _notifyDownloadChanged() {
    _downloadProgressNotification?.cancel();
    _downloadProgressNotification = null;
    if (!_disposed) {
      _onTasksChanged();
      _downloadProgressNotifier.notify();
    }
  }

  void _scheduleDownloadProgressUpdate() {
    if (_disposed) return;
    _downloadProgressNotification ??= Timer(
      const Duration(milliseconds: 150),
      () {
        _downloadProgressNotification = null;
        if (!_disposed) _downloadProgressNotifier.notify();
      },
    );
    // A bounded checkpoint interval also handles thousands of tiny increments.
    _downloadProgressSave ??= Timer(const Duration(seconds: 2), () {
      _downloadProgressSave = null;
      if (_disposed) return;
      unawaited(
        _persistDownloadTasks().catchError((Object error) {
          debugPrint('Failed to checkpoint download progress: $error');
        }),
      );
    });
  }

  Future<void> _persistDownloadTasks() {
    _downloadProgressSave?.cancel();
    _downloadProgressSave = null;
    return _downloadTaskStore.saveTasks(
      _downloadTasksByKey.values.toList(growable: false),
    );
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _downloadProgressSave?.cancel();
    _downloadProgressSave = null;
    _downloadProgressNotification?.cancel();
    _downloadProgressNotification = null;
    for (final CloudDownloadCancellationToken token
        in _downloadCancellationTokens.values) {
      token.pause();
    }
    _downloadLimiter.cancelAllWaiting();
    _downloadProgressNotifier.dispose();
  }
}

class _DownloadProgressNotifier extends ChangeNotifier {
  void notify() => notifyListeners();
}
