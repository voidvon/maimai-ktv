import 'dart:io';

import 'package:path/path.dart' as path;

import '../../../../core/models/song.dart';
import '../cloud/cloud_playback_cache.dart';
import '../cloud/file_cloud_playback_cache_support.dart';
import '_baidu_pan_file_store_support.dart';
import 'baidu_pan_auth_repository.dart';
import 'baidu_pan_models.dart';
import 'baidu_pan_playback_cache.dart';
import 'baidu_pan_remote_data_source.dart';

typedef BaiduPanFileDownloader =
    Future<void> Function({
      required Uri uri,
      required File targetFile,
      void Function(double progress)? onProgress,
      CloudDownloadCancellationToken? cancellationToken,
    });

class FileBaiduPanPlaybackCache implements BaiduPanPlaybackCache {
  FileBaiduPanPlaybackCache({
    required BaiduPanAuthRepository authRepository,
    required BaiduPanRemoteDataSource remoteDataSource,
    Future<Directory> Function()? cacheDirectoryProvider,
    BaiduPanFileDownloader? fileDownloader,
    Duration expireAfter = kDefaultCloudCacheExpireAfter,
    int maxCacheBytes = kDefaultCloudCacheMaxBytes,
    Duration evictionInterval = kDefaultCloudCacheEvictionInterval,
  }) : _authRepository = authRepository,
       _remoteDataSource = remoteDataSource,
       _cacheDirectoryProvider =
           cacheDirectoryProvider ?? resolveBaiduPanCacheDirectory,
       _fileDownloader = fileDownloader ?? _defaultDownloadToFile,
       _expireAfter = expireAfter,
       _maxCacheBytes = maxCacheBytes,
       _coordinator = CloudPlaybackCacheCoordinator<BaiduPanCachedMedia>(
         evictionInterval: evictionInterval,
       );

  final BaiduPanAuthRepository _authRepository;
  final BaiduPanRemoteDataSource _remoteDataSource;
  final Future<Directory> Function() _cacheDirectoryProvider;
  final BaiduPanFileDownloader _fileDownloader;
  final Duration _expireAfter;
  final int _maxCacheBytes;
  final CloudPlaybackCacheCoordinator<BaiduPanCachedMedia> _coordinator;

  @override
  Future<void> clearExpiredCache() async {
    final Directory directory = await _cacheDirectoryProvider();
    await _coordinator.clearCache(
      (Set<String> protectedPaths) => evictCloudPlaybackCache(
        directory: directory,
        expireAfter: _expireAfter,
        maxCacheBytes: _maxCacheBytes,
        protectedPaths: protectedPaths,
      ),
    );
  }

  @override
  Future<BaiduPanCachedMedia> resolve({
    required Song song,
    required String sourceSongId,
    void Function(double progress)? onProgress,
    CloudDownloadCancellationToken? cancellationToken,
  }) {
    final String normalizedSourceSongId = sourceSongId.trim();
    if (normalizedSourceSongId.isEmpty) {
      throw StateError('百度网盘歌曲 ${song.songId} 缺少 sourceSongId');
    }
    return _coordinator.resolve(
      key: normalizedSourceSongId,
      onProgress: onProgress,
      cancellationToken: cancellationToken,
      runner:
          ({
            required void Function(double progress) onProgress,
            required CloudDownloadCancellationToken cancellationToken,
            required void Function(String targetPath) protectPath,
          }) => _resolveInternal(
            song: song,
            sourceSongId: normalizedSourceSongId,
            onProgress: onProgress,
            cancellationToken: cancellationToken,
            protectPath: protectPath,
          ),
    );
  }

  Future<BaiduPanCachedMedia> _resolveInternal({
    required Song song,
    required String sourceSongId,
    required void Function(double progress) onProgress,
    required CloudDownloadCancellationToken cancellationToken,
    required void Function(String targetPath) protectPath,
  }) async {
    final Directory directory = await _cacheDirectoryProvider();
    cancellationToken.throwIfCancelled();
    final File? cachedFile = await findCloudCachedFile(
      directory: directory,
      prefix: _cacheFilePrefix(sourceSongId),
    );
    if (cachedFile != null) {
      protectPath(cachedFile.absolute.path);
      await touchCachedFile(cachedFile);
      await _coordinator.maybeEvict(
        (Set<String> protectedPaths) => evictCloudPlaybackCache(
          directory: directory,
          expireAfter: _expireAfter,
          maxCacheBytes: _maxCacheBytes,
          protectedPaths: protectedPaths,
        ),
        protectedPath: cachedFile.absolute.path,
      );
      onProgress(1);
      return BaiduPanCachedMedia(
        localPath: cachedFile.path,
        displayName: song.title,
        cacheHit: true,
      );
    }

    final BaiduPanRemoteFile fileMeta = await _remoteDataSource
        .getPlayableFileMeta(sourceSongId);
    final String dlink = fileMeta.dlink?.trim() ?? '';
    if (dlink.isEmpty) {
      throw StateError('百度网盘歌曲 ${song.songId} 缺少可下载 dlink');
    }
    final String accessToken = await _authRepository.getValidAccessToken();

    final String cacheFileName = buildCloudCacheFileName(
      prefix: _cacheFilePrefix(sourceSongId),
      serverFilename: fileMeta.serverFilename,
      fallbackPath: fileMeta.path,
      maxBasenameLength: 64,
    );
    final File targetFile = File(path.join(directory.path, cacheFileName));
    final File tempFile = File('${targetFile.path}.part');
    protectPath(targetFile.absolute.path);

    if (await targetFile.exists()) {
      await touchCachedFile(targetFile);
      await _coordinator.maybeEvict(
        (Set<String> protectedPaths) => evictCloudPlaybackCache(
          directory: directory,
          expireAfter: _expireAfter,
          maxCacheBytes: _maxCacheBytes,
          protectedPaths: protectedPaths,
        ),
        protectedPath: targetFile.absolute.path,
      );
      onProgress(1);
      return BaiduPanCachedMedia(
        localPath: targetFile.path,
        displayName: song.title,
        cacheHit: true,
      );
    }

    try {
      await _fileDownloader(
        uri: _appendAccessToken(dlink, accessToken),
        targetFile: tempFile,
        onProgress: onProgress,
        cancellationToken: cancellationToken,
      );
      cancellationToken.throwIfCancelled();
      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      await tempFile.rename(targetFile.path);
    } on CloudDownloadCancelledException {
      if (await tempFile.exists()) {
        await tempFile.delete();
      }
      rethrow;
    } on CloudDownloadPausedException {
      rethrow;
    }

    await _coordinator.maybeEvict(
      (Set<String> protectedPaths) => evictCloudPlaybackCache(
        directory: directory,
        expireAfter: _expireAfter,
        maxCacheBytes: _maxCacheBytes,
        protectedPaths: protectedPaths,
      ),
      protectedPath: targetFile.absolute.path,
    );

    return BaiduPanCachedMedia(
      localPath: targetFile.path,
      displayName: song.title,
      cacheHit: false,
    );
  }

