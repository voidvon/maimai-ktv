import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maimai_ktv/core/models/artist.dart';
import 'package:maimai_ktv/core/models/song.dart';
import 'package:maimai_ktv/core/models/song_identity.dart';
import 'package:maimai_ktv/core/models/song_page.dart';
import 'package:maimai_ktv/features/media_library/data/android_storage_data_source.dart';
import 'package:maimai_ktv/features/media_library/data/media_index_store.dart';
import 'package:maimai_ktv/features/media_library/data/media_library_data_source.dart';
import 'package:maimai_ktv/features/media_library/data/media_library_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakeMediaLibraryDataSource extends MediaLibraryDataSource {
  _FakeMediaLibraryDataSource(this.songs);

  final List<LibrarySong> songs;
  int scanCallCount = 0;

  @override
  Future<List<LibrarySong>> scanLibrary(
    String rootPath, {
    Map<String, CachedLocalSongFingerprint> cachedFingerprintsByPath =
        const <String, CachedLocalSongFingerprint>{},
  }) async {
    scanCallCount += 1;
    return songs;
  }
}

class _FakeAndroidStorageDataSource extends AndroidStorageDataSource {
  _FakeAndroidStorageDataSource(this.songs);

  final List<AndroidLibrarySong> songs;
  int scanCallCount = 0;

  @override
  Future<List<AndroidLibrarySong>> scanLibrary(String rootUri) async {
    scanCallCount += 1;
    return songs;
  }
}

class _TrackingMediaIndexStore extends MediaIndexStore {
  int loadLocalSongsCallCount = 0;
  int hasLocalSongsCallCount = 0;
  bool hasConfiguredAggregateSourcesValue = false;

  @override
  Future<List<Song>> loadLocalSongs({required String sourceRootId}) {
    loadLocalSongsCallCount += 1;
    return super.loadLocalSongs(sourceRootId: sourceRootId);
  }

  @override
  Future<bool> hasLocalSongs({required String sourceRootId}) {
    hasLocalSongsCallCount += 1;
    return super.hasLocalSongs(sourceRootId: sourceRootId);
  }

  @override
  Future<bool> hasConfiguredAggregateSources({
    String? activeLocalRootId,
  }) async {
    return hasConfiguredAggregateSourcesValue;
  }
}

LibrarySong _librarySong({
  required String title,
  required String artist,
  String language = '国语',
}) {
  return LibrarySong(
    title: title,
    artist: artist,
    mediaPath: '/music/$title.mp4',
    fileName: '$artist-$title-$language.mp4',
    relativePath: '$artist-$title-$language.mp4',
    fileSize: 1,
    modifiedAtMillis: 1,
    sourceFingerprint: 'fingerprint-$title',
    extension: '.mp4',
    languages: <String>[language],
  );
}

