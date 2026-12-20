import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../domain/app_update_info.dart';

abstract interface class UpdatePackageDownloader {
  Future<File> downloadApk(ResolvedAppUpdateTarget target);
}

class HttpUpdatePackageDownloader implements UpdatePackageDownloader {
  HttpUpdatePackageDownloader({
    HttpClient Function()? httpClientFactory,
    Future<Directory> Function()? directoryProvider,
  }) : _httpClientFactory = httpClientFactory ?? _defaultHttpClientFactory,
       _directoryProvider = directoryProvider ?? getTemporaryDirectory;

  static const int _maxRedirects = 5;

  final HttpClient Function() _httpClientFactory;
  final Future<Directory> Function() _directoryProvider;

  static HttpClient _defaultHttpClientFactory() {
    return HttpClient()
      ..connectionTimeout = const Duration(seconds: 20)
      ..idleTimeout = const Duration(seconds: 30);
  }

  @override
  Future<File> downloadApk(ResolvedAppUpdateTarget target) async {
    _validateDownloadUri(target.uri);

    final Directory tempDirectory = await _directoryProvider();
    final Directory updatesDirectory = Directory(
      path.join(tempDirectory.path, 'updates'),
    );
    await updatesDirectory.create(recursive: true);

    final String fileName = _resolveFileName(target.uri);
    final File outputFile = File(path.join(updatesDirectory.path, fileName));
    final File partFile = File('${outputFile.path}.part');
    final HttpClient httpClient = _httpClientFactory();
    bool movedToOutput = false;
    try {
      final HttpClientResponse response = await _openDownloadResponse(
        httpClient,
        target.uri,
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.drain<void>();
        throw UpdateActionException('下载更新失败（HTTP ${response.statusCode}）');
      }

      if (await partFile.exists()) {
        await partFile.delete();
      }
      int receivedBytes = 0;
      final RandomAccessFile writer = await partFile.open(mode: FileMode.write);
      try {
        await for (final List<int> chunk in response) {
          await writer.writeFrom(chunk);
          receivedBytes += chunk.length;
        }
        await writer.flush();
      } finally {
        await writer.close();
      }
      if (response.contentLength > 0 &&
          receivedBytes != response.contentLength) {
        throw UpdateActionException(
          '下载更新不完整（$receivedBytes / ${response.contentLength} 字节）',
        );
      }

      final String? sha256 = target.sha256?.trim();
      if (sha256 != null && sha256.isNotEmpty) {
        final String digest = await _computeSha256(partFile);
        if (digest.toLowerCase() != sha256.toLowerCase()) {
          throw const UpdateActionException('下载完成，但更新包校验失败');
        }
      }
      if (await outputFile.exists()) {
        await outputFile.delete();
      }
      await partFile.rename(outputFile.path);
      movedToOutput = true;
      return outputFile;
    } finally {
      if (!movedToOutput && await partFile.exists()) {
        try {
          await partFile.delete();
        } on FileSystemException {
          // Best-effort cleanup of incomplete or invalid update package.
        }
      }
      httpClient.close(force: true);
    }
  }

  Future<HttpClientResponse> _openDownloadResponse(
    HttpClient httpClient,
    Uri initialUri,
  ) async {
    Uri currentUri = initialUri;
    for (
      int redirectCount = 0;
      redirectCount <= _maxRedirects;
      redirectCount++
    ) {
      _validateDownloadUri(currentUri);
      final HttpClientRequest request = await httpClient.getUrl(currentUri);
      request.followRedirects = false;
      final HttpClientResponse response = await request.close();
      final bool isRedirect =
          response.isRedirect ||
          response.statusCode == HttpStatus.permanentRedirect;
      if (!isRedirect) {
        return response;
      }
      final String? location = response.headers.value(
        HttpHeaders.locationHeader,
      );
      await response.drain<void>();
      if (location == null || location.trim().isEmpty) {
        throw UpdateActionException('下载更新失败（HTTP ${response.statusCode}）');
      }
      if (redirectCount == _maxRedirects) {
        throw const UpdateActionException('下载更新失败：重定向次数过多');
      }
      currentUri = currentUri.resolve(location.trim());
    }
    throw const UpdateActionException('下载更新失败：重定向次数过多');
  }

  void _validateDownloadUri(Uri uri) {
    final String scheme = uri.scheme.toLowerCase();
    if (scheme == 'https') {
      return;
    }
    if (scheme == 'http' && _isLoopbackHost(uri.host)) {
      return;
    }
    throw const UpdateActionException('仅允许通过 HTTPS 下载更新包');
  }

  bool _isLoopbackHost(String host) {
    final String normalized = host.trim().toLowerCase();
    return normalized == 'localhost' ||
        normalized == '127.0.0.1' ||
        normalized == '::1' ||
        normalized == '[::1]';
  }

  String _resolveFileName(Uri uri) {
    final String rawName = uri.pathSegments.isNotEmpty
        ? uri.pathSegments.last
        : '';
    final String fallbackName = 'maimai-ktv-update.apk';
    if (rawName.isEmpty) {
      return fallbackName;
    }
    return rawName.toLowerCase().endsWith('.apk') ? rawName : '$rawName.apk';
  }

  Future<String> _computeSha256(File file) async {
    final Digest digest = await sha256.bind(file.openRead()).first;
    return digest.toString();
  }
}

class UpdateActionException implements Exception {
  const UpdateActionException(this.message);

  final String message;

  @override
  String toString() => message;
}
