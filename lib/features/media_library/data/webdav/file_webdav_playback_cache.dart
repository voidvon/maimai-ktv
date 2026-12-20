import 'dart:io';

import '../cloud/cloud_models.dart';
import '../cloud/cloud_playback_cache.dart';
import '../cloud/file_cloud_playback_cache_support.dart';
import 'file_webdav_store.dart';
import 'webdav_client.dart';
import 'webdav_remote_data_source.dart';

class FileWebDavPlaybackCache extends BaseFileCloudPlaybackCache {
  FileWebDavPlaybackCache({
    required WebDavClient client,
    required WebDavRemoteDataSource remoteDataSource,
    Future<Directory> Function()? cacheDirectoryProvider,
    super.expireAfter = kDefaultCloudCacheExpireAfter,
    super.maxCacheBytes = kDefaultCloudCacheMaxBytes,
    super.evictionInterval = kDefaultCloudCacheEvictionInterval,
  }) : _client = client,
       _remoteDataSource = remoteDataSource,
       super(
         cacheDirectoryProvider:
             cacheDirectoryProvider ?? resolveWebDavCacheDirectory,
       );

  final WebDavClient _client;
  final WebDavRemoteDataSource _remoteDataSource;

  @override
  String get sourceLabel => 'WebDAV';

  @override
  Future<CloudRemoteFile> fetchPlayableFileMeta(String sourceSongId) {
    return _remoteDataSource.getPlayableFileMeta(sourceSongId);
  }

  @override
  Future<void> downloadToFile({
    required String sourceSongId,
    required File targetFile,
    void Function(double progress)? onProgress,
    CloudDownloadCancellationToken? cancellationToken,
  }) {
    return _client.downloadFile(
      remotePath: sourceSongId,
      targetFile: targetFile,
      onProgress: onProgress,
      cancellationToken: cancellationToken,
    );
  }
}