void main() {
  setUpAll(sqfliteFfiInit);

  test(
    'scanLibrary indexes songs and querySongs applies SQLite filters',
    () async {
      final _FakeMediaLibraryDataSource dataSource =
          _FakeMediaLibraryDataSource(<LibrarySong>[
            const LibrarySong(
              title: 'Blue Sky',
              artist: 'Singer A',
              mediaPath: '/music/blue-sky.mp4',
              fileName: 'Singer A-Blue Sky-English.mp4',
              relativePath: 'Singer A-Blue Sky-English.mp4',
              fileSize: 1,
              modifiedAtMillis: 1,
              sourceFingerprint: 'fp-1',
              extension: '.mp4',
              languages: <String>['English'],
            ),
            const LibrarySong(
              title: '青花瓷',
              artist: '周杰伦',
              mediaPath: '/music/qinghuaci.mp4',
              fileName: '周杰伦-青花瓷-国语.mp4',
              relativePath: '周杰伦-青花瓷-国语.mp4',
              fileSize: 1,
              modifiedAtMillis: 1,
              sourceFingerprint: 'fp-2',
              extension: '.mp4',
              languages: <String>['国语'],
            ),
          ]);
      final MediaIndexStore mediaIndexStore = MediaIndexStore();
      addTearDown(mediaIndexStore.close);
      final MediaLibraryRepository repository = MediaLibraryRepository(
        mediaLibraryDataSource: dataSource,
        mediaIndexStore: mediaIndexStore,
      );

      expect(await repository.scanLibrary('/music'), 2);

      final SongPage exactPage = await repository.querySongs(
        directory: '/music',
        pageIndex: 0,
        pageSize: 10,
        language: '国语',
        searchQuery: '周杰',
      );
      final SongPage initialsPage = await repository.querySongs(
        directory: '/music',
        pageIndex: 0,
        pageSize: 10,
        language: '国语',
        searchQuery: 'qhc',
      );
      final SongPage fullPinyinPage = await repository.querySongs(
        directory: '/music',
        pageIndex: 0,
        pageSize: 10,
        language: '国语',
        searchQuery: 'qinghuaci',
      );

      expect(dataSource.scanCallCount, 1);
      expect(exactPage.totalCount, 1);
      expect(exactPage.songs.single.title, '青花瓷');
      expect(initialsPage.songs.single.title, '青花瓷');
      expect(fullPinyinPage.totalCount, 0);
    },
  );

  test(
    'hasConfiguredAggregatedSources short-circuits when local directory exists',
    () async {
      final _TrackingMediaIndexStore mediaIndexStore =
          _TrackingMediaIndexStore()
            ..hasConfiguredAggregateSourcesValue = false;
      addTearDown(mediaIndexStore.close);
      final MediaLibraryRepository repository = MediaLibraryRepository(
        mediaIndexStore: mediaIndexStore,
      );

      expect(
        await repository.hasConfiguredAggregatedSources(
          localDirectory: '/music',
        ),
        isTrue,
      );
      expect(
        await repository.hasConfiguredAggregatedSources(localDirectory: null),
        isFalse,
      );
    },
  );

  test(
    'querySongs and queryArtists use SQLite localOnly index without loading all songs or leaking cloud songs',
    () async {
      final _TrackingMediaIndexStore mediaIndexStore =
          _TrackingMediaIndexStore();
      addTearDown(mediaIndexStore.close);
      await mediaIndexStore.replaceLocalSongs(
        sourceRootId: '/music',
        songs: List<LibrarySong>.generate(
          6,
          (int index) =>
              _librarySong(title: 'Song $index', artist: 'Singer $index'),
          growable: false,
        ),
      );
      await mediaIndexStore.replaceSourceSongs(
        sourceType: 'webdav',
        sourceRootId: 'webdav:/ktv',
        songs: const <SourceSongRecord>[
          SourceSongRecord(
            sourceType: 'webdav',
            sourceSongId: 'cloud-1',
            sourceRootId: 'webdav:/ktv',
            title: 'Song Cloud',
            artist: 'Singer Cloud',
            languages: <String>['国语'],
            tags: <String>[],
            searchIndex: 'song cloud singer cloud 国语',
            mediaLocator: 'webdav://cloud-1.mp4',
            fileFingerprint: 'fp-cloud-1',
            fileSize: 10,
            modifiedAtMillis: 10,
          ),
        ],
      );
      final MediaLibraryRepository repository = MediaLibraryRepository(
        mediaIndexStore: mediaIndexStore,
      );

      final SongPage firstSongPage = await repository.querySongs(
        directory: '/music',
        pageIndex: 0,
        pageSize: 2,
        language: ' 国语 ',
        searchQuery: ' SONG ',
      );
      final SongPage secondSongPage = await repository.querySongs(
        directory: '/music',
        pageIndex: 1,
        pageSize: 2,
        language: '国语',
        searchQuery: 'song',
      );
      final firstArtistPage = await repository.queryArtists(
        directory: '/music',
        pageIndex: 0,
        pageSize: 2,
        language: '国语',
        searchQuery: 'singer',
      );
      final secondArtistPage = await repository.queryArtists(
        directory: '/music',
        pageIndex: 1,
        pageSize: 2,
        language: ' 国语 ',
        searchQuery: ' SINGER ',
      );

      expect(mediaIndexStore.loadLocalSongsCallCount, 0);
      expect(mediaIndexStore.hasLocalSongsCallCount, greaterThan(0));
      expect(firstSongPage.totalCount, 6);
      expect(firstSongPage.songs.map((Song song) => song.title), <String>[
        'Song 0',
        'Song 1',
      ]);
      expect(secondSongPage.songs.map((Song song) => song.title), <String>[
        'Song 2',
        'Song 3',
      ]);
      expect(firstArtistPage.totalCount, 6);
      expect(
        firstArtistPage.artists.map((Artist artist) => artist.name),
        <String>['Singer 0', 'Singer 1'],
      );
      expect(
        secondArtistPage.artists.map((Artist artist) => artist.name),
        <String>['Singer 2', 'Singer 3'],
      );
    },
  );

  test(
    'scanLibrary replaces indexed local songs and artists in SQLite',
    () async {
      final List<LibrarySong> scannedSongs = <LibrarySong>[
        _librarySong(title: 'Old Song', artist: 'Old Singer'),
      ];
      final _FakeMediaLibraryDataSource dataSource =
          _FakeMediaLibraryDataSource(scannedSongs);
      final MediaIndexStore mediaIndexStore = MediaIndexStore();
      addTearDown(mediaIndexStore.close);
      final MediaLibraryRepository repository = MediaLibraryRepository(
        mediaLibraryDataSource: dataSource,
        mediaIndexStore: mediaIndexStore,
      );

      await repository.scanLibrary('/music');
      expect(
        (await repository.querySongs(
          directory: '/music',
          pageIndex: 0,
          pageSize: 10,
        )).songs.single.title,
        'Old Song',
      );
      expect(
        (await repository.queryArtists(
          directory: '/music',
          pageIndex: 0,
          pageSize: 10,
        )).artists.single.name,
        'Old Singer',
      );

      scannedSongs
        ..clear()
        ..add(_librarySong(title: 'New Song', artist: 'New Singer'));
      await repository.scanLibrary('/music');

      expect(
        (await repository.querySongs(
          directory: '/music',
          pageIndex: 0,
          pageSize: 10,
        )).songs.single.title,
        'New Song',
      );
      expect(
        (await repository.queryArtists(
          directory: '/music',
          pageIndex: 0,
          pageSize: 10,
        )).artists.single.name,
        'New Singer',
      );
    },
  );

  test(
    'Android SAF scanLibrary preserves native metadata and falls back to filename parser',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      const String treeUri = 'content://tree/ktv';
      final _FakeAndroidStorageDataSource androidDataSource =
          _FakeAndroidStorageDataSource(const <AndroidLibrarySong>[
            AndroidLibrarySong(
              title: '海阔天空',
              artist: 'Beyond',
              mediaPath: 'content://tree/ktv/document/1',
              fileName: 'Beyond-海阔天空.mp4',
              extension: 'mp4',
              languages: <String>['粤语'],
              tags: <String>['经典', 'Live'],
              fileSize: 4096,
              modifiedAtMillis: 1700000001234,
            ),
            AndroidLibrarySong(
              title: '青花瓷',
              artist: '周杰伦',
              mediaPath: 'content://tree/ktv/document/2',
              fileName: '周杰伦-青花瓷-国语-流行.mp4',
              extension: 'mp4',
            ),
            AndroidLibrarySong(
              title: '光辉岁月',
              artist: 'Beyond',
              mediaPath: 'content://tree/ktv/document/3',
              fileName: 'Beyond-光辉岁月-粤语-经典.mp4',
              extension: 'mp4',
              tags: <String>['Live'],
            ),
          ]);
      final MediaIndexStore mediaIndexStore = MediaIndexStore();
      addTearDown(mediaIndexStore.close);
      final MediaLibraryRepository repository = MediaLibraryRepository(
        androidStorageDataSource: androidDataSource,
        mediaIndexStore: mediaIndexStore,
      );

      expect(await repository.scanLibrary(treeUri), 3);

      final SongPage cantonesePage = await repository.querySongs(
        directory: treeUri,
        pageIndex: 0,
        pageSize: 10,
        language: '粤语',
      );
      expect(cantonesePage.totalCount, 2);
      final Song nativeSong = cantonesePage.songs.firstWhere(
        (Song song) => song.title == '海阔天空',
      );
      expect(nativeSong.languages, <String>['粤语']);
      expect(nativeSong.tags, <String>['经典', 'Live']);
      expect(nativeSong.searchIndex, contains('粤语'));
      expect(nativeSong.searchIndex, contains('经典'));
      expect(nativeSong.searchIndex, contains('live'));
      expect(
        nativeSong.sourceSongId,
        buildLocalSourceSongId(
          fingerprint: buildLocalMetadataFingerprint(
            locator: 'content://tree/ktv/document/1',
            fileSize: 4096,
            modifiedAtMillis: 1700000001234,
          ),
        ),
      );

      final Song tagPreservedSong = cantonesePage.songs.firstWhere(
        (Song song) => song.title == '光辉岁月',
      );
      expect(tagPreservedSong.languages, <String>['粤语']);
      expect(tagPreservedSong.tags, <String>['Live']);

      final SongPage mandarinPage = await repository.querySongs(
        directory: treeUri,
        pageIndex: 0,
        pageSize: 10,
        language: '国语',
        searchQuery: '流行',
      );
      expect(mandarinPage.totalCount, 1);
      final Song parsedSong = mandarinPage.songs.single;
      expect(parsedSong.title, '青花瓷');
      expect(parsedSong.languages, <String>['国语']);
      expect(parsedSong.tags, <String>['流行']);
      expect(
        parsedSong.sourceSongId,
        buildLocalSourceSongId(
          fingerprint: buildLocalMetadataFingerprint(
            locator: 'content://tree/ktv/document/2',
          ),
        ),
      );
    },
  );
}
