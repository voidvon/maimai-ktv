import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:maimai_ktv/features/update/data/update_manifest_client.dart';

void main() {
  test(
    'default loader reads full manifest body before closing client',
    () async {
      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => server.close(force: true));

      server.listen((HttpRequest request) async {
        request.response.statusCode = HttpStatus.ok;
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode(<String, Object?>{
            'platforms': <String, Object?>{
              'android': <String, Object?>{
                'version': '2.0.0',
                'buildNumber': '20',
                'download': <String, Object?>{
                  'mode': 'apk',
                  'url': 'https://example.com/app.apk',
                },
              },
            },
          }),
        );
        await request.response.close();
      });

      final UpdateManifestClient client = UpdateManifestClient(
        manifestUri: Uri.parse('http://127.0.0.1:${server.port}/manifest.json'),
      );
      final manifest = await client.fetchLatestUpdateManifest();
      expect(manifest.platforms, isNotEmpty);
    },
  );
}
