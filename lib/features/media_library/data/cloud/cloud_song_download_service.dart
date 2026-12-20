import 'dart:io';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../../../core/async/serial_task_queue.dart';
import '../../../../core/persistence/atomic_json_store.dart';

import 'package:path/path.dart' as path;

import '../../../../core/models/song.dart';
import '../android_storage_data_source.dart';
import 'cloud_playback_cache.dart';

class CloudSongDownloadResult {
  const CloudSongDownloadResult({
    required this.savedPath,
    required this.usedPreferredDirectory,
  });

  final String savedPath;
  final bool usedPreferredDirectory;
}

class CloudDownloadedSongRecord {
  const CloudDownloadedSongRecord({
    required this.sourceId,
    required this.sourceSongId,
    required this.title,
    required this.artist,
    required this.savedPath,
    required this.savedAtMillis,
  });

  final String sourceId;
  final String sourceSongId;
  final String title;
  final String artist;
  final String savedPath;
  final int savedAtMillis;
}

class CloudDownloadProgress {
  const CloudDownloadProgress({required this.phaseLabel, required this.value});

  final String phaseLabel;
  final double value;
}

typedef CloudJsonMapReader = Future<Map<String, Object?>?> Function(File file);
typedef CloudJsonMapWriter =
    Future<void> Function(File file, Map<String, Object?> data);

class CloudSongDownloadService {
  CloudSongDownloadService({
    required this.sourceId,
    required CloudPlaybackCache playbackCache,
    required Future<Directory> Function() fallbackDirectoryProvider,
    required Future<File> Function() downloadIndexFileProvider,
    AndroidStorageDataSource? androidStorageDataSource,
    CloudJsonMapReader? jsonMapReader,
    CloudJsonMapWriter? jsonMapWriter,
    this.defaultFileStem = 'cloud_song',
  }) : _playbackCache = playbackCache,
       _fallbackDirectoryProvider = fallbackDirectoryProvider,
       _downloadIndexFileProvider = downloadIndexFileProvider,
       _androidStorageDataSource =
           androidStorageDataSource ?? AndroidStorageDataSource(),
       _jsonMapReader = jsonMapReader,
       _jsonMapWriter = jsonMapWriter;

  final String sourceId;
  final CloudPlaybackCache _playbackCache;
  final Future<Directory> Function() _fallbackDirectoryProvider;
  final Future<File> Function() _downloadIndexFileProvider;
  final AndroidStorageDataSource _androidStorageDataSource;
  final CloudJsonMapReader? _jsonMapReader;
  final CloudJsonMapWriter? _jsonMapWriter;
  final String defaultFileStem;

  // Lock the entire read/modify/write transaction, including pruning and deletion.
  static final Map<String, SerialTaskQueue> _indexQueues = {};
  static final SerialTaskQueue _fileCommits = SerialTaskQueue();
  static final Set<String> _activeCopies = {};

  File _partialFile(Directory directory, Song song) {
    final identity = sha256.convert(
      utf8.encode(jsonEncode([song.sourceId, song.sourceSongId.trim()])),
    );
    return File(path.join(directory.path, '.ktv_downloads', '$identity.part'));
  }

  static final Map<String, int> _indexUsers = {};

  Future<T> _withIndex<T>(Future<T> Function(File file) action) async {
    final file = await _downloadIndexFileProvider();
    final key = file.absolute.path;
    final queue = _indexQueues.putIfAbsent(key, SerialTaskQueue.new);
    _indexUsers[key] = (_indexUsers[key] ?? 0) + 1;
    try {
      return await queue.run(() => action(file));
    } finally {
      final remaining = _indexUsers[key]! - 1;
      if (remaining == 0) {
        _indexUsers.remove(key);
        _indexQueues.remove(key);
      } else {
        _indexUsers[key] = remaining;
      }
    }
  }

  Future<Set<String>> loadDownloadedSourceSongIds() async {
    final List<CloudDownloadedSongRecord> records = await loadDownloadedSongs();
    return records
        .map((CloudDownloadedSongRecord record) => record.sourceSongId)
        .toSet();
  }

  Future<List<CloudDownloadedSongRecord>> loadDownloadedSongs() =>
      _withIndex(_loadDownloadedSongs);

