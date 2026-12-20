import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

import '../../../../core/models/song.dart';
import 'cloud_models.dart';
import 'cloud_playback_cache.dart';

const int kDefaultCloudCacheMaxBytes = 2 * 1024 * 1024 * 1024;
const Duration kDefaultCloudCacheExpireAfter = Duration(days: 7);
const Duration kDefaultCloudCacheEvictionInterval = Duration(minutes: 10);
const Duration kDefaultCloudHttpConnectionTimeout = Duration(seconds: 20);
const Duration kDefaultCloudHttpIdleTimeout = Duration(seconds: 30);

HttpClient configureCloudHttpClient(HttpClient client) {
  client.connectionTimeout = kDefaultCloudHttpConnectionTimeout;
  client.idleTimeout = kDefaultCloudHttpIdleTimeout;
  return client;
}

Future<void> touchCachedFile(File file) async {
  try {
    await file.setLastModified(DateTime.now());
  } on FileSystemException {
    // Best-effort LRU touch.
  }
}

Future<void> evictCloudPlaybackCache({
  required Directory directory,
  required Duration expireAfter,
  required int maxCacheBytes,
  Set<String> protectedPaths = const <String>{},
}) async {
  if (!await directory.exists()) {
    return;
  }
  final DateTime cutoff = DateTime.now().subtract(expireAfter);
  final List<_CachedFileEntry> remaining = <_CachedFileEntry>[];
  final Set<String> normalizedProtected = protectedPaths
      .map((String value) => path.normalize(value))
      .toSet();
  int protectedBytes = 0;

  await for (final FileSystemEntity entity in directory.list()) {
    if (entity is! File) {
      continue;
    }
    if (entity.path.endsWith('.part')) {
      continue;
    }
    final String normalizedPath = path.normalize(entity.absolute.path);
    final bool isProtected = normalizedProtected.contains(normalizedPath);
    final FileStat stat;
    try {
      stat = await entity.stat();
    } on FileSystemException {
      continue;
    }
    if (stat.type != FileSystemEntityType.file) {
      continue;
    }
    if (isProtected) {
      // Never delete an actively resolving/returned file, but still count its
      // size against the cache budget so total disk usage stays bounded.
      protectedBytes += stat.size;
      continue;
    }
    if (stat.modified.isBefore(cutoff)) {
      try {
        await entity.delete();
      } on FileSystemException {
        // Skip locked or concurrently deleted files.
      }
      continue;
    }
    remaining.add(
      _CachedFileEntry(file: entity, modified: stat.modified, size: stat.size),
    );
  }

  if (maxCacheBytes < 0) {
    return;
  }

  int totalBytes = protectedBytes;
  for (final _CachedFileEntry entry in remaining) {
    totalBytes += entry.size;
  }
  if (totalBytes <= maxCacheBytes) {
    return;
  }

  remaining.sort((_CachedFileEntry a, _CachedFileEntry b) {
    final int byTime = a.modified.compareTo(b.modified);
    if (byTime != 0) {
      return byTime;
    }
    return a.file.path.compareTo(b.file.path);
  });

  for (final _CachedFileEntry entry in remaining) {
    if (totalBytes <= maxCacheBytes) {
      break;
    }
    try {
      await entry.file.delete();
      totalBytes -= entry.size;
    } on FileSystemException {
      // Skip locked or concurrently deleted files and continue evicting others.
    }
  }
}

Future<File?> findCloudCachedFile({
  required Directory directory,
  required String prefix,
}) async {
  if (!await directory.exists()) {
    return null;
  }
  await for (final FileSystemEntity entity in directory.list()) {
    if (entity is! File) {
      continue;
    }
    final String name = path.basename(entity.path);
    if (name.endsWith('.part')) {
      continue;
    }
    if (name.startsWith(prefix)) {
      return entity;
    }
  }
  return null;
}

String buildCloudCacheFileName({
  required String prefix,
  required String serverFilename,
  String fallbackPath = '',
  int? maxBasenameLength,
}) {
  final String extension = resolveCloudCacheExtension(
    serverFilename: serverFilename,
    fallbackPath: fallbackPath,
  );
  final String basename = path.basenameWithoutExtension(serverFilename).trim();
  final String safeBasename = sanitizeCloudCacheSegment(
    basename.isEmpty ? 'media' : basename,
    maxLength: maxBasenameLength,
  );
  return '$prefix$safeBasename$extension';
}

