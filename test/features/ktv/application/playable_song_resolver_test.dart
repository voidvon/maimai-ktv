import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:maimai_ktv/core/models/song.dart';
import 'package:maimai_ktv/features/ktv/application/playable_song_resolver.dart';
import 'package:maimai_ktv/features/media_library/data/cloud/cloud_playback_cache.dart';

import '../../../test_support/ktv_test_doubles.dart';

void main() {
  test(
    'durable download plays offline and missing download falls back',
    () async {
      final Directory directory = await Directory.systemTemp.createTemp(
        'ktv-resolver-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final File file = await File(
        '${directory.path}/song.mp4',
      ).writeAsString('media');
      final Song song = buildRemoteSong(
        title: '离线歌曲',
        artist: '歌手',
        sourceId: 'webdav',
        sourceSongId: '/song.mp4',
      );
      final _TrackingResolver fallback = _TrackingResolver();
      final resolver = DownloadedFirstSongResolver(
        downloadedPathForSong: (_) => file.path,
        fallback: fallback,
      );

      expect((await resolver.resolve(song)).localPath, file.path);
      expect(fallback.calls, 0);
      await file.delete();
      expect((await resolver.resolve(song)).localPath, '/fallback.mp4');
      expect(fallback.calls, 1);
    },
  );

  test('resolves local songs directly from their media path', () async {
    final Song song = buildLocalSong(
      title: '晴天',
      artist: '周杰伦',
      mediaPath: '/music/qingtian.mp4',
    );
    const DefaultPlayableSongResolver resolver = DefaultPlayableSongResolver();

    final PlayableMediaResolution result = await resolver.resolve(song);

    expect(result.localPath, '/music/qingtian.mp4');
    expect(result.displayName, '晴天');
    expect(result.cacheHit, isFalse);
  });

  test('uses a configured cloud playback cache for remote songs', () async {
    final Song song = buildRemoteSong(
      title: '搁浅',
      artist: '周杰伦',
      sourceId: '115',
      sourceSongId: '115-song-1',
    );
    final DefaultPlayableSongResolver resolver = DefaultPlayableSongResolver(
      cloudPlaybackCaches: <String, CloudPlaybackCache>{
        '115': const _FakeCloudPlaybackCache(),
      },
    );

    final PlayableMediaResolution result = await resolver.resolve(song);

    expect(result.localPath, '/tmp/cloud-cache.mp4');
    expect(result.displayName, 'cloud-cache.mp4');
    expect(result.cacheHit, isTrue);
  });

  test(
    'clearExpiredCaches deduplicates shared cache instances and tolerates failures',
    () async {
      final _CountingCloudPlaybackCache sharedCache =
          _CountingCloudPlaybackCache();
      final _CountingCloudPlaybackCache failingCache =
          _CountingCloudPlaybackCache(shouldThrow: true);
      final _CountingCloudPlaybackCache secondCache =
          _CountingCloudPlaybackCache();

      final DefaultPlayableSongResolver resolver = DefaultPlayableSongResolver(
        cloudPlaybackCaches: <String, CloudPlaybackCache>{
          'webdav': sharedCache,
          'webdav_alias': sharedCache,
          'failing': failingCache,
          'smb': secondCache,
        },
      );
      final DownloadedFirstSongResolver wrapped = DownloadedFirstSongResolver(
        downloadedPathForSong: (_) => null,
        fallback: resolver,
      );

      await wrapped.clearExpiredCaches();

      expect(sharedCache.clearCalls, 1);
      expect(failingCache.clearCalls, 1);
      expect(secondCache.clearCalls, 1);
    },
  );
}

class _CountingCloudPlaybackCache implements CloudPlaybackCache {
  _CountingCloudPlaybackCache({this.shouldThrow = false});

  final bool shouldThrow;
  int clearCalls = 0;

  @override
  Future<CloudCachedMedia> resolve({
    required Song song,
    required String sourceSongId,
    void Function(double progress)? onProgress,
    CloudDownloadCancellationToken? cancellationToken,
  }) async {
    return const CloudCachedMedia(
      localPath: '/tmp/cloud-cache.mp4',
      displayName: 'cloud-cache.mp4',
      cacheHit: true,
    );
  }

  @override
  Future<void> clearExpiredCache() async {
    clearCalls += 1;
    if (shouldThrow) {
      throw const FileSystemException('simulated cache prune failure');
    }
  }
}

class _FakeCloudPlaybackCache implements CloudPlaybackCache {
  const _FakeCloudPlaybackCache();

  @override
  Future<CloudCachedMedia> resolve({
    required Song song,
    required String sourceSongId,
    void Function(double progress)? onProgress,
    CloudDownloadCancellationToken? cancellationToken,
  }) async {
    return const CloudCachedMedia(
      localPath: '/tmp/cloud-cache.mp4',
      displayName: 'cloud-cache.mp4',
      cacheHit: true,
    );
  }

  @override
  Future<void> clearExpiredCache() async {}
}

class _TrackingResolver implements PlayableSongResolver {
  int calls = 0;

  @override
  Future<PlayableMediaResolution> resolve(Song song) async {
    calls += 1;
    return PlayableMediaResolution(
      song: song,
      localPath: '/fallback.mp4',
      displayName: song.title,
    );
  }
}
