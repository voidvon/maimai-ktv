import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:maimai_ktv/core/models/song.dart';
import 'package:maimai_ktv/features/media_library/data/cloud/cloud_playback_cache.dart';
import 'package:maimai_ktv/features/media_library/data/cloud/cloud_song_download_service.dart';

import '../../../../test_support/ktv_test_doubles.dart';

void main() {
  test(
    'removes redundant cache file after committing and indexing download',
    () async {
      final Directory rootDir = await Directory.systemTemp.createTemp(
        'cloud-download-cleanup-test-',
      );
      addTearDown(() => rootDir.delete(recursive: true));

      final Directory cacheDir = Directory('${rootDir.path}/cache')
        ..createSync();
      final Directory targetDir = Directory('${rootDir.path}/downloads')
        ..createSync();
      final File cacheFile = File('${cacheDir.path}/cached.mp4')
        ..writeAsStringSync('song-content');

      final CloudSongDownloadService service = CloudSongDownloadService(
        sourceId: 'webdav',
        playbackCache: _StaticCloudPlaybackCache(cacheFile.path),
        fallbackDirectoryProvider: () async => targetDir,
        downloadIndexFileProvider: () async =>
            File('${rootDir.path}/index.json'),
      );

      final result = await service.downloadSong(
        song: buildRemoteSong(
          title: '晴天',
          artist: '周杰伦',
          sourceId: 'webdav',
          sourceSongId: '/KTV/qingtian.mp4',
        ),
      );

      expect(await File(result.savedPath).readAsString(), 'song-content');
      expect(await cacheFile.exists(), isFalse);
      final records = await service.loadDownloadedSongs();
      expect(records, hasLength(1));
      expect(records.first.savedPath, result.savedPath);
    },
  );
}

class _StaticCloudPlaybackCache implements CloudPlaybackCache {
  const _StaticCloudPlaybackCache(this.localPath);

  final String localPath;

  @override
  Future<void> clearExpiredCache() async {}

  @override
  Future<CloudCachedMedia> resolve({
    required Song song,
    required String sourceSongId,
    void Function(double progress)? onProgress,
    CloudDownloadCancellationToken? cancellationToken,
  }) async {
    return CloudCachedMedia(localPath: localPath, displayName: song.title);
  }
}
