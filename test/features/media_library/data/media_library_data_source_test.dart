import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:maimai_ktv/features/media_library/data/media_index_store.dart';
import 'package:maimai_ktv/features/media_library/data/media_library_data_source.dart';

void main() {
  test(
    'scanLibrary includes common video formats and skips non-video files',
    () async {
      final Directory directory = await Directory.systemTemp.createTemp(
        'ktv_media_library_test_',
      );
      addTearDown(() async {
        if (await directory.exists()) {
          await directory.delete(recursive: true);
        }
      });

      final List<String> supportedFiles = <String>[
        'Singer A - Song A.mp4',
        'Singer B - Song B.MKV',
        'Singer C - Song C.avi',
        'Singer D - Song D.dat',
        'Singer E - Song E.rmvb',
        'Singer F - Song F.mpg',
        'Singer G - Song G.webm',
        'Singer H - Song H.wmv',
      ];
      final List<String> unsupportedFiles = <String>[
        'Singer X - Song X.txt',
        'Singer Y - Song Y.jpg',
        'Singer Z - Song Z.lrc',
      ];

      for (final String fileName in supportedFiles.followedBy(
        unsupportedFiles,
      )) {
        await File('${directory.path}/$fileName').writeAsString('sample');
      }

      final MediaLibraryDataSource dataSource = MediaLibraryDataSource();
      final List<LibrarySong> songs = await dataSource.scanLibrary(
        directory.path,
      );

      expect(
        songs.map((LibrarySong song) => song.fileName).toSet(),
        supportedFiles.toSet(),
      );
    },
  );

  test(
    'scanLibrary computes deterministic head/tail FNV-1a fingerprints in isolate',
    () async {
      final Directory directory = await Directory.systemTemp.createTemp(
        'ktv_media_library_fp_test_',
      );
      addTearDown(() async {
        if (await directory.exists()) {
          await directory.delete(recursive: true);
        }
      });

      final List<int> largeBytes = List<int>.generate(
        160 * 1024,
        (int index) => index % 251,
      );
      final File fileA = File('${directory.path}/Singer A - Large A.mp4');
      final File fileB = File('${directory.path}/Singer B - Large B.mp4');
      await fileA.writeAsBytes(largeBytes);

      final List<int> modifiedMiddleBytes = List<int>.of(largeBytes);
      modifiedMiddleBytes[80 * 1024] ^= 0xff;
      await fileB.writeAsBytes(modifiedMiddleBytes);

      final MediaLibraryDataSource dataSource = MediaLibraryDataSource();
      final List<LibrarySong> songs = await dataSource.scanLibrary(
        directory.path,
      );
      final LibrarySong songA = songs.firstWhere(
        (LibrarySong s) => s.fileName == 'Singer A - Large A.mp4',
      );
      final LibrarySong songB = songs.firstWhere(
        (LibrarySong s) => s.fileName == 'Singer B - Large B.mp4',
      );

      final String expectedFingerprint = _expectedHeadTailFingerprint(
        largeBytes,
      );
      expect(songA.sourceFingerprint, expectedFingerprint);
      expect(songB.sourceFingerprint, expectedFingerprint);

      final File smallFile = File('${directory.path}/Singer C - Small.mp4');
      final List<int> smallBytes = utf8.encode('small-video-bytes');
      await smallFile.writeAsBytes(smallBytes);
      final List<LibrarySong> smallScan = await dataSource.scanLibrary(
        directory.path,
      );
      final LibrarySong songSmall = smallScan.firstWhere(
        (LibrarySong s) => s.fileName == 'Singer C - Small.mp4',
      );
      expect(
        songSmall.sourceFingerprint,
        _expectedHeadTailFingerprint(smallBytes),
      );
    },
  );

  test(
    'scanLibrary reuses cached fingerprints only when size and mtime match',
    () async {
      final Directory directory = await Directory.systemTemp.createTemp(
        'ktv_media_library_cache_test_',
      );
      addTearDown(() async {
        if (await directory.exists()) {
          await directory.delete(recursive: true);
        }
      });

      final File absCachedFile = File(
        '${directory.path}/Singer A - Cached.mp4',
      );
      final Directory subDir = Directory('${directory.path}/sub');
      await subDir.create();
      final File relCachedFile = File('${subDir.path}/Singer B - Relative.mp4');
      final File staleCachedFile = File(
        '${directory.path}/Singer C - Stale.mp4',
      );
      await absCachedFile.writeAsString('alpha');
      await relCachedFile.writeAsString('beta');
      await staleCachedFile.writeAsString('gamma');

      final FileStat absStat = await absCachedFile.stat();
      final FileStat relStat = await relCachedFile.stat();
      final FileStat staleStat = await staleCachedFile.stat();

      final MediaLibraryDataSource dataSource = MediaLibraryDataSource();
      final List<LibrarySong> songs = await dataSource.scanLibrary(
        directory.path,
        cachedFingerprintsByPath: <String, CachedLocalSongFingerprint>{
          absCachedFile.path: CachedLocalSongFingerprint(
            fileSize: absStat.size,
            modifiedAtMillis: absStat.modified.millisecondsSinceEpoch,
            sourceFingerprint: 'cached:abs-hit',
          ),
          'sub/Singer B - Relative.mp4': CachedLocalSongFingerprint(
            fileSize: relStat.size,
            modifiedAtMillis: relStat.modified.millisecondsSinceEpoch,
            sourceFingerprint: 'cached:rel-hit',
          ),
          staleCachedFile.path: CachedLocalSongFingerprint(
            fileSize: staleStat.size + 1,
            modifiedAtMillis: staleStat.modified.millisecondsSinceEpoch,
            sourceFingerprint: 'cached:stale-miss',
          ),
        },
      );
      final Map<String, LibrarySong> byName = <String, LibrarySong>{
        for (final LibrarySong song in songs) song.fileName: song,
      };
      expect(
        byName['Singer A - Cached.mp4']!.sourceFingerprint,
        'cached:abs-hit',
      );
      expect(
        byName['Singer B - Relative.mp4']!.sourceFingerprint,
        'cached:rel-hit',
      );
      expect(
        byName['Singer C - Stale.mp4']!.sourceFingerprint,
        _expectedHeadTailFingerprint(utf8.encode('gamma')),
      );
    },
  );

  test(
    'scanLibrary throws FileSystemException for missing directory',
    () async {
      final MediaLibraryDataSource dataSource = MediaLibraryDataSource();
      await expectLater(
        dataSource.scanLibrary('/nonexistent_ktv_dir_should_not_exist'),
        throwsA(isA<FileSystemException>()),
      );
    },
  );

  test('LibrarySong defaults languages to 其它', () {
    const LibrarySong song = LibrarySong(
      title: 'Title',
      artist: 'Artist',
      mediaPath: '/music/t.mp4',
      fileName: 't.mp4',
      relativePath: 't.mp4',
      fileSize: 1,
      modifiedAtMillis: 1,
      sourceFingerprint: 'fp',
      extension: '.mp4',
    );
    expect(song.languages, const <String>['其它']);
  });
}

String _expectedHeadTailFingerprint(List<int> bytes) {
  const int chunkSize = 64 * 1024;
  final int fileSize = bytes.length;
  final List<List<int>> chunks = <List<int>>[utf8.encode('v1:$fileSize:')];
  final int headSize = fileSize < chunkSize ? fileSize : chunkSize;
  if (headSize > 0) {
    chunks.add(bytes.sublist(0, headSize));
  }
  if (fileSize > chunkSize) {
    final int tailSize = fileSize <= chunkSize * 2
        ? fileSize - headSize
        : chunkSize;
    if (tailSize > 0) {
      chunks.add(bytes.sublist(fileSize - tailSize));
    }
  }
  const int offsetBasis = 0xcbf29ce484222325;
  const int prime = 0x100000001b3;
  const int mask = 0xffffffffffffffff;
  int hash = offsetBasis;
  for (final List<int> chunk in chunks) {
    for (final int byte in chunk) {
      hash ^= byte & 0xff;
      hash = (hash * prime) & mask;
    }
  }
  final String hashText = hash
      .toUnsigned(64)
      .toRadixString(16)
      .padLeft(16, '0');
  return 'content:$fileSize:$hashText';
}