  Future<List<CloudDownloadedSongRecord>> _loadDownloadedSongs(
    File file,
  ) async {
    final Map<String, _DownloadIndexEntry> entries = await _loadDownloadIndex(
      file,
    );
    final List<CloudDownloadedSongRecord> records =
        <CloudDownloadedSongRecord>[];
    bool changed = false;

    for (final _DownloadIndexEntry entry in entries.values) {
      final String savedPath = entry.savedPath.trim();
      if (savedPath.isEmpty || !await File(savedPath).exists()) {
        changed = true;
        continue;
      }
      records.add(
        CloudDownloadedSongRecord(
          sourceId: sourceId,
          sourceSongId: entry.sourceSongId,
          title: entry.title,
          artist: entry.artist,
          savedPath: savedPath,
          savedAtMillis: entry.savedAtMillis,
        ),
      );
    }

    if (changed) {
      await _saveDownloadIndex(file, <String, _DownloadIndexEntry>{
        for (final CloudDownloadedSongRecord record in records)
          record.sourceSongId: _DownloadIndexEntry(
            sourceSongId: record.sourceSongId,
            title: record.title,
            artist: record.artist,
            savedPath: record.savedPath,
            savedAtMillis: record.savedAtMillis,
          ),
      });
    }

    records.sort(
      (CloudDownloadedSongRecord a, CloudDownloadedSongRecord b) =>
          b.savedAtMillis.compareTo(a.savedAtMillis),
    );
    return records;
  }

