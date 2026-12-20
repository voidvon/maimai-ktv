import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maimai_ktv/features/update/application/update_package_downloader.dart';
import 'package:maimai_ktv/features/update/domain/app_update_info.dart';
import 'package:path/path.dart' as path;

void main() {
  test('rejects non-HTTPS remote URLs before issuing requests', () async {
    final Directory tempDir = await Directory.systemTemp.createTemp(
      'update-downloader-https-',
    );
    addTearDown(() => tempDir.delete(recursive: true));
    bool clientCreated = false;
    final HttpUpdatePackageDownloader downloader = HttpUpdatePackageDownloader(
      directoryProvider: () async => tempDir,
      httpClientFactory: () {
        clientCreated = true;
        return HttpClient();
      },
    );

    await expectLater(
      downloader.downloadApk(
        ResolvedAppUpdateTarget(uri: Uri.parse('http://example.com/app.apk')),
      ),
      throwsA(isA<UpdateActionException>()),
    );
    await expectLater(
      downloader.downloadApk(
        ResolvedAppUpdateTarget(uri: Uri.parse('ftp://localhost/app.apk')),
      ),
      throwsA(isA<UpdateActionException>()),
    );
    expect(clientCreated, isFalse);
    expect(
      await Directory(path.join(tempDir.path, 'updates')).exists(),
      isFalse,
    );
  });

  test(
    'downloads from loopback HTTP into .part and atomically renames on valid SHA-256',
    () async {
      final List<int> payload = utf8.encode('fake-apk-binary-payload');
      final String digest = sha256.convert(payload).toString().toUpperCase();
      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(server.close);
      server.listen((HttpRequest request) async {
        request.response.contentLength = payload.length;
        request.response.add(payload);
        await request.response.close();
      });

      final Directory tempDir = await Directory.systemTemp.createTemp(
        'update-downloader-ok-',
      );
      addTearDown(() => tempDir.delete(recursive: true));
      final HttpUpdatePackageDownloader downloader =
          HttpUpdatePackageDownloader(directoryProvider: () async => tempDir);

      final File downloaded = await downloader.downloadApk(
        ResolvedAppUpdateTarget(
          uri: Uri.parse('http://127.0.0.1:${server.port}/release.apk'),
          sha256: digest,
        ),
      );

      expect(await downloaded.exists(), isTrue);
      expect(await downloaded.readAsBytes(), payload);
      expect(await File('${downloaded.path}.part').exists(), isFalse);
    },
  );

  test('deletes .part and leaves no .apk on SHA-256 mismatch', () async {
    final List<int> payload = utf8.encode('corrupted-apk-bytes');
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(server.close);
    server.listen((HttpRequest request) async {
      request.response.contentLength = payload.length;
      request.response.add(payload);
      await request.response.close();
    });

    final Directory tempDir = await Directory.systemTemp.createTemp(
      'update-downloader-bad-sha-',
    );
    addTearDown(() => tempDir.delete(recursive: true));
    final HttpUpdatePackageDownloader downloader = HttpUpdatePackageDownloader(
      directoryProvider: () async => tempDir,
    );

    await expectLater(
      downloader.downloadApk(
        ResolvedAppUpdateTarget(
          uri: Uri.parse('http://127.0.0.1:${server.port}/bad.apk'),
          sha256:
              '0000000000000000000000000000000000000000000000000000000000000000',
        ),
      ),
      throwsA(isA<UpdateActionException>()),
    );

    final Directory updatesDir = Directory(path.join(tempDir.path, 'updates'));
    expect(await updatesDir.list().toList(), isEmpty);
  });

  test('deletes .part and preserves existing .apk on SHA-256 mismatch', () async {
    final List<int> payload = utf8.encode('new-corrupted-apk-bytes');
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(server.close);
    server.listen((HttpRequest request) async {
      request.response.contentLength = payload.length;
      request.response.add(payload);
      await request.response.close();
    });

    final Directory tempDir = await Directory.systemTemp.createTemp(
      'update-downloader-preserve-',
    );
    addTearDown(() => tempDir.delete(recursive: true));
    final Directory updatesDir = Directory(path.join(tempDir.path, 'updates'));
    await updatesDir.create(recursive: true);
    final File existingApk = File(path.join(updatesDir.path, 'app.apk'));
    await existingApk.writeAsString('previous-valid-apk');

    final HttpUpdatePackageDownloader downloader = HttpUpdatePackageDownloader(
      directoryProvider: () async => tempDir,
    );

    await expectLater(
      downloader.downloadApk(
        ResolvedAppUpdateTarget(
          uri: Uri.parse('http://127.0.0.1:${server.port}/app.apk'),
          sha256:
              'ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff',
        ),
      ),
      throwsA(isA<UpdateActionException>()),
    );

    expect(await existingApk.readAsString(), 'previous-valid-apk');
    expect(await File('${existingApk.path}.part').exists(), isFalse);
  });

  test('rejects redirect to non-HTTPS non-loopback host', () async {
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(server.close);
    server.listen((HttpRequest request) async {
      request.response.statusCode = HttpStatus.found;
      request.response.headers.set(
        HttpHeaders.locationHeader,
        'http://example.com/downgraded.apk',
      );
      await request.response.close();
    });

    final Directory tempDir = await Directory.systemTemp.createTemp(
      'update-downloader-redirect-',
    );
    addTearDown(() => tempDir.delete(recursive: true));
    final HttpUpdatePackageDownloader downloader = HttpUpdatePackageDownloader(
      directoryProvider: () async => tempDir,
    );

    await expectLater(
      downloader.downloadApk(
        ResolvedAppUpdateTarget(
          uri: Uri.parse('http://127.0.0.1:${server.port}/app.apk'),
        ),
      ),
      throwsA(isA<UpdateActionException>()),
    );

    final Directory updatesDir = Directory(path.join(tempDir.path, 'updates'));
    expect(await updatesDir.list().toList(), isEmpty);
  });

  test(
    'deletes .part when content length does not match received bytes',
    () async {
      final List<int> payload = utf8.encode('short');
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'update-downloader-short-',
      );
      addTearDown(() => tempDir.delete(recursive: true));
      final HttpUpdatePackageDownloader downloader =
          HttpUpdatePackageDownloader(
            directoryProvider: () async => tempDir,
            httpClientFactory: () => _FakeHttpClient(
              response: _FakeHttpClientResponse(
                statusCode: HttpStatus.ok,
                contentLength: payload.length + 10,
                body: payload,
              ),
            ),
          );

      await expectLater(
        downloader.downloadApk(
          ResolvedAppUpdateTarget(
            uri: Uri.parse('https://example.com/short.apk'),
          ),
        ),
        throwsA(isA<UpdateActionException>()),
      );

      final Directory updatesDir = Directory(
        path.join(tempDir.path, 'updates'),
      );
      expect(await updatesDir.list().toList(), isEmpty);
    },
  );
}

class _FakeHttpClient implements HttpClient {
  _FakeHttpClient({required this.response});

  final HttpClientResponse response;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    return _FakeHttpClientRequest(response);
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientRequest implements HttpClientRequest {
  _FakeHttpClientRequest(this.response);

  final HttpClientResponse response;

  @override
  bool followRedirects = true;

  @override
  Future<HttpClientResponse> close() async => response;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _FakeHttpClientResponse({
    required this.statusCode,
    required this.contentLength,
    required this.body,
  });

  @override
  final int statusCode;

  @override
  final int contentLength;

  final List<int> body;

  @override
  bool get isRedirect => false;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.value(body).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
