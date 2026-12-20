import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maimai_ktv/features/media_library/data/cloud/cloud_playback_cache.dart';
import 'package:maimai_ktv/features/media_library/data/smb/file_smb_playback_cache.dart';
import 'package:maimai_ktv/features/media_library/data/smb/smb_client.dart';
import 'package:maimai_ktv/features/media_library/data/smb/smb_credential_store.dart';
import 'package:maimai_ktv/features/media_library/data/smb/smb_models.dart';
import 'package:maimai_ktv/features/media_library/data/smb/smb_remote_data_source.dart';
import 'package:maimai_ktv/features/media_library/data/smb/smb_source_config_store.dart';
import 'package:maimai_ktv/features/media_library/data/webdav/file_webdav_playback_cache.dart';
import 'package:maimai_ktv/features/media_library/data/webdav/webdav_client.dart';
import 'package:maimai_ktv/features/media_library/data/webdav/webdav_credential_store.dart';
import 'package:maimai_ktv/features/media_library/data/webdav/webdav_models.dart';
import 'package:maimai_ktv/features/media_library/data/webdav/webdav_remote_data_source.dart';
import 'package:maimai_ktv/features/media_library/data/webdav/webdav_source_config_store.dart';

import '../../../../test_support/ktv_test_doubles.dart';

