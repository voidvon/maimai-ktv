import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maimai_ktv/features/media_library/data/android_storage_data_source.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel(
    'com.app0122.maimai.app/android_storage',
  );
  final AndroidStorageDataSource dataSource = AndroidStorageDataSource();

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test(
    'scanLibrary parses languages, tags, fileSize, and modifiedAtMillis',
    () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            expect(call.method, 'scanLibrary');
            expect(call.arguments, <Object?, Object?>{
              'rootUri': 'content://tree/ktv',
            });
            return <Map<String, Object?>>[
              <String, Object?>{
                'title': '海阔天空',
                'artist': 'Beyond',
                'languages': <Object?>['粤语', '  ', '国语'],
                'tags': <Object?>['经典', 'Live'],
                'filePath': 'content://tree/ktv/document/1',
                'fileName': 'Beyond-海阔天空-粤语-经典.mp4',
                'extension': 'mp4',
                'fileSize': 12345678,
                'modifiedAtMillis': 1700000000000,
              },
              <String, Object?>{
                'title': '稻香',
                'artist': '周杰伦',
                'filePath': 'content://tree/ktv/document/2',
                'fileName': '周杰伦-稻香-国语.mp4',
                'extension': 'mp4',
              },
            ];
          });

      final List<AndroidLibrarySong> songs = await dataSource.scanLibrary(
        'content://tree/ktv',
      );

      expect(songs, hasLength(2));
      expect(songs[0].title, '海阔天空');
      expect(songs[0].artist, 'Beyond');
      expect(songs[0].languages, <String>['粤语', '国语']);
      expect(songs[0].tags, <String>['经典', 'Live']);
      expect(songs[0].fileSize, 12345678);
      expect(songs[0].modifiedAtMillis, 1700000000000);

      expect(songs[1].title, '稻香');
      expect(songs[1].artist, '周杰伦');
      expect(songs[1].languages, isEmpty);
      expect(songs[1].tags, isEmpty);
      expect(songs[1].fileSize, 0);
      expect(songs[1].modifiedAtMillis, 0);
    },
  );
}
