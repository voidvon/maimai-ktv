import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:maimai_ktv/core/models/song_identity.dart';
import 'package:maimai_ktv/features/media_library/data/media_index_store.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late MediaIndexStore store;

  setUpAll(sqfliteFfiInit);

  setUp(() async {
    store = MediaIndexStore();
    await store.replaceSourceSongs(
      sourceType: 'webdav',
      sourceRootId: 'webdav:/ktv',
      songs: <SourceSongRecord>[
        _record(sourceSongId: 'song-1', title: '中文歌曲', artist: '周杰伦'),
        _record(
          sourceSongId: 'song-2',
          title: 'Hello World',
          artist: 'Singer A',
        ),
      ],
    );
  });

  tearDown(() async {
    await store.close();
  });

  test(
    'aggregate song search matches initials and preserves exact search',
    () async {
      final initialsPage = await store.queryAggregateSongs(
        pageIndex: 0,
        pageSize: 10,
        searchQuery: 'zw',
      );
      final exactPage = await store.queryAggregateSongs(
        pageIndex: 0,
        pageSize: 10,
        searchQuery: '中文',
      );
      final englishPage = await store.queryAggregateSongs(
        pageIndex: 0,
        pageSize: 10,
        searchQuery: 'WORLD',
      );

      expect(initialsPage.songs.single.title, '中文歌曲');
      expect(exactPage.songs.single.title, '中文歌曲');
      expect(englishPage.songs.single.title, 'Hello World');
    },
  );

  test('aggregate song search rejects full pinyin', () async {
    final page = await store.queryAggregateSongs(
      pageIndex: 0,
      pageSize: 10,
      searchQuery: 'zhongwen',
    );

    expect(page.totalCount, 0);
    expect(page.songs, isEmpty);
  });

  test(
    'aggregate artist search matches initials but not full pinyin',
    () async {
      final initialsPage = await store.queryAggregateArtists(
        pageIndex: 0,
        pageSize: 10,
        searchQuery: 'zjl',
      );
      final fullPinyinPage = await store.queryAggregateArtists(
        pageIndex: 0,
        pageSize: 10,
        searchQuery: 'zhoujielun',
      );

      expect(initialsPage.artists.single.name, '周杰伦');
      expect(fullPinyinPage.totalCount, 0);
    },
  );

  test(
    'SQLite v3 to v4 upgrade preserves settings and backfills derived indexes',
    () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'ktv_v3_upgrade_test_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });
      final String dbPath = path.join(tempDir.path, 'ktv_media_index.db');
      final String aggregateSongId = buildAggregateSongId(
        title: '重庆森林',
        artist: '周杰伦 & 王菲',
      );

      final Database v3Db = await databaseFactoryFfi.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: 3,
          singleInstance: false,
          onCreate: (Database db, int version) async {
            await db.execute('''
              CREATE TABLE source_song_items (
                source_type TEXT NOT NULL,
                source_song_id TEXT NOT NULL,
                source_root_id TEXT,
                title TEXT NOT NULL,
                artist TEXT NOT NULL,
                languages_json TEXT NOT NULL DEFAULT '[]',
                tags_json TEXT NOT NULL DEFAULT '[]',
                search_index TEXT NOT NULL,
                media_locator TEXT,
                file_fingerprint TEXT,
                file_size INTEGER,
                modified_at INTEGER,
                availability_status TEXT NOT NULL DEFAULT 'ready',
                raw_payload_json TEXT NOT NULL DEFAULT '{}',
                updated_at INTEGER NOT NULL,
                PRIMARY KEY (source_type, source_song_id)
              )
            ''');
            await db.execute('''
              CREATE TABLE aggregate_song_items (
                aggregate_song_id TEXT PRIMARY KEY,
                canonical_title TEXT NOT NULL,
                canonical_artist TEXT NOT NULL,
                languages_json TEXT NOT NULL DEFAULT '[]',
                tags_json TEXT NOT NULL DEFAULT '[]',
                search_index TEXT NOT NULL,
                primary_source_type TEXT,
                primary_source_song_id TEXT,
                updated_at INTEGER NOT NULL
              )
            ''');
            await db.execute('''
              CREATE TABLE aggregate_song_links (
                aggregate_song_id TEXT NOT NULL,
                source_type TEXT NOT NULL,
                source_song_id TEXT NOT NULL,
                source_root_id TEXT,
                match_score REAL NOT NULL DEFAULT 1.0,
                is_primary INTEGER NOT NULL DEFAULT 0,
                linked_at INTEGER NOT NULL,
                PRIMARY KEY (aggregate_song_id, source_type, source_song_id)
              )
            ''');
            await db.execute('''
              CREATE TABLE source_sync_states (
                source_type TEXT NOT NULL,
                source_root_id TEXT NOT NULL,
                sync_token TEXT,
                last_synced_at INTEGER,
                sync_status TEXT NOT NULL DEFAULT 'idle',
                last_error TEXT,
                PRIMARY KEY (source_type, source_root_id)
              )
            ''');
            await db.execute('''
              CREATE TABLE app_settings (
                setting_key TEXT NOT NULL PRIMARY KEY,
                setting_value TEXT
              )
            ''');
          },
        ),
      );
      await v3Db.insert('app_settings', <String, Object?>{
        'setting_key': MediaIndexStore.settingSelectedDirectory,
        'setting_value': '/kept/music/dir',
      });
      await v3Db.insert('source_sync_states', <String, Object?>{
        'source_type': 'webdav',
        'source_root_id': 'webdav:/legacy',
        'sync_token': 'tok-1',
        'last_synced_at': 123,
        'sync_status': 'ready',
        'last_error': null,
      });
      await v3Db.insert('source_song_items', <String, Object?>{
        'source_type': 'webdav',
        'source_song_id': 'legacy-1',
        'source_root_id': 'webdav:/legacy',
        'title': '重庆森林',
        'artist': '周杰伦 & 王菲',
        'languages_json': '["国语","粤语"]',
        'tags_json': '["经典"]',
        'search_index': '重庆森林 周杰伦 & 王菲 国语 粤语',
        'media_locator': '/legacy/1.mp4',
        'file_fingerprint': 'fp-legacy-1',
        'file_size': 100,
        'modified_at': 200,
        'availability_status': 'ready',
        'raw_payload_json': '{}',
        'updated_at': 300,
      });
      await v3Db.insert('aggregate_song_items', <String, Object?>{
        'aggregate_song_id': aggregateSongId,
        'canonical_title': '重庆森林',
        'canonical_artist': '周杰伦 & 王菲',
        'languages_json': '["国语","粤语"]',
        'tags_json': '["经典"]',
        'search_index': '重庆森林 周杰伦 & 王菲 国语 粤语',
        'primary_source_type': 'webdav',
        'primary_source_song_id': 'legacy-1',
        'updated_at': 300,
      });
      await v3Db.insert('aggregate_song_links', <String, Object?>{
        'aggregate_song_id': aggregateSongId,
        'source_type': 'webdav',
        'source_song_id': 'legacy-1',
        'source_root_id': 'webdav:/legacy',
        'match_score': 1.0,
        'is_primary': 1,
        'linked_at': 300,
      });
      await v3Db.close();

      final MediaIndexStore upgradedStore = MediaIndexStore(
        databasePath: dbPath,
      );
      addTearDown(upgradedStore.close);

      expect(await upgradedStore.loadSelectedDirectory(), '/kept/music/dir');
      final Database db = await upgradedStore.database;
      expect(await db.getVersion(), 4);

      final List<Map<String, Object?>> syncRows = await db.query(
        MediaIndexStore.sourceSyncStatesTable,
      );
      expect(syncRows.single['sync_token'], 'tok-1');

      final List<Map<String, Object?>> aggregateRows = await db.query(
        MediaIndexStore.aggregateSongItemsTable,
      );
      expect(
        aggregateRows.single[MediaIndexStore.columnPinyinInitials]?.toString(),
        contains('cqsl'),
      );
      expect(
        aggregateRows.single[MediaIndexStore.columnPinyinInitials]?.toString(),
        contains('zqsl'),
      );

      final songByPolyphonic = await upgradedStore.queryAggregateSongs(
        pageIndex: 0,
        pageSize: 10,
        language: '粤语',
        artist: '王菲',
        searchQuery: 'zqsl',
      );
      expect(songByPolyphonic.songs.single.title, '重庆森林');

      final artistPage = await upgradedStore.queryAggregateArtists(
        pageIndex: 0,
        pageSize: 10,
        language: '国语',
        searchQuery: 'wf',
      );
      expect(artistPage.artists.single.name, '王菲');
      expect(artistPage.artists.single.songCount, 1);
    },
  );

  test(
    'live song and artist search handle polyphonic overflow, special chars, and pagination',
    () async {
      await store.replaceSourceSongs(
        sourceType: 'webdav',
        sourceRootId: 'webdav:/ktv',
        songs: <SourceSongRecord>[
          _record(
            sourceSongId: 'poly-1',
            title: '重重重重重重',
            artist: '周杰伦 & 周杰伦',
            languages: const <String>['国语'],
          ),
          _record(
            sourceSongId: 'special-1',
            title: '100%_测试',
            artist: 'A_B & C%D',
            languages: const <String>['100%_语言'],
          ),
          _record(
            sourceSongId: 'decoy-1',
            title: '1000X测试',
            artist: 'AXB&CYD',
            languages: const <String>['国语'],
          ),
          _record(
            sourceSongId: 'page-1',
            title: 'Alpha',
            artist: 'Artist 1',
            languages: const <String>['英语'],
          ),
          _record(
            sourceSongId: 'page-2',
            title: 'Beta',
            artist: 'Artist 2',
            languages: const <String>['英语'],
          ),
          _record(
            sourceSongId: 'page-3',
            title: 'Gamma',
            artist: 'Artist 3',
            languages: const <String>['英语'],
          ),
        ],
      );

      final overflowMatch = await store.queryAggregateSongs(
        pageIndex: 0,
        pageSize: 10,
        searchQuery: 'zczczc',
      );
      final overflowMiss = await store.queryAggregateSongs(
        pageIndex: 0,
        pageSize: 10,
        searchQuery: 'xxxxxx',
      );
      expect(overflowMatch.songs.single.title, '重重重重重重');
      expect(overflowMiss.totalCount, 0);

      final percentSong = await store.queryAggregateSongs(
        pageIndex: 0,
        pageSize: 10,
        searchQuery: '100%',
      );
      final underscoreSong = await store.queryAggregateSongs(
        pageIndex: 0,
        pageSize: 10,
        searchQuery: 'a_b',
      );
      final ampersandSong = await store.queryAggregateSongs(
        pageIndex: 0,
        pageSize: 10,
        searchQuery: 'a_b & c%d',
      );
      final exactLanguageAndArtist = await store.queryAggregateSongs(
        pageIndex: 0,
        pageSize: 10,
        language: '100%_语言',
        artist: 'C%D',
      );
      expect(percentSong.songs.single.title, '100%_测试');
      expect(underscoreSong.songs.single.title, '100%_测试');
      expect(ampersandSong.songs.single.title, '100%_测试');
      expect(exactLanguageAndArtist.songs.single.title, '100%_测试');

      final duplicateArtistCount = await store.queryAggregateArtists(
        pageIndex: 0,
        pageSize: 10,
        searchQuery: 'zjl',
      );
      expect(duplicateArtistCount.artists.single.name, '周杰伦');
      expect(duplicateArtistCount.artists.single.songCount, 1);

      final specialArtistSearch = await store.queryAggregateArtists(
        pageIndex: 0,
        pageSize: 10,
        searchQuery: 'a_b',
      );
      expect(specialArtistSearch.artists.single.name, 'A_B');

      final pagedSongsPage1 = await store.queryAggregateSongs(
        pageIndex: 1,
        pageSize: 2,
        language: '英语',
      );
      final pagedSongsOutOfRange = await store.queryAggregateSongs(
        pageIndex: 5,
        pageSize: 2,
        language: '英语',
      );
      expect(pagedSongsPage1.totalCount, 3);
      expect(pagedSongsPage1.songs.single.title, 'Gamma');
      expect(pagedSongsOutOfRange.totalCount, 3);
      expect(pagedSongsOutOfRange.songs, isEmpty);

      final pagedArtistsPage1 = await store.queryAggregateArtists(
        pageIndex: 1,
        pageSize: 2,
        searchQuery: 'artist',
      );
      expect(pagedArtistsPage1.totalCount, 3);
      expect(pagedArtistsPage1.artists.single.name, 'Artist 3');
    },
  );

  test(
    'batch replaceSourceSongs handles more than 400 rows and clears cleanly',
    () async {
      final List<SourceSongRecord> bulkSongs = List<SourceSongRecord>.generate(
        450,
        (int index) => _record(
          sourceType: 'smb',
          sourceRootId: 'smb:/bulk',
          sourceSongId: 'bulk-$index',
          title: '批量歌曲 $index',
          artist: '歌手 $index',
        ),
      );
      expect(
        await store.replaceSourceSongs(
          sourceType: 'smb',
          sourceRootId: 'smb:/bulk',
          songs: bulkSongs,
        ),
        450,
      );

      final matchedBulk = await store.queryAggregateSongs(
        pageIndex: 0,
        pageSize: 20,
        searchQuery: 'plgq',
      );
      expect(matchedBulk.totalCount, 450);
      expect(matchedBulk.songs.length, 20);

      await store.clearSourceSongs(
        sourceType: 'smb',
        sourceRootId: 'smb:/bulk',
      );
      final afterClear = await store.queryAggregateSongs(
        pageIndex: 0,
        pageSize: 20,
        searchQuery: 'plgq',
      );
      expect(afterClear.totalCount, 0);

      final Database db = await store.database;
      final List<Map<String, Object?>> remainingBulkArtists = await db.query(
        MediaIndexStore.aggregateSongArtistsTable,
        where: '${MediaIndexStore.columnArtistName} LIKE ?',
        whereArgs: <Object?>['歌手 %'],
      );
      expect(remainingBulkArtists, isEmpty);
    },
  );

  test(
    'multi-source priority prefers local > smb > webdav > 115 > baidu_pan > other',
    () async {
      final List<String> order = <String>[
        'other_cloud',
        'baidu_pan',
        '115',
        'webdav',
        'smb',
        'local',
      ];
      for (final String sourceType in order) {
        await store.replaceSourceSongs(
          sourceType: sourceType,
          sourceRootId: '$sourceType:/root',
          songs: <SourceSongRecord>[
            _record(
              sourceType: sourceType,
              sourceRootId: '$sourceType:/root',
              sourceSongId: '$sourceType-shared',
              title: '同曲多源',
              artist: '测试歌手',
            ),
          ],
        );
      }

      for (int i = order.length - 1; i >= 0; i--) {
        final String expectedWinner = order[i];
        final page = await store.queryAggregateSongs(
          pageIndex: 0,
          pageSize: 10,
          activeLocalRootId: 'local:/root',
          searchQuery: '同曲多源',
        );
        expect(page.songs.single.sourceId, expectedWinner);
        await store.clearSourceSongs(
          sourceType: expectedWinner,
          sourceRootId: '$expectedWinner:/root',
        );
      }
    },
  );

  test(
    'localOnly queries exclude cloud songs, resolve multi-source songs to local, and support language/artist/pinyin search',
    () async {
      await store.replaceSourceSongs(
        sourceType: 'local',
        sourceRootId: 'local:/active',
        songs: <SourceSongRecord>[
          _record(
            sourceType: 'local',
            sourceRootId: 'local:/active',
            sourceSongId: 'local-shared',
            title: '中文歌曲',
            artist: '周杰伦 & 王菲',
            languages: const <String>['粤语'],
          ),
          _record(
            sourceType: 'local',
            sourceRootId: 'local:/active',
            sourceSongId: 'local-only',
            title: '本地独享',
            artist: '陈奕迅',
            languages: const <String>['粤语'],
          ),
        ],
      );
      await store.replaceSourceSongs(
        sourceType: 'local',
        sourceRootId: 'local:/other',
        songs: <SourceSongRecord>[
          _record(
            sourceType: 'local',
            sourceRootId: 'local:/other',
            sourceSongId: 'other-local-only',
            title: '其他目录歌曲',
            artist: '林俊杰',
            languages: const <String>['国语'],
          ),
        ],
      );

      final emptyRootSongs = await store.queryAggregateSongs(
        pageIndex: 0,
        pageSize: 10,
        activeLocalRootId: '   ',
        localOnly: true,
      );
      final emptyRootArtists = await store.queryAggregateArtists(
        pageIndex: 0,
        pageSize: 10,
        activeLocalRootId: null,
        localOnly: true,
      );
      expect(emptyRootSongs.totalCount, 0);
      expect(emptyRootSongs.songs, isEmpty);
      expect(emptyRootArtists.totalCount, 0);
      expect(emptyRootArtists.artists, isEmpty);

      final allLocalSongs = await store.queryAggregateSongs(
        pageIndex: 0,
        pageSize: 10,
        activeLocalRootId: 'local:/active',
        localOnly: true,
      );
      expect(allLocalSongs.totalCount, 2);
      expect(allLocalSongs.songs.map((song) => song.sourceId).toSet(), <String>{
        'local',
      });
      expect(allLocalSongs.songs.map((song) => song.title).toSet(), <String>{
        '中文歌曲',
        '本地独享',
      });

      final sharedResolvedLocal = await store.queryAggregateSongs(
        pageIndex: 0,
        pageSize: 10,
        activeLocalRootId: 'local:/active',
        localOnly: true,
        language: '粤语',
        artist: '王菲',
        searchQuery: 'zwgq',
      );
      expect(sharedResolvedLocal.songs.single.sourceId, 'local');
      expect(sharedResolvedLocal.songs.single.sourceSongId, 'local-shared');

      final exactLocalSearch = await store.queryAggregateSongs(
        pageIndex: 0,
        pageSize: 10,
        activeLocalRootId: 'local:/active',
        localOnly: true,
        searchQuery: 'Hello',
      );
      expect(exactLocalSearch.totalCount, 0);

      final localArtists = await store.queryAggregateArtists(
        pageIndex: 0,
        pageSize: 10,
        activeLocalRootId: 'local:/active',
        localOnly: true,
        language: '粤语',
      );
      expect(localArtists.artists.map((artist) => artist.name), <String>[
        '周杰伦',
        '王菲',
        '陈奕迅',
      ]);

      final localArtistPinyin = await store.queryAggregateArtists(
        pageIndex: 0,
        pageSize: 10,
        activeLocalRootId: 'local:/active',
        localOnly: true,
        searchQuery: 'cyx',
      );
      expect(localArtistPinyin.artists.single.name, '陈奕迅');
      expect(localArtistPinyin.artists.single.songCount, 1);

      final otherArtistLeak = await store.queryAggregateArtists(
        pageIndex: 0,
        pageSize: 10,
        activeLocalRootId: 'local:/active',
        localOnly: true,
        searchQuery: 'Singer A',
      );
      expect(otherArtistLeak.totalCount, 0);
    },
  );
}

SourceSongRecord _record({
  String sourceType = 'webdav',
  String sourceRootId = 'webdav:/ktv',
  required String sourceSongId,
  required String title,
  required String artist,
  List<String> languages = const <String>['国语'],
}) {
  return SourceSongRecord(
    sourceType: sourceType,
    sourceSongId: sourceSongId,
    sourceRootId: sourceRootId,
    title: title,
    artist: artist,
    languages: languages,
    tags: const <String>[],
    searchIndex: '$title $artist ${languages.join(' ')}'.toLowerCase(),
    mediaLocator: '/ktv/$sourceSongId.mp4',
    fileFingerprint: 'fingerprint-$sourceSongId',
    fileSize: 1,
    modifiedAtMillis: 1,
  );
}