String resolveCloudCacheExtension({
  required String serverFilename,
  String fallbackPath = '',
}) {
  final String fromFilename = path.extension(serverFilename).trim();
  if (fromFilename.isNotEmpty) {
    return fromFilename.toLowerCase();
  }
  final String fromPath = path.extension(fallbackPath).trim();
  if (fromPath.isNotEmpty) {
    return fromPath.toLowerCase();
  }
  return '.mp4';
}

String sanitizeCloudCacheSegment(String value, {int? maxLength}) {
  final String sanitized = value.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');
  final String trimmed = sanitized.replaceAll(RegExp(r'_+'), '_').trim();
  if (trimmed.isEmpty) {
    return 'media';
  }
  if (maxLength != null && trimmed.length > maxLength) {
    return trimmed.substring(0, maxLength);
  }
  return trimmed;
}

typedef CloudCacheResolveRunner<T extends CloudCachedMedia> =
    Future<T> Function({
      required void Function(double progress) onProgress,
      required CloudDownloadCancellationToken cancellationToken,
      required void Function(String targetPath) protectPath,
    });

class CloudPlaybackCacheCoordinator<T extends CloudCachedMedia> {
  CloudPlaybackCacheCoordinator({
    this.evictionInterval = kDefaultCloudCacheEvictionInterval,
  });

  final Duration evictionInterval;
  final Map<String, _ActiveResolution<T>> _pending =
      <String, _ActiveResolution<T>>{};
  final Set<String> _activeTargetPaths = <String>{};
  DateTime? _lastEvictionAt;
  bool _evictionInFlight = false;

  Set<String> get activeTargetPaths =>
      Set<String>.unmodifiable(_activeTargetPaths);

  Future<T> resolve({
    required String key,
    required CloudCacheResolveRunner<T> runner,
    void Function(double progress)? onProgress,
    CloudDownloadCancellationToken? cancellationToken,
  }) async {
    if (cancellationToken != null) {
      if (cancellationToken.isCancelled) {
        throw const CloudDownloadCancelledException();
      }
      if (cancellationToken.isPaused) {
        throw const CloudDownloadPausedException();
      }
    }

    while (true) {
      if (cancellationToken != null) {
        if (cancellationToken.isCancelled) {
          throw const CloudDownloadCancelledException();
        }
        if (cancellationToken.isPaused) {
          throw const CloudDownloadPausedException();
        }
      }
      final _ActiveResolution<T>? existing = _pending[key];
      if (existing == null) {
        break;
      }
      if (existing.isAborting) {
        // Wait for the aborting download to release/delete its .part file
        // before starting a fresh resolution for the same key.
        await existing.done;
        continue;
      }
      return _attachWaiter(
        entry: existing,
        onProgress: onProgress,
        cancellationToken: cancellationToken,
      );
    }

    final _ActiveResolution<T> entry = _ActiveResolution<T>(key: key);
    _pending[key] = entry;
    final Future<T> waiterFuture = _attachWaiter(
      entry: entry,
      onProgress: onProgress,
      cancellationToken: cancellationToken,
    );

    unawaited(_runEntry(entry, runner));
    return waiterFuture;
  }

  Future<void> clearCache(
    Future<void> Function(Set<String> protectedPaths) evict,
  ) async {
    _lastEvictionAt = DateTime.now();
    await evict(activeTargetPaths);
  }

  Future<void> maybeEvict(
    Future<void> Function(Set<String> protectedPaths) evict, {
    String? protectedPath,
  }) async {
    final DateTime now = DateTime.now();
    final DateTime? last = _lastEvictionAt;
    if (_evictionInFlight ||
        (last != null && now.difference(last) < evictionInterval)) {
      return;
    }
    _evictionInFlight = true;
    _lastEvictionAt = now;
    try {
      final Set<String> protected = <String>{
        ..._activeTargetPaths,
        if (protectedPath != null) path.normalize(protectedPath),
      };
      await evict(protected);
    } catch (_) {
      // Best-effort maintenance must never fail playback.
    } finally {
      _evictionInFlight = false;
    }
  }

  Future<T> _attachWaiter({
    required _ActiveResolution<T> entry,
    void Function(double progress)? onProgress,
    CloudDownloadCancellationToken? cancellationToken,
  }) {
    final _ResolutionWaiter<T> waiter = _ResolutionWaiter<T>(
      onProgress: onProgress,
      cancellationToken: cancellationToken,
    );
    entry.waiters.add(waiter);

    if (cancellationToken != null) {
      void listener() {
        _handleWaiterCancelled(entry, waiter, cancellationToken);
      }

      waiter.detachListener = () => cancellationToken.removeListener(listener);
      cancellationToken.addListener(listener);
    }

    final double? lastProgress = entry.lastProgress;
    if (!waiter.settled && lastProgress != null && onProgress != null) {
      onProgress(lastProgress);
    }
    return waiter.completer.future;
  }

