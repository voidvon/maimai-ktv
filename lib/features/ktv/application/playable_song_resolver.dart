import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../../core/models/song.dart';
import '../../media_library/data/baidu_pan/baidu_pan_playback_cache.dart';
import '../../media_library/data/cloud/cloud_playback_cache.dart';

class PlayableMediaResolution {
  const PlayableMediaResolution({
    required this.song,
    required this.localPath,
    required this.displayName,
    this.cacheHit = false,
  });

  final Song song;
  final String localPath;
  final String displayName;
  final bool cacheHit;
}

abstract class PlayableSongResolver {
  Future<PlayableMediaResolution> resolve(Song song);
}

abstract interface class CachePrunableSongResolver {
  Future<void> clearExpiredCaches();
}

class DefaultPlayableSongResolver
    implements PlayableSongResolver, CachePrunableSongResolver {
  const DefaultPlayableSongResolver({
    this.baiduPanPlaybackCache,
    this.cloudPlaybackCaches = const <String, CloudPlaybackCache>{},
  });

  final BaiduPanPlaybackCache? baiduPanPlaybackCache;
  final Map<String, CloudPlaybackCache> cloudPlaybackCaches;

  @override
  Future<PlayableMediaResolution> resolve(Song song) async {
    final CloudPlaybackCache? genericPlaybackCache =
        cloudPlaybackCaches[song.sourceId];
    if (genericPlaybackCache != null) {
      final CloudCachedMedia media = await genericPlaybackCache.resolve(
        song: song,
        sourceSongId: song.sourceSongId,
      );
      return PlayableMediaResolution(
        song: song,
        localPath: media.localPath,
        displayName: media.displayName,
        cacheHit: media.cacheHit,
      );
    }

    if (song.sourceId == 'baidu_pan') {
      final BaiduPanPlaybackCache? playbackCache = baiduPanPlaybackCache;
      if (playbackCache == null) {
        throw StateError('百度网盘歌曲 ${song.songId} 缺少播放缓存实现');
      }
      final BaiduPanCachedMedia media = await playbackCache.resolve(
        song: song,
        sourceSongId: song.sourceSongId,
      );
      return PlayableMediaResolution(
        song: song,
        localPath: media.localPath,
        displayName: media.displayName,
        cacheHit: media.cacheHit,
      );
    }

    final String localPath = song.mediaPath.trim();
    if (localPath.isEmpty) {
      throw StateError('歌曲 ${song.songId} 缺少可播放媒体路径');
    }
    return PlayableMediaResolution(
      song: song,
      localPath: localPath,
      displayName: song.title,
    );
  }

  @override
  Future<void> clearExpiredCaches() async {
    final Set<CloudPlaybackCache> caches = Set<CloudPlaybackCache>.identity();
    if (baiduPanPlaybackCache != null) {
      caches.add(baiduPanPlaybackCache!);
    }
    caches.addAll(cloudPlaybackCaches.values);
    for (final CloudPlaybackCache cache in caches) {
      try {
        await cache.clearExpiredCache();
      } catch (error) {
        debugPrint('Failed to clear expired playback cache: $error');
      }
    }
  }
}

/// Resolves durable downloads before consulting a potentially remote source.
class DownloadedFirstSongResolver
    implements PlayableSongResolver, CachePrunableSongResolver {
  const DownloadedFirstSongResolver({
    required this.downloadedPathForSong,
    required this.fallback,
  });

  final String? Function(Song song) downloadedPathForSong;
  final PlayableSongResolver fallback;

  @override
  Future<PlayableMediaResolution> resolve(Song song) async {
    final String? downloadedPath = downloadedPathForSong(song);
    if (downloadedPath != null && await File(downloadedPath).exists()) {
      return PlayableMediaResolution(
        song: song,
        localPath: downloadedPath,
        displayName: song.title,
        cacheHit: true,
      );
    }
    return fallback.resolve(song);
  }

  @override
  Future<void> clearExpiredCaches() async {
    if (fallback case final CachePrunableSongResolver prunable) {
      await prunable.clearExpiredCaches();
    }
  }
}