  Future<CloudSongDownloadResult> downloadSong({
    required Song song,
    String? preferredDirectory,
    void Function(CloudDownloadProgress progress)? onProgress,
    CloudDownloadCancellationToken? cancellationToken,
  }) async {
    if (song.sourceId != sourceId) {
      throw StateError('仅支持下载 $sourceId 歌曲: ${song.songId}');
    }
    cancellationToken?.throwIfCancelled();
    onProgress?.call(const CloudDownloadProgress(phaseLabel: '准备下载', value: 0));

    final CloudCachedMedia media = await _playbackCache.resolve(
      song: song,
      sourceSongId: song.sourceSongId,
      onProgress: (double progress) {
        onProgress?.call(
          CloudDownloadProgress(
            phaseLabel: '缓存云端文件',
            value: progress.clamp(0, 1) * 0.8,
          ),
        );
      },
      cancellationToken: cancellationToken,
    );
    cancellationToken?.throwIfCancelled();
    onProgress?.call(
      const CloudDownloadProgress(phaseLabel: '缓存完成', value: 0.8),
    );
    final File sourceFile = File(media.localPath);
    if (!await sourceFile.exists()) {
      throw StateError('$sourceId 缓存文件不存在: ${sourceFile.path}');
    }

    final _ResolvedTargetDirectory target = await _resolveTargetDirectory(
      preferredDirectory,
    );
    final _ResolvedDestinationFiles destination =
        await _resolveDestinationFiles(
          directory: target.directory,
          song: song,
          sourceFile: sourceFile,
        );
    final partialKey = destination.tempFile.absolute.path;
    if (!_activeCopies.add(partialKey)) {
      throw StateError('这首歌曲正在保存到本地');
    }
    late final File savedFile;
    try {
      await _copyFileWithProgress(
        sourceFile: sourceFile,
        destinationFile: destination.tempFile,
        onProgress: (double progress) {
          onProgress?.call(
            CloudDownloadProgress(
              phaseLabel: '保存到本地',
              value: 0.8 + progress.clamp(0, 1) * 0.2,
            ),
          );
        },
        cancellationToken: cancellationToken,
      );
      savedFile = await _fileCommits.run(() async {
        cancellationToken?.throwIfCancelled();
        // Resolve the visible name at commit time so simultaneous downloads
        // cannot reserve the same destination while their copies are running.
        final resolved = await _resolveDestinationFiles(
          directory: target.directory,
          song: song,
          sourceFile: sourceFile,
        );
        return destination.tempFile.rename(resolved.finalFile.path);
      });
      await _recordDownloadedSong(
        _DownloadIndexEntry(
          sourceSongId: song.sourceSongId,
          title: song.title,
          artist: song.artist,
          savedPath: savedFile.path,
          savedAtMillis: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      await _removeRedundantCacheFile(
        sourceFile: sourceFile,
        savedFile: savedFile,
      );
    } on CloudDownloadCancelledException {
      if (await destination.tempFile.exists()) {
        await destination.tempFile.delete();
      }
      rethrow;
    } finally {
      _activeCopies.remove(partialKey);
    }
    onProgress?.call(const CloudDownloadProgress(phaseLabel: '下载完成', value: 1));

    return CloudSongDownloadResult(
      savedPath: savedFile.path,
      usedPreferredDirectory: target.usedPreferredDirectory,
    );
  }

  Future<_ResolvedTargetDirectory> _resolveTargetDirectory(
    String? preferredDirectory,
  ) async {
    final String normalizedPreferredDirectory =
        preferredDirectory?.trim() ?? '';
    if (normalizedPreferredDirectory.isNotEmpty &&
        !_androidStorageDataSource.isDocumentTreeUri(
          normalizedPreferredDirectory,
        )) {
      final Directory directory = Directory(normalizedPreferredDirectory);
      if (!await directory.exists()) {
        await directory.create(recursive: true);
      }
      return _ResolvedTargetDirectory(
        directory: directory,
        usedPreferredDirectory: true,
      );
    }

    return _ResolvedTargetDirectory(
      directory: await _fallbackDirectoryProvider(),
      usedPreferredDirectory: false,
    );
  }

  Future<void> deleteDownloadedSong({required String sourceSongId}) =>
      _withIndex((file) => _deleteDownloadedSong(file, sourceSongId));

  Future<void> _deleteDownloadedSong(File file, String sourceSongId) async {
    final Map<String, _DownloadIndexEntry> index = await _loadDownloadIndex(
      file,
    );
    final _DownloadIndexEntry? entry = index[sourceSongId];
    if (entry == null) {
      return;
    }
    final String savedPath = entry.savedPath.trim();
    if (savedPath.isNotEmpty) {
      final File file = File(savedPath);
      if (await file.exists()) {
        await file.delete();
      }
    }
    index.remove(sourceSongId);
    await _saveDownloadIndex(file, index);
  }

  Future<void> deletePartialDownload({
    required Song song,
    String? preferredDirectory,
  }) async {
    final _ResolvedTargetDirectory target = await _resolveTargetDirectory(
      preferredDirectory,
    );
    final partial = _partialFile(target.directory, song);
    if (_activeCopies.contains(partial.absolute.path)) {
      throw StateError('请先停止正在保存的下载任务');
    }
    if (await partial.exists()) await partial.delete();
    // Legacy title-based partials have no reliable owner. Leave them intact
    // rather than deleting or resuming another version of the same song.
  }

  Future<_ResolvedDestinationFiles> _resolveDestinationFiles({
    required Directory directory,
    required Song song,
    required File sourceFile,
  }) async {
    final String extension = path.extension(sourceFile.path).trim().isEmpty
        ? '.mp4'
        : path.extension(sourceFile.path);
    final String fileStem = _sanitizeFileName(
      '${song.artist} - ${song.title}'.trim(),
    );

    int suffix = 0;
    while (true) {
      final String candidatePath = path.join(
        directory.path,
        suffix == 0 ? '$fileStem$extension' : '$fileStem ($suffix)$extension',
      );
      final File finalFile = File(candidatePath);
      final File tempFile = _partialFile(directory, song);
      if (!await finalFile.exists()) {
        return _ResolvedDestinationFiles(
          finalFile: finalFile,
          tempFile: tempFile,
        );
      }
      suffix += 1;
    }
  }

  Future<void> _copyFileWithProgress({
    required File sourceFile,
    required File destinationFile,
    void Function(double progress)? onProgress,
    CloudDownloadCancellationToken? cancellationToken,
  }) async {
    await destinationFile.parent.create(recursive: true);
    final int totalBytes = await sourceFile.length();
    int writtenBytes = 0;
    if (await destinationFile.exists()) {
      writtenBytes = await destinationFile.length();
      if (writtenBytes > totalBytes) {
        await destinationFile.delete();
        writtenBytes = 0;
      }
    }
    final Stream<List<int>> stream = sourceFile.openRead(writtenBytes);
    final RandomAccessFile writer = await destinationFile.open(
      mode: FileMode.writeOnlyAppend,
    );
    bool discardPartial = false;
    try {
      cancellationToken?.throwIfCancelled();
      if (totalBytes > 0) {
        onProgress?.call(writtenBytes / totalBytes);
      }
      await for (final List<int> chunk in stream) {
        cancellationToken?.throwIfCancelled();
        // Await disk writes so slow storage cannot buffer the whole song.
        await writer.writeFrom(chunk);
        writtenBytes += chunk.length;
        if (totalBytes > 0) {
          onProgress?.call(writtenBytes / totalBytes);
        }
      }
      cancellationToken?.throwIfCancelled();
      if (writtenBytes != totalBytes) {
        discardPartial = true;
        throw FileSystemException('下载期间源文件大小发生变化，请重试', sourceFile.path);
      }
      await writer.flush();
    } on CloudDownloadCancelledException {
      discardPartial = true;
      rethrow;
    } finally {
      // Close the writer before deletion, including on Windows.
      try {
        await writer.close();
      } finally {
        if (discardPartial && await destinationFile.exists()) {
          await destinationFile.delete();
        }
      }
    }
  }

  Future<void> _removeRedundantCacheFile({
    required File sourceFile,
    required File savedFile,
  }) async {
    final String sourcePath = await _canonicalPath(sourceFile);
    final String savedPath = await _canonicalPath(savedFile);
    if (sourcePath == savedPath) {
      return;
    }
    try {
      if (await sourceFile.exists()) {
        await sourceFile.delete();
      }
    } on FileSystemException {
      // Best-effort cleanup; ignore locked/in-use files (e.g., on Windows).
    }
  }

  Future<String> _canonicalPath(File file) async {
    try {
      return await file.resolveSymbolicLinks();
    } on FileSystemException {
      return path.normalize(file.absolute.path);
    }
  }

  String _sanitizeFileName(String value) {
    final String sanitized = value.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final String trimmed = sanitized.trim();
    return trimmed.isEmpty ? defaultFileStem : trimmed;
  }

  Future<void> _recordDownloadedSong(_DownloadIndexEntry entry) =>
      _withIndex((file) async {
        final Map<String, _DownloadIndexEntry> index = await _loadDownloadIndex(
          file,
        );
        index[entry.sourceSongId] = entry;
        await _saveDownloadIndex(file, index);
      });

  Future<Map<String, _DownloadIndexEntry>> _loadDownloadIndex(File file) async {
    final Map<String, Object?>? json = _jsonMapReader == null
        ? await AtomicJsonStore(() async => file).read()
        : await _jsonMapReader(file);
    if (json == null) {
      return <String, _DownloadIndexEntry>{};
    }
    final Object? songsObject = json['songs'];
    if (songsObject is Map) {
      return <String, _DownloadIndexEntry>{
        for (final MapEntry<Object?, Object?> entry in songsObject.entries)
          if (entry.key?.toString().trim().isNotEmpty ?? false)
            entry.key.toString(): _parseStructuredIndexEntry(
              sourceSongId: entry.key.toString(),
              raw: entry.value,
            ),
      };
    }

    return <String, _DownloadIndexEntry>{
      for (final MapEntry<String, Object?> entry in json.entries)
        if (entry.key.trim().isNotEmpty &&
            (entry.value?.toString().trim().isNotEmpty ?? false) &&
            entry.key != 'version' &&
            entry.key != 'songs')
          entry.key: _DownloadIndexEntry(
            sourceSongId: entry.key,
            title: '',
            artist: '',
            savedPath: entry.value!.toString(),
            savedAtMillis: 0,
          ),
    };
  }

  _DownloadIndexEntry _parseStructuredIndexEntry({
    required String sourceSongId,
    required Object? raw,
  }) {
    if (raw is Map) {
      final Map<String, Object?> map = raw.map(
        (Object? key, Object? value) => MapEntry(key.toString(), value),
      );
      return _DownloadIndexEntry(
        sourceSongId: sourceSongId,
        title: map['title']?.toString() ?? '',
        artist: map['artist']?.toString() ?? '',
        savedPath: map['savedPath']?.toString() ?? '',
        savedAtMillis:
            int.tryParse(map['savedAtMillis']?.toString() ?? '') ?? 0,
      );
    }
    return _DownloadIndexEntry(
      sourceSongId: sourceSongId,
      title: '',
      artist: '',
      savedPath: raw?.toString() ?? '',
      savedAtMillis: 0,
    );
  }

  Future<void> _saveDownloadIndex(
    File file,
    Map<String, _DownloadIndexEntry> index,
  ) async {
    final data = <String, Object?>{
      'version': 2,
      'songs': <String, Object?>{
        for (final MapEntry<String, _DownloadIndexEntry> entry in index.entries)
          entry.key: <String, Object?>{
            'savedPath': entry.value.savedPath,
            'title': entry.value.title,
            'artist': entry.value.artist,
            'savedAtMillis': entry.value.savedAtMillis,
          },
      },
    };
    final writer = _jsonMapWriter;
    if (writer != null) {
      await writer(file, data);
    } else {
      await AtomicJsonStore(() async => file).write(data);
    }
  }
}

class _DownloadIndexEntry {
  const _DownloadIndexEntry({
    required this.sourceSongId,
    required this.title,
    required this.artist,
    required this.savedPath,
    required this.savedAtMillis,
  });

  final String sourceSongId;
  final String title;
  final String artist;
  final String savedPath;
  final int savedAtMillis;
}

class _ResolvedTargetDirectory {
  const _ResolvedTargetDirectory({
    required this.directory,
    required this.usedPreferredDirectory,
  });

  final Directory directory;
  final bool usedPreferredDirectory;
}

class _ResolvedDestinationFiles {
  const _ResolvedDestinationFiles({
    required this.finalFile,
    required this.tempFile,
  });

  final File finalFile;
  final File tempFile;
}