  void _handleWaiterCancelled(
    _ActiveResolution<T> entry,
    _ResolutionWaiter<T> waiter,
    CloudDownloadCancellationToken token,
  ) {
    if (waiter.settled || entry.completed) {
      return;
    }
    final bool paused = !token.isCancelled && token.isPaused;
    waiter.fail(
      paused
          ? const CloudDownloadPausedException()
          : const CloudDownloadCancelledException(),
    );
    entry.waiters.remove(waiter);
    if (paused) {
      entry.anyWaiterPaused = true;
    }
    if (entry.waiters.isEmpty) {
      entry.isAborting = true;
      if (entry.anyWaiterPaused) {
        entry.sharedToken.pause();
      } else {
        entry.sharedToken.cancel();
      }
    }
  }

  Future<void> _runEntry(
    _ActiveResolution<T> entry,
    CloudCacheResolveRunner<T> runner,
  ) async {
    final List<String> registeredPaths = <String>[];
    try {
      final T result = await runner(
        onProgress: (double progress) {
          entry.lastProgress = progress;
          final List<_ResolutionWaiter<T>> snapshot = entry.waiters.toList(
            growable: false,
          );
          for (final _ResolutionWaiter<T> waiter in snapshot) {
            if (!waiter.settled) {
              waiter.onProgress?.call(progress);
            }
          }
        },
        cancellationToken: entry.sharedToken,
        protectPath: (String targetPath) {
          final String normalized = path.normalize(targetPath);
          if (_activeTargetPaths.add(normalized)) {
            registeredPaths.add(normalized);
          }
        },
      );
      entry.completed = true;
      final List<_ResolutionWaiter<T>> snapshot = entry.waiters.toList(
        growable: false,
      );
      entry.waiters.clear();
      for (final _ResolutionWaiter<T> waiter in snapshot) {
        waiter.complete(result);
      }
    } catch (error, stackTrace) {
      entry.completed = true;
      final List<_ResolutionWaiter<T>> snapshot = entry.waiters.toList(
        growable: false,
      );
      entry.waiters.clear();
      for (final _ResolutionWaiter<T> waiter in snapshot) {
        waiter.fail(error, stackTrace);
      }
    } finally {
      for (final String registeredPath in registeredPaths) {
        _activeTargetPaths.remove(registeredPath);
      }
      if (identical(_pending[entry.key], entry)) {
        _pending.remove(entry.key);
      }
      entry.markDone();
    }
  }
}

class _CachedFileEntry {
  const _CachedFileEntry({
    required this.file,
    required this.modified,
    required this.size,
  });

  final File file;
  final DateTime modified;
  final int size;
}

class _ActiveResolution<T extends CloudCachedMedia> {
  _ActiveResolution({required this.key});

  final String key;
  final Set<_ResolutionWaiter<T>> waiters = <_ResolutionWaiter<T>>{};
  final CloudDownloadCancellationToken sharedToken =
      CloudDownloadCancellationToken();
  final Completer<void> _doneCompleter = Completer<void>();

  bool completed = false;
  bool isAborting = false;
  bool anyWaiterPaused = false;
  double? lastProgress;

  Future<void> get done => _doneCompleter.future;

  void markDone() {
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
  }
}

class _ResolutionWaiter<T extends CloudCachedMedia> {
  _ResolutionWaiter({this.onProgress, this.cancellationToken});

  final void Function(double progress)? onProgress;
  final CloudDownloadCancellationToken? cancellationToken;
  final Completer<T> completer = Completer<T>();
  void Function()? detachListener;
  bool settled = false;

  void complete(T value) {
    if (settled) {
      return;
    }
    settled = true;
    detachListener?.call();
    detachListener = null;
    completer.complete(value);
  }

  void fail(Object error, [StackTrace? stackTrace]) {
    if (settled) {
      return;
    }
    settled = true;
    detachListener?.call();
    detachListener = null;
    completer.completeError(error, stackTrace);
  }
}

abstract class BaseFileCloudPlaybackCache implements CloudPlaybackCache {
  BaseFileCloudPlaybackCache({
    required Future<Directory> Function() cacheDirectoryProvider,
    this.expireAfter = kDefaultCloudCacheExpireAfter,
    this.maxCacheBytes = kDefaultCloudCacheMaxBytes,
    Duration evictionInterval = kDefaultCloudCacheEvictionInterval,
  }) : _cacheDirectoryProvider = cacheDirectoryProvider,
       _coordinator = CloudPlaybackCacheCoordinator<CloudCachedMedia>(
         evictionInterval: evictionInterval,
       );