void main() {
  String prefixFor(String id) => '${sha1.convert(utf8.encode(id))}__';

  test(
    'FileWebDavPlaybackCache enforces expiry, LRU budget, skips .part, and protects active resolve target',
    () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'webdav-cache-lru-test-',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      final DateTime now = DateTime.now();
      final File expired = File('${tempDir.path}/${prefixFor('/exp')}old.mp4')
        ..writeAsBytesSync(List<int>.filled(4, 1));
      await expired.setLastModified(now.subtract(const Duration(days: 10)));

      final File partial = File(
        '${tempDir.path}/${prefixFor('/p')}keep.mp4.part',
      )..writeAsBytesSync(List<int>.filled(10, 2));
      await partial.setLastModified(now.subtract(const Duration(days: 10)));

      final File older = File('${tempDir.path}/${prefixFor('/1')}a.mp4')
        ..writeAsBytesSync(List<int>.filled(6, 3));
      await older.setLastModified(now.subtract(const Duration(hours: 3)));

      final File newer = File('${tempDir.path}/${prefixFor('/2')}b.mp4')
        ..writeAsBytesSync(List<int>.filled(6, 4));
      await newer.setLastModified(now.subtract(const Duration(hours: 1)));

      final Completer<void> started = Completer<void>();
      final Completer<void> finish = Completer<void>();
      final FileWebDavPlaybackCache cache = FileWebDavPlaybackCache(
        client: _FakeWebDavClient(
          onDownload:
              ({
                required String remotePath,
                required File targetFile,
                void Function(double progress)? onProgress,
                CloudDownloadCancellationToken? cancellationToken,
              }) async {
                started.complete();
                await finish.future;
                await targetFile.writeAsBytes(List<int>.filled(8, 5));
                onProgress?.call(1);
              },
        ),
        remoteDataSource: _FakeWebDavRemoteDataSource(),
        cacheDirectoryProvider: () async => tempDir,
        expireAfter: const Duration(days: 7),
        maxCacheBytes: 6,
      );

      final Future<CloudCachedMedia> activeResolve = cache.resolve(
        song: buildRemoteSong(
          title: '新歌',
          artist: '歌手',
          sourceId: 'webdav',
          sourceSongId: '/3',
        ),
        sourceSongId: '/3',
      );
      await started.future;

      // Explicit clearExpiredCache while '/3' is downloading must still enforce
      // expiry/LRU without disturbing partial files.
      await cache.clearExpiredCache();
      expect(await expired.exists(), isFalse);
      expect(await partial.exists(), isTrue);
      expect(await older.exists(), isFalse);
      expect(await newer.exists(), isTrue);

      finish.complete();
      final CloudCachedMedia resolved = await activeResolve;
      // Newly resolved file (8 bytes > 6 byte budget) must be protected and returned.
      expect(await File(resolved.localPath).exists(), isTrue);
    },
  );

  test(
    'FileWebDavPlaybackCache fans out progress and cancels only cancelled waiter',
    () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'webdav-cache-fanout-test-',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      final Completer<void> started = Completer<void>();
      final Completer<void> finish = Completer<void>();
      void Function(double progress)? emitProgress;
      CloudDownloadCancellationToken? sharedToken;
      int downloadCalls = 0;

      final FileWebDavPlaybackCache cache = FileWebDavPlaybackCache(
        client: _FakeWebDavClient(
          onDownload:
              ({
                required String remotePath,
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
                await targetFile.writeAsString('webdav-ok');
                onProgress?.call(1);
              },
        ),
        remoteDataSource: _FakeWebDavRemoteDataSource(),
        cacheDirectoryProvider: () async => tempDir,
      );

      final song = buildRemoteSong(
        title: '并发',
        artist: '歌手',
        sourceId: 'webdav',
        sourceSongId: '/song.mp4',
      );
      final List<double> p1 = <double>[];
      final List<double> p2 = <double>[];
      final CloudDownloadCancellationToken t1 =
          CloudDownloadCancellationToken();
      final CloudDownloadCancellationToken t2 =
          CloudDownloadCancellationToken();

      final f1 = cache.resolve(
        song: song,
        sourceSongId: '/song.mp4',
        onProgress: p1.add,
        cancellationToken: t1,
      );
      final f2 = cache.resolve(
        song: song,
        sourceSongId: '/song.mp4',
        onProgress: p2.add,
        cancellationToken: t2,
      );

      await started.future;
      emitProgress!(0.4);
      t1.cancel();
      await expectLater(f1, throwsA(isA<CloudDownloadCancelledException>()));
      expect(sharedToken!.isCancelled, isFalse);

      emitProgress!(0.9);
      finish.complete();
      final CloudCachedMedia result = await f2;

      expect(downloadCalls, 1);
      expect(p1, <double>[0.4]);
      expect(p2, <double>[0.4, 0.9, 1]);
      expect(await File(result.localPath).readAsString(), 'webdav-ok');
    },
  );

  test(
    'FileSmbPlaybackCache preserves .part when all waiters stop with at least one pause',
    () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'smb-cache-pause-test-',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      final Completer<void> started = Completer<void>();
      final Completer<void> release = Completer<void>();
      File? capturedPart;
      CloudDownloadCancellationToken? sharedToken;

      final FileSmbPlaybackCache cache = FileSmbPlaybackCache(
        client: _FakeSmbClient(
          onDownload:
              ({
                required String remotePath,
                required File targetFile,
                void Function(double progress)? onProgress,
                CloudDownloadCancellationToken? cancellationToken,
              }) async {
                capturedPart = targetFile;
                sharedToken = cancellationToken;
                await targetFile.writeAsString('partial');
                started.complete();
                await release.future;
                cancellationToken?.throwIfCancelled();
              },
        ),
        remoteDataSource: _FakeSmbRemoteDataSource(),
        cacheDirectoryProvider: () async => tempDir,
      );

      final song = buildRemoteSong(
        title: '暂停测试',
        artist: '歌手',
        sourceId: 'smb',
        sourceSongId: '/song.mp4',
      );
      final CloudDownloadCancellationToken t1 =
          CloudDownloadCancellationToken();
      final CloudDownloadCancellationToken t2 =
          CloudDownloadCancellationToken();

      final f1 = cache.resolve(
        song: song,
        sourceSongId: '/song.mp4',
        cancellationToken: t1,
      );
      final f2 = cache.resolve(
        song: song,
        sourceSongId: '/song.mp4',
        cancellationToken: t2,
      );

      await started.future;
      t1.pause();
      await expectLater(f1, throwsA(isA<CloudDownloadPausedException>()));
      expect(sharedToken!.isPaused, isFalse);

      t2.cancel();
      await expectLater(f2, throwsA(isA<CloudDownloadCancelledException>()));
      expect(sharedToken!.isPaused, isTrue);
      expect(sharedToken!.isCancelled, isFalse);

      release.complete();
      // Let background _runEntry finish handling the pause.
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(await capturedPart!.exists(), isTrue);
    },
  );
}

