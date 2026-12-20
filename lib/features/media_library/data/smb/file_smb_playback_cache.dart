import 'dart:io';

import '../cloud/cloud_models.dart';
import '../cloud/cloud_playback_cache.dart';
import '../cloud/file_cloud_playback_cache_support.dart';
import 'file_smb_store.dart';
import 'smb_client.dart';
import 'smb_remote_data_source.dart';

class FileSmbPlaybackCache extends BaseFileCloudPlaybackCache {
  FileSmbPlaybackCache({
    required SmbClient client,
    required SmbRemoteDataSource remoteDataSource,
    Future<Directory> Function()? cacheDirectoryProvider,
    super.expireAfter = kDefaultCloudCacheExpireAfter,
    super.maxCacheBytes = kDefaultCloudCacheMaxBytes,
    super.evictionInterval = kDefaultCloudCacheEvictionInterval,
  }) : _client = client,
       _remoteDataSource = remoteDataSource,
       super(
         cacheDirectoryProvider:
             cacheDirectoryProvider ?? resolveSmbCacheDirectory,
       );

  final SmbClient _client;
  final SmbRemoteDataSource _remoteDataSource;

  @override
  String get sourceLabel => 'SMB';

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