  String _cacheFilePrefix(String sourceSongId) {
    return '${sanitizeCloudCacheSegment(sourceSongId, maxLength: 64)}__';
  }

  Uri _appendAccessToken(String dlink, String accessToken) {
    final Uri uri = Uri.parse(dlink);
    return uri.replace(
      queryParameters: <String, String>{
        ...uri.queryParameters,
        'access_token': accessToken,
      },
    );
  }

  static Future<void> _defaultDownloadToFile({
    required Uri uri,
    required File targetFile,
    void Function(double progress)? onProgress,
    CloudDownloadCancellationToken? cancellationToken,
  }) async {
    final HttpClient client = configureCloudHttpClient(HttpClient());
    try {
      await targetFile.parent.create(recursive: true);
      for (int attempt = 0; attempt < 2; attempt++) {
        cancellationToken?.throwIfCancelled();
        int receivedBytes = 0;
        if (await targetFile.exists()) {
          receivedBytes = await targetFile.length();
        }
        final HttpClientRequest request = await client.getUrl(uri);
        request.followRedirects = true;
        request.maxRedirects = 5;
        request.headers.set(HttpHeaders.userAgentHeader, 'pan.baidu.com');
        if (receivedBytes > 0) {
          request.headers.set(HttpHeaders.rangeHeader, 'bytes=$receivedBytes-');
        }
        final HttpClientResponse response = await request.close();
        if (response.statusCode == HttpStatus.requestedRangeNotSatisfiable &&
            receivedBytes > 0 &&
            attempt == 0) {
          await response.drain<void>();
          if (await targetFile.exists()) {
            await targetFile.delete();
          }
          continue;
        }
        if (response.statusCode != HttpStatus.ok &&
            response.statusCode != HttpStatus.partialContent) {
          await response.drain<void>();
          if (response.statusCode == HttpStatus.unauthorized) {
            throw const BaiduPanUnauthorizedException();
          }
          if (response.statusCode == HttpStatus.forbidden) {
            throw const BaiduPanDownloadForbiddenException();
          }
          if (response.statusCode == HttpStatus.notFound) {
            throw const BaiduPanFileNotFoundException();
          }
          throw HttpException('百度网盘下载失败: ${response.statusCode}', uri: uri);
        }
        final bool isPartial =
            response.statusCode == HttpStatus.partialContent &&
            receivedBytes > 0;
        if (!isPartial && receivedBytes > 0) {
          await targetFile.delete();
          receivedBytes = 0;
        }
        final int responseContentLength = response.contentLength;
        final int totalBytes = responseContentLength >= 0
            ? responseContentLength + receivedBytes
            : -1;
        final RandomAccessFile writer = await targetFile.open(
          mode: isPartial ? FileMode.writeOnlyAppend : FileMode.write,
        );
        try {
          if (totalBytes > 0) {
            onProgress?.call((receivedBytes / totalBytes).clamp(0, 1));
          }
          await for (final List<int> chunk in response) {
            cancellationToken?.throwIfCancelled();
            await writer.writeFrom(chunk);
            receivedBytes += chunk.length;
            if (totalBytes > 0) {
              onProgress?.call((receivedBytes / totalBytes).clamp(0, 1));
            }
          }
          cancellationToken?.throwIfCancelled();
          await writer.flush();
        } finally {
          await writer.close();
        }
        if (totalBytes > 0 && receivedBytes != totalBytes) {
          if (receivedBytes > totalBytes && await targetFile.exists()) {
            await targetFile.delete();
          }
          throw HttpException(
            '百度网盘下载不完整: $receivedBytes / $totalBytes 字节',
            uri: uri,
          );
        }
        onProgress?.call(1);
        return;
      }
    } finally {
      client.close(force: true);
    }
  }
}
