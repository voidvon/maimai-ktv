import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:maimai_ktv/features/media_library/data/baidu_pan/baidu_pan_auth_repository.dart';
import 'package:maimai_ktv/features/media_library/data/baidu_pan/baidu_pan_models.dart';
import 'package:maimai_ktv/features/media_library/data/baidu_pan/baidu_pan_remote_data_source.dart';
import 'package:maimai_ktv/features/media_library/data/baidu_pan/file_baidu_pan_playback_cache.dart';
import 'package:maimai_ktv/features/media_library/data/cloud/cloud_playback_cache.dart';

import '../../../../test_support/ktv_test_doubles.dart';

void main() {
  test(
    'resolve downloads a remote file and appends the access token',
    () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'baidu-pan-cache-test-',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      Uri? capturedUri;
      final FileBaiduPanPlaybackCache cache = FileBaiduPanPlaybackCache(
        authRepository: _FakeBaiduPanAuthRepository(),
        remoteDataSource: _FakePlayableRemoteDataSource(),
        cacheDirectoryProvider: () async => tempDir,
        fileDownloader:
            ({
              required Uri uri,
              required File targetFile,
              void Function(double progress)? onProgress,
              CloudDownloadCancellationToken? cancellationToken,
            }) async {
              capturedUri = uri;
              await targetFile.writeAsString('downloaded');
              onProgress?.call(1);
            },
      );

      final result = await cache.resolve(
        song: buildRemoteSong(
          title: '发如雪',
          artist: '周杰伦',
          sourceId: 'baidu_pan',
          sourceSongId: 'song-1',
        ),
        sourceSongId: 'song-1',
      );

      expect(result.cacheHit, isFalse);
      expect(await File(result.localPath).exists(), isTrue);
      expect(capturedUri?.queryParameters['access_token'], 'token-123');
    },
  );

  test(
    'default downloader rejects truncated responses without poisoning cache',
    () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'baidu-pan-truncated-test-',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest request) async {
        final Socket socket = await request.response.detachSocket(
          writeHeaders: false,
        );
        socket.write(
          'HTTP/1.1 200 OK\r\n'
          'Content-Length: 100\r\n'
          'Connection: close\r\n'
          '\r\n'
          'short',
        );
        await socket.flush();
        await socket.close();
      });

      final FileBaiduPanPlaybackCache cache = FileBaiduPanPlaybackCache(
        authRepository: _FakeBaiduPanAuthRepository(),
        remoteDataSource: _FakePlayableRemoteDataSource(
          dlink: 'http://127.0.0.1:${server.port}/download',
        ),
        cacheDirectoryProvider: () async => tempDir,
      );

      await expectLater(
        cache.resolve(
          song: buildRemoteSong(
            title: '截断测试',
            artist: '周杰伦',
            sourceId: 'baidu_pan',
            sourceSongId: 'song-trunc',
          ),
          sourceSongId: 'song-trunc',
        ),
        throwsA(isA<HttpException>()),
      );

      final List<FileSystemEntity> entries = tempDir.listSync();
      expect(
        entries.where(
          (FileSystemEntity entity) => !entity.path.endsWith('.part'),
        ),
        isEmpty,
      );
    },
  );

  test('default downloader retries once from byte 0 on HTTP 416', () async {
    final Directory tempDir = await Directory.systemTemp.createTemp(
      'baidu-pan-416-test-',
    );
    addTearDown(() => tempDir.delete(recursive: true));

    final File stalePart = File('${tempDir.path}/song-416__song.mp4.part');
    await stalePart.writeAsString('stale-oversized-partial');

    final List<String?> rangeHeaders = <String?>[];
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(() => server.close(force: true));
    server.listen((HttpRequest request) async {
      final String? range = request.headers.value(HttpHeaders.rangeHeader);
      rangeHeaders.add(range);
      if (range != null) {
        request.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        await request.response.close();
        return;
      }
      request.response.statusCode = HttpStatus.ok;
      request.response.contentLength = 6;
      request.response.write('abcdef');
      await request.response.close();
    });

    final FileBaiduPanPlaybackCache cache = FileBaiduPanPlaybackCache(
      authRepository: _FakeBaiduPanAuthRepository(),
      remoteDataSource: _FakePlayableRemoteDataSource(
        dlink: 'http://127.0.0.1:${server.port}/download',
      ),
      cacheDirectoryProvider: () async => tempDir,
    );

    final result = await cache.resolve(
      song: buildRemoteSong(
        title: '416重试',
        artist: '周杰伦',
        sourceId: 'baidu_pan',
        sourceSongId: 'song-416',
      ),
      sourceSongId: 'song-416',
    );

    expect(rangeHeaders, <String?>['bytes=23-', null]);
    expect(await File(result.localPath).readAsString(), 'abcdef');
    expect(await stalePart.exists(), isFalse);
  });

  test(
    'clearExpiredCache deletes expired and LRU files while keeping .part and active targets',
    () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'baidu-pan-evict-test-',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      final DateTime now = DateTime.now();
      final File expired = File('${tempDir.path}/old__a.mp4')
        ..writeAsBytesSync(List<int>.filled(4, 1));
      await expired.setLastModified(now.subtract(const Duration(days: 10)));

      final File stalePart = File('${tempDir.path}/inprogress__b.mp4.part')
        ..writeAsBytesSync(List<int>.filled(8, 2));
      await stalePart.setLastModified(now.subtract(const Duration(days: 10)));

      final File oldest = File('${tempDir.path}/s1__song.mp4')
        ..writeAsBytesSync(List<int>.filled(6, 3));
      await oldest.setLastModified(now.subtract(const Duration(hours: 3)));

      final File middle = File('${tempDir.path}/s2__song.mp4')
        ..writeAsBytesSync(List<int>.filled(6, 4));
      await middle.setLastModified(now.subtract(const Duration(hours: 2)));

      final File newest = File('${tempDir.path}/s3__song.mp4')
        ..writeAsBytesSync(List<int>.filled(6, 5));
      await newest.setLastModified(now.subtract(const Duration(hours: 1)));

      final FileBaiduPanPlaybackCache cache = FileBaiduPanPlaybackCache(
        authRepository: _FakeBaiduPanAuthRepository(),
        remoteDataSource: _FakePlayableRemoteDataSource(),
        cacheDirectoryProvider: () async => tempDir,
        expireAfter: const Duration(days: 7),
        maxCacheBytes: 12,
      );

      // Touching oldest on cache hit should keep it warm so middle gets evicted.
      await cache.resolve(
        song: buildRemoteSong(
          title: '热歌',
          artist: '周杰伦',
          sourceId: 'baidu_pan',
          sourceSongId: 's1',
        ),
        sourceSongId: 's1',
      );

      expect(await expired.exists(), isFalse);
      expect(await stalePart.exists(), isTrue);
      expect(await oldest.exists(), isTrue);
      expect(await middle.exists(), isFalse);
      expect(await newest.exists(), isTrue);
    },
  );

  test(
    'concurrent resolve fans out progress and cancels only cancelled waiter',
    () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'baidu-pan-fanout-test-',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      final Completer<void> started = Completer<void>();
      final Completer<void> finish = Completer<void>();
      void Function(double progress)? emitProgress;
      CloudDownloadCancellationToken? sharedToken;
      int downloadCalls = 0;

      final FileBaiduPanPlaybackCache cache = FileBaiduPanPlaybackCache(
        authRepository: _FakeBaiduPanAuthRepository(),
        remoteDataSource: _FakePlayableRemoteDataSource(),
        cacheDirectoryProvider: () async => tempDir,
        fileDownloader:
            ({
              required Uri uri,
              required File targetFile,
              void Function(double progress)? onProgress,
              CloudDownloadCancellationToken? cancellationToken,
            }) async {
              downloadCalls += 1;
              emitProgress = onProgress;
              sharedToken = cancellationToken;
              started.complete();
              await finish.future;
              cancellationToken?.throwIfCancelled();
              await targetFile.writeAsString('ok');
              onProgress?.call(1);
            },
      );

      final song = buildRemoteSong(
        title: '并发测试',
        artist: '周杰伦',
        sourceId: 'baidu_pan',
        sourceSongId: 'song-1',
      );
      final List<double> p1 = <double>[];
      final List<double> p2 = <double>[];
      final CloudDownloadCancellationToken token1 =
          CloudDownloadCancellationToken();
      final CloudDownloadCancellationToken token2 =
          CloudDownloadCancellationToken();

      final f1 = cache.resolve(
        song: song,
        sourceSongId: 'song-1',
        onProgress: p1.add,
        cancellationToken: token1,
      );
      final f2 = cache.resolve(
        song: song,
        sourceSongId: 'song-1',
        onProgress: p2.add,
        cancellationToken: token2,
      );

      await started.future;
      emitProgress!(0.5);
      token1.cancel();
      await expectLater(f1, throwsA(isA<CloudDownloadCancelledException>()));
      expect(sharedToken!.isCancelled, isFalse);

      emitProgress!(0.8);
      finish.complete();
      final result2 = await f2;

      expect(downloadCalls, 1);
      expect(p1, <double>[0.5]);
      expect(p2, <double>[0.5, 0.8, 1]);
      expect(await File(result2.localPath).readAsString(), 'ok');
    },
  );
}

