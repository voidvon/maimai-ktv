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
      expect(await db.getVersion(), 5);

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

  test(
    'sequential keyset pagination for aggregate songs matches full ordered result across mixed case, duplicates, localOnly, and jumps',
    () async {
      final List<SourceSongRecord> webdavSongs = <SourceSongRecord>[
        _record(sourceSongId: 's-1', title: 'alpha', artist: 'Singer One'),
        _record(sourceSongId: 's-2', title: 'Beta', artist: 'Singer Two'),
        _record(sourceSongId: 's-3', title: 'aLpha', artist: 'artist b'),
        _record(sourceSongId: 's-4', title: 'Alpha', artist: 'Artist A'),
        _record(sourceSongId: 's-5', title: 'gamma', artist: 'Singer Three'),
        _record(sourceSongId: 's-6', title: 'DELTA', artist: 'Singer Four'),
        _record(sourceSongId: 's-7', title: 'beta', artist: 'artist c'),
        _record(sourceSongId: 's-8', title: 'Same', artist: 'Artist B'),
        _record(sourceSongId: 's-9', title: 'same', artist: 'Artist A'),
        _record(sourceSongId: 's-10', title: 'SAME', artist: 'artist c'),
      ];
      await store.replaceSourceSongs(
        sourceType: 'webdav',
        sourceRootId: 'webdav:/ktv',
        songs: webdavSongs,
      );
      await store.replaceSourceSongs(
        sourceType: 'local',
        sourceRootId: 'local:/active',
        songs: <SourceSongRecord>[
          _record(
            sourceType: 'local',
            sourceRootId: 'local:/active',
            sourceSongId: 'l-1',
            title: 'Local z',
            artist: 'Local Artist',
          ),
          _record(
            sourceType: 'local',
            sourceRootId: 'local:/active',
            sourceSongId: 'l-2',
            title: 'local A',
            artist: 'Local Artist',
          ),
          _record(
            sourceType: 'local',
            sourceRootId: 'local:/active',
            sourceSongId: 'l-3',
            title: 'Local b',
            artist: 'Local Artist',
          ),
          _record(
            sourceType: 'local',
            sourceRootId: 'local:/active',
            sourceSongId: 'l-4',
            title: 'Local a',
            artist: 'Another Local',
          ),
          _record(
            sourceType: 'local',
            sourceRootId: 'local:/active',
            sourceSongId: 'l-5',
            title: 'Local C',
            artist: 'Local Artist',
          ),
        ],
      );

      // Insert duplicate (canonical_title, canonical_artist) rows whose
      // aggregate_song_id values differ only in ASCII case to verify BINARY
      // tie-breaking matches ORDER BY aggregate_song_id ASC.
      final Database db = await store.database;
      for (final ({String aggId, String sourceId}) dup
          in <({String aggId, String sourceId})>[
            (aggId: 'dup-a', sourceId: 'dup-src-a'),
            (aggId: 'dup-B', sourceId: 'dup-src-b'),
          ]) {
        await db.insert(MediaIndexStore.sourceSongItemsTable, <String, Object?>{
          MediaIndexStore.columnSourceType: 'webdav',
          MediaIndexStore.columnSourceSongId: dup.sourceId,
          MediaIndexStore.columnSourceRootId: 'webdav:/ktv',
          MediaIndexStore.columnTitle: 'DupTitle',
          MediaIndexStore.columnArtist: 'DupArtist',
          MediaIndexStore.columnLanguagesJson: '["国语"]',
          MediaIndexStore.columnTagsJson: '[]',
          MediaIndexStore.columnSearchIndex: 'duptitle dupartist 国语',
          MediaIndexStore.columnMediaLocator: '/ktv/${dup.sourceId}.mp4',
          MediaIndexStore.columnFileFingerprint: 'fp-${dup.sourceId}',
          MediaIndexStore.columnFileSize: 1,
          MediaIndexStore.columnModifiedAt: 1,
          MediaIndexStore.columnAvailabilityStatus: 'ready',
          MediaIndexStore.columnRawPayloadJson: '{}',
          MediaIndexStore.columnUpdatedAt: 1,
        });
        await db
            .insert(MediaIndexStore.aggregateSongItemsTable, <String, Object?>{
              MediaIndexStore.columnAggregateSongId: dup.aggId,
              MediaIndexStore.columnCanonicalTitle: 'DupTitle',
              MediaIndexStore.columnCanonicalArtist: 'DupArtist',
              MediaIndexStore.columnLanguagesJson: '["国语"]',
              MediaIndexStore.columnTagsJson: '[]',
              MediaIndexStore.columnSearchIndex: 'duptitle dupartist 国语',
              MediaIndexStore.columnPinyinInitials: 'dt da',
              MediaIndexStore.columnPrimarySourceType: 'webdav',
              MediaIndexStore.columnPrimarySourceSongId: dup.sourceId,
              MediaIndexStore.columnUpdatedAt: 1,
            });
        await db
            .insert(MediaIndexStore.aggregateSongLinksTable, <String, Object?>{
              MediaIndexStore.columnAggregateSongId: dup.aggId,
              MediaIndexStore.columnSourceType: 'webdav',
              MediaIndexStore.columnSourceSongId: dup.sourceId,
              MediaIndexStore.columnSourceRootId: 'webdav:/ktv',
              MediaIndexStore.columnMatchScore: 1.0,
              MediaIndexStore.columnIsPrimary: 1,
              MediaIndexStore.columnLinkedAt: 1,
            });
        await db.insert(
          MediaIndexStore.aggregateSongArtistsTable,
          <String, Object?>{
            MediaIndexStore.columnAggregateSongId: dup.aggId,
            MediaIndexStore.columnArtistName: 'DupArtist',
            MediaIndexStore.columnArtistNameLower: 'dupartist',
            MediaIndexStore.columnArtistPinyinInitials: 'da',
          },
        );
        await db.insert(
          MediaIndexStore.aggregateSongLanguagesTable,
          <String, Object?>{
            MediaIndexStore.columnAggregateSongId: dup.aggId,
            MediaIndexStore.columnLanguage: '国语',
          },
        );
      }

      final fullPage = await store.queryAggregateSongs(
        pageIndex: 0,
        pageSize: 100,
        activeLocalRootId: 'local:/active',
      );
      final List<String> expectedIds = fullPage.songs
          .map((song) => song.songId)
          .toList(growable: false);
      expect(fullPage.totalCount, expectedIds.length);
      expect(
        expectedIds.indexOf('dup-B'),
        lessThan(expectedIds.indexOf('dup-a')),
      );

      final List<String> sequentialIds = <String>[];
      const int pageSize = 2;
      final int pageCount = (expectedIds.length / pageSize).ceil();
      for (int pageIndex = 0; pageIndex <= pageCount; pageIndex++) {
        final page = await store.queryAggregateSongs(
          pageIndex: pageIndex,
          pageSize: pageSize,
          activeLocalRootId: 'local:/active',
        );
        expect(page.totalCount, expectedIds.length);
        expect(page.pageIndex, pageIndex);
        expect(page.pageSize, pageSize);
        if (pageIndex == pageCount) {
          expect(page.songs, isEmpty);
        } else {
          sequentialIds.addAll(page.songs.map((song) => song.songId));
        }
      }
      expect(sequentialIds, expectedIds);

      // Random/backwards jumps and switching pageSize fall back cleanly and
      // resume keyset paging on the next sequential page.
      final jumpTo3 = await store.queryAggregateSongs(
        pageIndex: 3,
        pageSize: pageSize,
        activeLocalRootId: 'local:/active',
      );
      expect(
        jumpTo3.songs.map((song) => song.songId),
        expectedIds.sublist(6, 8),
      );
      final backTo1 = await store.queryAggregateSongs(
        pageIndex: 1,
        pageSize: pageSize,
        activeLocalRootId: 'local:/active',
      );
      expect(
        backTo1.songs.map((song) => song.songId),
        expectedIds.sublist(2, 4),
      );
      final resumeAt2 = await store.queryAggregateSongs(
        pageIndex: 2,
        pageSize: pageSize,
        activeLocalRootId: 'local:/active',
      );
      expect(
        resumeAt2.songs.map((song) => song.songId),
        expectedIds.sublist(4, 6),
      );
      final differentPageSize = await store.queryAggregateSongs(
        pageIndex: 1,
        pageSize: 3,
        activeLocalRootId: 'local:/active',
      );
      expect(
        differentPageSize.songs.map((song) => song.songId),
        expectedIds.sublist(3, 6),
      );
      final backTo0 = await store.queryAggregateSongs(
        pageIndex: 0,
        pageSize: pageSize,
        activeLocalRootId: 'local:/active',
      );
      expect(
        backTo0.songs.map((song) => song.songId),
        expectedIds.sublist(0, 2),
      );

      // localOnly sequential paging excludes cloud songs and matches full fetch.
      final fullLocal = await store.queryAggregateSongs(
        pageIndex: 0,
        pageSize: 100,
        activeLocalRootId: 'local:/active',
        localOnly: true,
      );
      final List<String> expectedLocalIds = fullLocal.songs
          .map((song) => song.songId)
          .toList(growable: false);
      expect(expectedLocalIds.length, 5);
      final List<String> pagedLocalIds = <String>[];
      for (int pageIndex = 0; pageIndex <= 3; pageIndex++) {
        final page = await store.queryAggregateSongs(
          pageIndex: pageIndex,
          pageSize: 2,
          activeLocalRootId: 'local:/active',
          localOnly: true,
        );
        expect(page.totalCount, expectedLocalIds.length);
        expect(page.songs.every((song) => song.sourceId == 'local'), isTrue);
        pagedLocalIds.addAll(page.songs.map((song) => song.songId));
      }
      expect(pagedLocalIds, expectedLocalIds);
    },
  );

  test(
    'sequential keyset pagination for aggregate artists handles case variants deterministically',
    () async {
      await store.replaceSourceSongs(
        sourceType: 'webdav',
        sourceRootId: 'webdav:/ktv',
        songs: <SourceSongRecord>[
          _record(sourceSongId: 'a-1', title: 'S1', artist: 'abc'),
          _record(sourceSongId: 'a-2', title: 'S2', artist: 'Abc'),
          _record(sourceSongId: 'a-3', title: 'S3', artist: 'aBc'),
          _record(sourceSongId: 'a-4', title: 'S4', artist: 'abc'),
          _record(sourceSongId: 'a-5', title: 'S5', artist: 'Bcd'),
          _record(sourceSongId: 'a-6', title: 'S6', artist: 'bcd'),
          _record(sourceSongId: 'a-7', title: 'S7', artist: 'Zed'),
          _record(sourceSongId: 'a-8', title: 'S8', artist: 'zed'),
          _record(sourceSongId: 'a-9', title: 'S9', artist: '周杰伦'),
          _record(sourceSongId: 'a-10', title: 'S10', artist: '王菲'),
        ],
      );

      final fullArtists = await store.queryAggregateArtists(
        pageIndex: 0,
        pageSize: 100,
      );
      final List<String> expectedNames = fullArtists.artists
          .map((artist) => artist.name)
          .toList(growable: false);
      expect(expectedNames, <String>[
        'Abc',
        'aBc',
        'abc',
        'Bcd',
        'bcd',
        'Zed',
        'zed',
        '周杰伦',
        '王菲',
      ]);
      final Map<String, int> expectedCounts = <String, int>{
        for (final artist in fullArtists.artists) artist.name: artist.songCount,
      };
      expect(expectedCounts['abc'], 2);
      expect(expectedCounts['Abc'], 1);
      expect(expectedCounts['aBc'], 1);

      final List<String> sequentialNames = <String>[];
      final Map<String, int> sequentialCounts = <String, int>{};
      const int pageSize = 2;
      final int pageCount = (expectedNames.length / pageSize).ceil();
      for (int pageIndex = 0; pageIndex <= pageCount; pageIndex++) {
        final page = await store.queryAggregateArtists(
          pageIndex: pageIndex,
          pageSize: pageSize,
        );
        expect(page.totalCount, expectedNames.length);
        if (pageIndex == pageCount) {
          expect(page.artists, isEmpty);
        } else {
          for (final artist in page.artists) {
            sequentialNames.add(artist.name);
            sequentialCounts[artist.name] = artist.songCount;
          }
        }
      }
      expect(sequentialNames, expectedNames);
      expect(sequentialCounts, expectedCounts);

      // Backwards jump then sequential resume.
      final backTo1 = await store.queryAggregateArtists(
        pageIndex: 1,
        pageSize: pageSize,
      );
      expect(
        backTo1.artists.map((artist) => artist.name),
        expectedNames.sublist(2, 4),
      );
      final resumeAt2 = await store.queryAggregateArtists(
        pageIndex: 2,
        pageSize: pageSize,
      );
      expect(
        resumeAt2.artists.map((artist) => artist.name),
        expectedNames.sublist(4, 6),
      );
    },
  );

  test(
    'cursor caches invalidate on replaceSourceSongs, clearSourceSongs, close, and stay accurate beyond cache bound',
    () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'ktv_cursor_invalidation_test_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });
      final String dbPath = path.join(tempDir.path, 'cursor_test.db');
      final MediaIndexStore fileStore = MediaIndexStore(databasePath: dbPath);
      addTearDown(fileStore.close);

      await fileStore.replaceSourceSongs(
        sourceType: 'webdav',
        sourceRootId: 'webdav:/ktv',
        songs: List<SourceSongRecord>.generate(
          6,
          (int i) => _record(
            sourceSongId: 'init-$i',
            title: 'Song ${i.toString().padLeft(2, '0')}',
            artist: 'Artist ${i.toString().padLeft(2, '0')}',
            languages: <String>['lang-$i'],
          ),
        ),
      );

      // Prime page 0 cursor caches for songs and artists.
      final initSongsPage0 = await fileStore.queryAggregateSongs(
        pageIndex: 0,
        pageSize: 2,
      );
      final initArtistsPage0 = await fileStore.queryAggregateArtists(
        pageIndex: 0,
        pageSize: 2,
      );
      expect(initSongsPage0.totalCount, 6);
      expect(initArtistsPage0.totalCount, 6);

      // replaceSourceSongs must invalidate cached cursors/counts immediately.
      await fileStore.replaceSourceSongs(
        sourceType: 'webdav',
        sourceRootId: 'webdav:/ktv',
        songs: List<SourceSongRecord>.generate(
          4,
          (int i) => _record(
            sourceSongId: 'next-$i',
            title: 'New ${i.toString().padLeft(2, '0')}',
            artist: 'Singer ${i.toString().padLeft(2, '0')}',
          ),
        ),
      );
      final afterReplaceSongsPage1 = await fileStore.queryAggregateSongs(
        pageIndex: 1,
        pageSize: 2,
      );
      final afterReplaceArtistsPage1 = await fileStore.queryAggregateArtists(
        pageIndex: 1,
        pageSize: 2,
      );
      expect(afterReplaceSongsPage1.totalCount, 4);
      expect(afterReplaceSongsPage1.songs.map((song) => song.title), <String>[
        'New 02',
        'New 03',
      ]);
      expect(afterReplaceArtistsPage1.totalCount, 4);
      expect(
        afterReplaceArtistsPage1.artists.map((artist) => artist.name),
        <String>['Singer 02', 'Singer 03'],
      );

      // Prime page 0 again, then clearSourceSongs must invalidate immediately.
      await fileStore.queryAggregateSongs(pageIndex: 0, pageSize: 2);
      await fileStore.queryAggregateArtists(pageIndex: 0, pageSize: 2);
      await fileStore.clearSourceSongs(
        sourceType: 'webdav',
        sourceRootId: 'webdav:/ktv',
      );
      final afterClearSongsPage1 = await fileStore.queryAggregateSongs(
        pageIndex: 1,
        pageSize: 2,
      );
      final afterClearArtistsPage1 = await fileStore.queryAggregateArtists(
        pageIndex: 1,
        pageSize: 2,
      );
      expect(afterClearSongsPage1.totalCount, 0);
      expect(afterClearSongsPage1.songs, isEmpty);
      expect(afterClearArtistsPage1.totalCount, 0);
      expect(afterClearArtistsPage1.artists, isEmpty);

      // Query >16 distinct cursor keys to exercise bounded LRU eviction.
      await fileStore.replaceSourceSongs(
        sourceType: 'webdav',
        sourceRootId: 'webdav:/ktv',
        songs: <SourceSongRecord>[
          for (int lang = 0; lang < 20; lang++)
            for (int item = 0; item < 3; item++)
              _record(
                sourceSongId: 'lru-$lang-$item',
                title: 'LRU $lang-$item',
                artist: 'Artist $lang-$item',
                languages: <String>['L$lang'],
              ),
        ],
      );
      for (int lang = 0; lang < 20; lang++) {
        final p0 = await fileStore.queryAggregateSongs(
          pageIndex: 0,
          pageSize: 2,
          language: 'L$lang',
        );
        expect(p0.totalCount, 3);
        expect(p0.songs.length, 2);
      }
      for (int lang = 0; lang < 20; lang++) {
        final p1 = await fileStore.queryAggregateSongs(
          pageIndex: 1,
          pageSize: 2,
          language: 'L$lang',
        );
        expect(p1.totalCount, 3);
        expect(p1.songs.single.title, 'LRU $lang-2');
      }

      // Close invalidates caches so reopening/re-querying reads fresh DB state.
      final p0BeforeClose = await fileStore.queryAggregateSongs(
        pageIndex: 0,
        pageSize: 2,
        language: 'L0',
      );
      expect(p0BeforeClose.totalCount, 3);
      await fileStore.close();

      final Database rawDb = await databaseFactoryFfi.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      await rawDb.delete(
        MediaIndexStore.sourceSongItemsTable,
        where: '${MediaIndexStore.columnSourceSongId} = ?',
        whereArgs: <Object?>['lru-0-0'],
      );
      await rawDb.close();

      final p1AfterCloseAndRepair = await fileStore.queryAggregateSongs(
        pageIndex: 1,
        pageSize: 2,
        language: 'L0',
      );
      expect(p1AfterCloseAndRepair.totalCount, 2);
      expect(p1AfterCloseAndRepair.songs, isEmpty);
    },
  );

  test(
    'SQLite v4 to v5 upgrade preserves data and enables covering-index keyset query plans',
    () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'ktv_v4_upgrade_test_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });
      final String dbPath = path.join(tempDir.path, 'ktv_media_index.db');
      final String song1Id = buildAggregateSongId(
        title: '重庆森林',
        artist: 'Abc & abc',
      );
      final String song2Id = buildAggregateSongId(
        title: 'Alpha',
        artist: 'Zed',
      );

      final Database v4Db = await databaseFactoryFfi.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: 4,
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
                pinyin_initials TEXT NOT NULL DEFAULT '',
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
              CREATE TABLE aggregate_song_artists (
                aggregate_song_id TEXT NOT NULL,
                artist_name TEXT NOT NULL,
                artist_name_lower TEXT NOT NULL,
                artist_pinyin_initials TEXT NOT NULL DEFAULT '',
                PRIMARY KEY (aggregate_song_id, artist_name)
              )
            ''');
            await db.execute('''
              CREATE TABLE aggregate_song_languages (
                aggregate_song_id TEXT NOT NULL,
                language TEXT NOT NULL,
                PRIMARY KEY (aggregate_song_id, language)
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
      await v4Db.insert('app_settings', <String, Object?>{
        'setting_key': MediaIndexStore.settingSelectedDirectory,
        'setting_value': '/kept/v4/dir',
      });
      await v4Db.insert('source_song_items', <String, Object?>{
        'source_type': 'local',
        'source_song_id': 'local-1',
        'source_root_id': '/kept/v4/dir',
        'title': '重庆森林',
        'artist': 'Abc & abc',
        'languages_json': '["国语","粤语"]',
        'tags_json': '["经典"]',
        'search_index': '重庆森林 abc & abc 国语 粤语',
        'media_locator': '/kept/v4/dir/1.mp4',
        'file_fingerprint': 'fp-1',
        'file_size': 10,
        'modified_at': 20,
        'availability_status': 'ready',
        'raw_payload_json': '{}',
        'updated_at': 30,
      });
      await v4Db.insert('source_song_items', <String, Object?>{
        'source_type': 'webdav',
        'source_song_id': 'wd-2',
        'source_root_id': 'webdav:/ktv',
        'title': 'Alpha',
        'artist': 'Zed',
        'languages_json': '["英语"]',
        'tags_json': '[]',
        'search_index': 'alpha zed 英语',
        'media_locator': '/ktv/2.mp4',
        'file_fingerprint': 'fp-2',
        'file_size': 11,
        'modified_at': 21,
        'availability_status': 'ready',
        'raw_payload_json': '{}',
        'updated_at': 31,
      });
      await v4Db.insert('aggregate_song_items', <String, Object?>{
        'aggregate_song_id': song1Id,
        'canonical_title': '重庆森林',
        'canonical_artist': 'Abc & abc',
        'languages_json': '["国语","粤语"]',
        'tags_json': '["经典"]',
        'search_index': '重庆森林 abc & abc 国语 粤语',
        'pinyin_initials': 'cqsl zqsl abc',
        'primary_source_type': 'local',
        'primary_source_song_id': 'local-1',
        'updated_at': 30,
      });
      await v4Db.insert('aggregate_song_items', <String, Object?>{
        'aggregate_song_id': song2Id,
        'canonical_title': 'Alpha',
        'canonical_artist': 'Zed',
        'languages_json': '["英语"]',
        'tags_json': '[]',
        'search_index': 'alpha zed 英语',
        'pinyin_initials': 'a z',
        'primary_source_type': 'webdav',
        'primary_source_song_id': 'wd-2',
        'updated_at': 31,
      });
      await v4Db.insert('aggregate_song_links', <String, Object?>{
        'aggregate_song_id': song1Id,
        'source_type': 'local',
        'source_song_id': 'local-1',
        'source_root_id': '/kept/v4/dir',
        'match_score': 1.0,
        'is_primary': 1,
        'linked_at': 30,
      });
      await v4Db.insert('aggregate_song_links', <String, Object?>{
        'aggregate_song_id': song2Id,
        'source_type': 'webdav',
        'source_song_id': 'wd-2',
        'source_root_id': 'webdav:/ktv',
        'match_score': 1.0,
        'is_primary': 1,
        'linked_at': 31,
      });
      await v4Db.insert('aggregate_song_artists', <String, Object?>{
        'aggregate_song_id': song1Id,
        'artist_name': 'Abc',
        'artist_name_lower': 'abc',
        'artist_pinyin_initials': 'abc',
      });
      await v4Db.insert('aggregate_song_artists', <String, Object?>{
        'aggregate_song_id': song1Id,
        'artist_name': 'abc',
        'artist_name_lower': 'abc',
        'artist_pinyin_initials': 'abc',
      });
      await v4Db.insert('aggregate_song_artists', <String, Object?>{
        'aggregate_song_id': song2Id,
        'artist_name': 'Zed',
        'artist_name_lower': 'zed',
        'artist_pinyin_initials': 'zed',
      });
      await v4Db.insert('aggregate_song_languages', <String, Object?>{
        'aggregate_song_id': song1Id,
        'language': '粤语',
      });
      await v4Db.insert('aggregate_song_languages', <String, Object?>{
        'aggregate_song_id': song2Id,
        'language': '英语',
      });
      await v4Db.close();

      final MediaIndexStore upgradedStore = MediaIndexStore(
        databasePath: dbPath,
      );
      addTearDown(upgradedStore.close);

      expect(await upgradedStore.loadSelectedDirectory(), '/kept/v4/dir');
      final Database db = await upgradedStore.database;
      expect(await db.getVersion(), 5);

      final List<Map<String, Object?>> journalRows = await db.rawQuery(
        'PRAGMA journal_mode',
      );
      expect(journalRows.single.values.first?.toString().toLowerCase(), 'wal');

      final songsPage = await upgradedStore.queryAggregateSongs(
        pageIndex: 0,
        pageSize: 10,
        activeLocalRootId: '/kept/v4/dir',
      );
      expect(songsPage.totalCount, 2);
      expect(songsPage.songs.map((song) => song.title), <String>[
        'Alpha',
        '重庆森林',
      ]);

      final exactArtistSongPage = await upgradedStore.queryAggregateSongs(
        pageIndex: 0,
        pageSize: 10,
        activeLocalRootId: '/kept/v4/dir',
        artist: 'Abc',
      );
      expect(exactArtistSongPage.songs.single.title, '重庆森林');

      final pinyinPage = await upgradedStore.queryAggregateSongs(
        pageIndex: 0,
        pageSize: 10,
        activeLocalRootId: '/kept/v4/dir',
        language: '粤语',
        searchQuery: 'zqsl',
      );
      expect(pinyinPage.songs.single.title, '重庆森林');

      final artistPage = await upgradedStore.queryAggregateArtists(
        pageIndex: 0,
        pageSize: 10,
        activeLocalRootId: '/kept/v4/dir',
      );
      expect(artistPage.totalCount, 3);
      expect(artistPage.artists.map((artist) => artist.name), <String>[
        'Abc',
        'abc',
        'Zed',
      ]);

      // Verify EXPLAIN QUERY PLAN uses covering/order indexes with zero temp B-trees.
      Future<List<String>> explain(String sql, List<Object?> args) async {
        final List<Map<String, Object?>> rows = await db.rawQuery(
          'EXPLAIN QUERY PLAN $sql',
          args,
        );
        return rows
            .map((Map<String, Object?> row) => row['detail']?.toString() ?? '')
            .toList(growable: false);
      }

      final List<String> localSongsKeysetPlan = await explain(
        '''
        SELECT
          a.aggregate_song_id,
          a.canonical_title,
          a.canonical_artist
        FROM aggregate_song_items a
        WHERE EXISTS (
          SELECT 1
          FROM aggregate_song_links l
          INNER JOIN source_song_items s
            ON s.source_type = l.source_type
           AND s.source_song_id = l.source_song_id
          WHERE l.aggregate_song_id = a.aggregate_song_id
            AND (l.source_type = ? AND l.source_root_id = ?)
            AND s.availability_status = 'ready'
        )
          AND a.canonical_title >= ?
          AND (
            a.canonical_title > ?
            OR (
              a.canonical_title = ?
              AND a.canonical_artist > ?
            )
            OR (
              a.canonical_title = ?
              AND a.canonical_artist = ?
              AND a.aggregate_song_id > ?
            )
          )
        ORDER BY a.canonical_title ASC,
                 a.canonical_artist ASC,
                 a.aggregate_song_id ASC
        LIMIT ?
        ''',
        <Object?>[
          'local',
          '/kept/v4/dir',
          'Alpha',
          'Alpha',
          'Alpha',
          'Zed',
          'Alpha',
          'Zed',
          song2Id,
          120,
        ],
      );
      final List<String> aggregatedSongsKeysetPlan = await explain(
        '''
        SELECT
          a.aggregate_song_id,
          a.canonical_title,
          a.canonical_artist
        FROM aggregate_song_items a
        WHERE EXISTS (
          SELECT 1
          FROM aggregate_song_links l
          INNER JOIN source_song_items s
            ON s.source_type = l.source_type
           AND s.source_song_id = l.source_song_id
          WHERE l.aggregate_song_id = a.aggregate_song_id
            AND ((l.source_type = ? AND l.source_root_id = ?) OR l.source_type != ?)
            AND s.availability_status = 'ready'
        )
          AND a.canonical_title >= ?
          AND (
            a.canonical_title > ?
            OR (
              a.canonical_title = ?
              AND a.canonical_artist > ?
            )
            OR (
              a.canonical_title = ?
              AND a.canonical_artist = ?
              AND a.aggregate_song_id > ?
            )
          )
        ORDER BY a.canonical_title ASC,
                 a.canonical_artist ASC,
                 a.aggregate_song_id ASC
        LIMIT ?
        ''',
        <Object?>[
          'local',
          '/kept/v4/dir',
          'local',
          'Alpha',
          'Alpha',
          'Alpha',
          'Zed',
          'Alpha',
          'Zed',
          song2Id,
          120,
        ],
      );
      final List<String> artistsKeysetPlan = await explain(
        '''
        SELECT
          aa.artist_name,
          aa.artist_name_lower,
          COUNT(DISTINCT aa.aggregate_song_id) AS song_count
        FROM aggregate_song_artists aa
        WHERE EXISTS (
          SELECT 1
          FROM aggregate_song_links l
          INNER JOIN source_song_items s
            ON s.source_type = l.source_type
           AND s.source_song_id = l.source_song_id
          WHERE l.aggregate_song_id = aa.aggregate_song_id
            AND (l.source_type = ? AND l.source_root_id = ?)
            AND s.availability_status = 'ready'
        )
          AND aa.artist_name >= ?
          AND (
            aa.artist_name > ?
            OR aa.artist_name COLLATE BINARY > ?
          )
        GROUP BY aa.artist_name, aa.artist_name COLLATE BINARY
        ORDER BY aa.artist_name ASC,
                 aa.artist_name COLLATE BINARY ASC
        LIMIT ?
        ''',
        <Object?>['local', '/kept/v4/dir', 'Abc', 'Abc', 'Abc', 120],
      );

      for (final List<String> songPlan in <List<String>>[
        localSongsKeysetPlan,
        aggregatedSongsKeysetPlan,
      ]) {
        final String joined = songPlan.join(' | ');
        expect(
          joined,
          contains('USING COVERING INDEX idx_aggregate_song_order'),
        );
        expect(joined, isNot(contains('SCAN a')));
        expect(joined, isNot(contains('USE TEMP B-TREE FOR ORDER BY')));
        expect(joined, contains('idx_aggregate_links_agg_source_root'));
      }
      final String joinedArtistPlan = artistsKeysetPlan.join(' | ');
      expect(joinedArtistPlan, contains('idx_aggregate_song_artists_order'));
      expect(joinedArtistPlan, isNot(contains('USE TEMP B-TREE FOR ORDER BY')));
      expect(joinedArtistPlan, isNot(contains('USE TEMP B-TREE FOR GROUP BY')));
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