  final Future<Directory> Function() _cacheDirectoryProvider;
  final Duration expireAfter;
  final int maxCacheBytes;
  final CloudPlaybackCacheCoordinator<CloudCachedMedia> _coordinator;

  String get sourceLabel;

  Future<CloudRemoteFile> fetchPlayableFileMeta(String sourceSongId);

  Future<void> downloadToFile({
    required String sourceSongId,
    required File targetFile,
    void Function(double progress)? onProgress,
    CloudDownloadCancellationToken? cancellationToken,
  });

  @override
  Future<void> clearExpiredCache() async {
    final Directory directory = await _cacheDirectoryProvider();
    await _coordinator.clearCache(
      (Set<String> protectedPaths) => evictCloudPlaybackCache(
        directory: directory,
        expireAfter: expireAfter,
        maxCacheBytes: maxCacheBytes,
        protectedPaths: protectedPaths,
      ),
    );
  }

  @override
  Future<CloudCachedMedia> resolve({
    required Song song,
    required String sourceSongId,
    void Function(double progress)? onProgress,
    CloudDownloadCancellationToken? cancellationToken,
  }) {
    final String id = sourceSongId.trim();
    if (id.isEmpty) {
      throw StateError('$sourceLabel 歌曲 ${song.songId} 缺少 sourceSongId');
    }
    return _coordinator.resolve(
      key: id,
      onProgress: onProgress,
      cancellationToken: cancellationToken,
      runner:
          ({
            required void Function(double progress) onProgress,
            required CloudDownloadCancellationToken cancellationToken,
            required void Function(String targetPath) protectPath,
          }) => _resolveInternal(
            song: song,
            sourceSongId: id,
            onProgress: onProgress,
            cancellationToken: cancellationToken,
            protectPath: protectPath,
          ),
    );
  }

  Future<CloudCachedMedia> _resolveInternal({
    required Song song,
    required String sourceSongId,
    required void Function(double progress) onProgress,
    required CloudDownloadCancellationToken cancellationToken,
    required void Function(String targetPath) protectPath,
  }) async {
    final Directory directory = await _cacheDirectoryProvider();
    final String prefix = '${sha1.convert(utf8.encode(sourceSongId))}__';
    final File? cachedFile = await findCloudCachedFile(
      directory: directory,
      prefix: prefix,
    );
    if (cachedFile != null) {
      protectPath(cachedFile.absolute.path);
      await touchCachedFile(cachedFile);
      await _coordinator.maybeEvict(
        (Set<String> protectedPaths) => evictCloudPlaybackCache(
          directory: directory,
          expireAfter: expireAfter,
          maxCacheBytes: maxCacheBytes,
          protectedPaths: protectedPaths,
        ),
        protectedPath: cachedFile.absolute.path,
      );
      onProgress(1);
      return CloudCachedMedia(
        localPath: cachedFile.path,
        displayName: song.title,
        cacheHit: true,
      );
    }

    cancellationToken.throwIfCancelled();
    final CloudRemoteFile meta = await fetchPlayableFileMeta(sourceSongId);
    final File target = File(
      path.join(
        directory.path,
        buildCloudCacheFileName(
          prefix: prefix,
          serverFilename: meta.serverFilename,
          fallbackPath: meta.path,
        ),
      ),
    );
    final File partial = File('${target.path}.part');
    protectPath(target.absolute.path);
    try {
      await downloadToFile(
        sourceSongId: sourceSongId,
        targetFile: partial,
        onProgress: onProgress,
        cancellationToken: cancellationToken,
      );
      cancellationToken.throwIfCancelled();
      if (await target.exists()) {
        await target.delete();
      }
      await partial.rename(target.path);
    } on CloudDownloadCancelledException {
      if (await partial.exists()) {
        await partial.delete();
      }
      rethrow;
    } on CloudDownloadPausedException {
      rethrow;
    }
    await _coordinator.maybeEvict(
      (Set<String> protectedPaths) => evictCloudPlaybackCache(
        directory: directory,
        expireAfter: expireAfter,
        maxCacheBytes: maxCacheBytes,
        protectedPaths: protectedPaths,
      ),
      protectedPath: target.absolute.path,
    );
    return CloudCachedMedia(localPath: target.path, displayName: song.title);
  }
}