class _FakeBaiduPanAuthRepository extends BaiduPanAuthRepository {
  @override
  Future<Uri> buildAuthorizeUri() async => Uri.parse('https://example.com');

  @override
  Future<String> getValidAccessToken() async => 'token-123';

  @override
  Future<bool> hasValidSession() async => true;

  @override
  Future<void> loginWithAuthorizationCode(String code) async {}

  @override
  Future<BaiduPanAuthToken?> loginWithDeviceCode(String deviceCode) async {
    return null;
  }

  @override
  Future<void> logout() async {}

  @override
  Future<BaiduPanAuthToken?> readToken() async {
    return const BaiduPanAuthToken(
      accessToken: 'token-123',
      refreshToken: 'refresh-123',
      expiresAtMillis: 9999999999999,
    );
  }

  @override
  Future<BaiduPanDeviceCodeSession> createDeviceCodeSession() async {
    return BaiduPanDeviceCodeSession(
      deviceCode: 'device-code',
      userCode: 'user-code',
      verificationUrl: 'https://example.com',
      qrcodeUrl: 'https://example.com/qr',
      expiresAtMillis: DateTime.now()
          .add(const Duration(minutes: 5))
          .millisecondsSinceEpoch,
      intervalSeconds: 5,
    );
  }
}

class _FakePlayableRemoteDataSource extends BaiduPanRemoteDataSource {
  _FakePlayableRemoteDataSource({this.dlink = 'https://example.com/download'});

  final String dlink;

  @override
  Future<BaiduPanRemoteFile> getPlayableFileMeta(String fileId) async {
    return BaiduPanRemoteFile(
      fsid: fileId,
      path: '/KTV/song.mp4',
      serverFilename: 'song.mp4',
      isDirectory: false,
      size: 1,
      modifiedAtMillis: 1,
      dlink: dlink,
    );
  }

  @override
  Future<List<BaiduPanRemoteFile>> scanRoot(String rootPath) async {
    return const <BaiduPanRemoteFile>[];
  }

  @override
  Future<List<BaiduPanRemoteFile>> searchFiles({
    required String keyword,
    String? rootPath,
  }) async {
    return const <BaiduPanRemoteFile>[];
  }
}