class _FakeWebDavClient extends WebDavClient {
  _FakeWebDavClient({required this.onDownload})
    : super(
        configStore: _DummyWebDavConfigStore(),
        credentialStore: _DummyWebDavCredentialStore(),
      );

  final Future<void> Function({
    required String remotePath,
    required File targetFile,
    void Function(double progress)? onProgress,
    CloudDownloadCancellationToken? cancellationToken,
  })
  onDownload;

  @override
  Future<void> downloadFile({
    required String remotePath,
    required File targetFile,
    void Function(double progress)? onProgress,
    CloudDownloadCancellationToken? cancellationToken,
  }) {
    return onDownload(
      remotePath: remotePath,
      targetFile: targetFile,
      onProgress: onProgress,
      cancellationToken: cancellationToken,
    );
  }
}

class _FakeWebDavRemoteDataSource implements WebDavRemoteDataSource {
  @override
  Future<WebDavRemoteFile> getPlayableFileMeta(String fileId) async {
    return WebDavRemoteFile(
      fileId: fileId,
      path: fileId,
      serverFilename: 'song.mp4',
      isDirectory: false,
      size: 10,
      modifiedAtMillis: 1,
    );
  }

  @override
  Future<List<WebDavRemoteFile>> scanRoot(String rootPath) async =>
      const <WebDavRemoteFile>[];

  @override
  Future<List<WebDavRemoteFile>> searchFiles({
    required String keyword,
    String? rootPath,
  }) async => const <WebDavRemoteFile>[];
}

class _DummyWebDavConfigStore implements WebDavSourceConfigStore {
  @override
  Future<void> clearConfig() async {}

  @override
  Future<WebDavSourceConfig?> loadConfig() async => null;

  @override
  Future<void> saveConfig(WebDavSourceConfig config) async {}
}

class _DummyWebDavCredentialStore implements WebDavCredentialStore {
  @override
  Future<void> clearPassword() async {}

  @override
  Future<String?> readPassword() async => null;

  @override
  Future<void> writePassword(String password) async {}
}

class _FakeSmbClient extends SmbClient {
  _FakeSmbClient({required this.onDownload})
    : super(
        configStore: _DummySmbConfigStore(),
        credentialStore: _DummySmbCredentialStore(),
      );

  final Future<void> Function({
    required String remotePath,
    required File targetFile,
    void Function(double progress)? onProgress,
    CloudDownloadCancellationToken? cancellationToken,
  })
  onDownload;

  @override
  Future<void> downloadFile({
    required String remotePath,
    required File targetFile,
    void Function(double progress)? onProgress,
    CloudDownloadCancellationToken? cancellationToken,
  }) {
    return onDownload(
      remotePath: remotePath,
      targetFile: targetFile,
      onProgress: onProgress,
      cancellationToken: cancellationToken,
    );
  }
}

class _FakeSmbRemoteDataSource implements SmbRemoteDataSource {
  @override
  Future<SmbRemoteFile> getPlayableFileMeta(String fileId) async {
    return SmbRemoteFile(
      fileId: fileId,
      path: fileId,
      serverFilename: 'song.mp4',
      isDirectory: false,
      size: 10,
      modifiedAtMillis: 1,
    );
  }

  @override
  Future<List<SmbRemoteFile>> scanRoot(String rootPath) async =>
      const <SmbRemoteFile>[];

  @override
  Future<List<SmbRemoteFile>> searchFiles({
    required String keyword,
    String? rootPath,
  }) async => const <SmbRemoteFile>[];
}

class _DummySmbConfigStore implements SmbSourceConfigStore {
  @override
  Future<void> clearConfig() async {}

  @override
  Future<SmbSourceConfig?> loadConfig() async => null;

  @override
  Future<void> saveConfig(SmbSourceConfig config) async {}
}

class _DummySmbCredentialStore implements SmbCredentialStore {
  @override
  Future<void> clearPassword() async {}

  @override
  Future<String?> readPassword() async => null;

  @override
  Future<void> writePassword(String password) async {}
}
