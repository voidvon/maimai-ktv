import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../../core/persistence/sqflite_factory.dart';
import '../../../core/models/artist.dart';
import '../../../core/models/artist_page.dart';
import '../../../core/models/song.dart';
import '../../../core/models/song_identity.dart';
import '../../../core/models/song_page.dart';
import '../../../core/search/song_search_matcher.dart';
import 'media_library_data_source.dart';

class CachedLocalSongFingerprint {
  const CachedLocalSongFingerprint({
    required this.fileSize,
    required this.modifiedAtMillis,
    required this.sourceFingerprint,
  });

  final int fileSize;
  final int modifiedAtMillis;
  final String sourceFingerprint;

  bool matches({required int nextFileSize, required int nextModifiedAtMillis}) {
    return fileSize == nextFileSize && modifiedAtMillis == nextModifiedAtMillis;
  }
}

class SourceSongRecord {
  const SourceSongRecord({
    required this.sourceType,
    required this.sourceSongId,
    required this.sourceRootId,
    required this.title,
    required this.artist,
    required this.languages,
    required this.tags,
    required this.searchIndex,
    required this.mediaLocator,
    required this.fileFingerprint,
    required this.fileSize,
    required this.modifiedAtMillis,
    this.availabilityStatus = 'ready',
    this.rawPayloadJson = '{}',
  });

  final String sourceType;
  final String sourceSongId;
  final String sourceRootId;
  final String title;
  final String artist;
  final List<String> languages;
  final List<String> tags;
  final String searchIndex;
  final String mediaLocator;
  final String fileFingerprint;
  final int fileSize;
  final int modifiedAtMillis;
  final String availabilityStatus;
  final String rawPayloadJson;
}

class MediaIndexStore {
  MediaIndexStore({String? databasePath}) : _databasePath = databasePath;

  final String? _databasePath;

  static const String _databaseName = 'ktv_media_index.db';
  static const int _databaseVersion = 5;
  static const int _sqlBatchSize = 400;
  static const int _maxPageCursorCacheEntries = 16;

  static const String sourceSongItemsTable = 'source_song_items';
  static const String aggregateSongItemsTable = 'aggregate_song_items';
  static const String aggregateSongLinksTable = 'aggregate_song_links';
  static const String aggregateSongArtistsTable = 'aggregate_song_artists';
  static const String aggregateSongLanguagesTable = 'aggregate_song_languages';
  static const String sourceSyncStatesTable = 'source_sync_states';
  static const String appSettingsTable = 'app_settings';

  static const String columnSourceType = 'source_type';
  static const String columnSourceSongId = 'source_song_id';
  static const String columnSourceRootId = 'source_root_id';
  static const String columnTitle = 'title';
  static const String columnArtist = 'artist';
  static const String columnLanguagesJson = 'languages_json';
  static const String columnTagsJson = 'tags_json';
  static const String columnSearchIndex = 'search_index';
  static const String columnMediaLocator = 'media_locator';
  static const String columnFileFingerprint = 'file_fingerprint';
  static const String columnFileSize = 'file_size';
  static const String columnModifiedAt = 'modified_at';
  static const String columnAvailabilityStatus = 'availability_status';
  static const String columnRawPayloadJson = 'raw_payload_json';
  static const String columnUpdatedAt = 'updated_at';

  static const String columnAggregateSongId = 'aggregate_song_id';
  static const String columnCanonicalTitle = 'canonical_title';
  static const String columnCanonicalArtist = 'canonical_artist';
  static const String columnPinyinInitials = 'pinyin_initials';
  static const String columnPrimarySourceType = 'primary_source_type';
  static const String columnPrimarySourceSongId = 'primary_source_song_id';
  static const String columnMatchScore = 'match_score';
  static const String columnIsPrimary = 'is_primary';
  static const String columnLinkedAt = 'linked_at';

  static const String columnArtistName = 'artist_name';
  static const String columnArtistNameLower = 'artist_name_lower';
  static const String columnArtistPinyinInitials = 'artist_pinyin_initials';
  static const String columnLanguage = 'language';

  static const String columnSyncToken = 'sync_token';
  static const String columnLastSyncedAt = 'last_synced_at';
  static const String columnSyncStatus = 'sync_status';
  static const String columnLastError = 'last_error';
  static const String columnSettingKey = 'setting_key';
  static const String columnSettingValue = 'setting_value';

  static const String settingSelectedDirectory = 'selected_directory';

  Future<Database>? _database;
  Future<void>? _pendingAggregateIndexCheck;
  bool _aggregateIndexVerified = false;
  int _aggregateIndexGeneration = 0;
  final Map<_SongPageCursorKey, _SongPageCursor> _songPageCursors =
      <_SongPageCursorKey, _SongPageCursor>{};
  final Map<_ArtistPageCursorKey, _ArtistPageCursor> _artistPageCursors =
      <_ArtistPageCursorKey, _ArtistPageCursor>{};

  Future<Database> get database => _database ??= _openDatabase();

  Future<void> close() async {
    final Future<Database>? databaseFuture = _database;
    _database = null;
    _pendingAggregateIndexCheck = null;
    _invalidateAggregateIndex();
    if (databaseFuture == null) {
      return;
    }
    final Database openedDatabase = await databaseFuture;
    await openedDatabase.close();
  }

  Future<Map<String, CachedLocalSongFingerprint>> loadLocalFingerprintCache({
    required String sourceRootId,
  }) async {
    final Database db = await database;
    final List<Map<String, Object?>> rows = await db.query(
      sourceSongItemsTable,
      columns: <String>[
        columnMediaLocator,
        columnFileSize,
        columnModifiedAt,
        columnFileFingerprint,
      ],
      where: '$columnSourceType = ? AND $columnSourceRootId = ?',
      whereArgs: <Object?>['local', sourceRootId],
    );
    return <String, CachedLocalSongFingerprint>{
      for (final Map<String, Object?> row in rows)
        row[columnMediaLocator]?.toString() ?? '': CachedLocalSongFingerprint(
          fileSize: _readInt(row[columnFileSize]),
          modifiedAtMillis: _readInt(row[columnModifiedAt]),
          sourceFingerprint: row[columnFileFingerprint]?.toString() ?? '',
        ),
    }..removeWhere(
      (String key, CachedLocalSongFingerprint value) => key.isEmpty,
    );
  }

  Future<int> replaceLocalSongs({
    required String sourceRootId,
    required List<LibrarySong> songs,
  }) async {
    return replaceSourceSongs(
      sourceType: 'local',
      sourceRootId: sourceRootId,
      songs: songs
          .map(
            (LibrarySong song) => SourceSongRecord(
              sourceType: 'local',
              sourceSongId: song.sourceSongId,
              sourceRootId: sourceRootId,
              title: song.title,
              artist: song.artist,
              languages: song.languages,
              tags: song.tags,
              searchIndex: song.searchIndex,
              mediaLocator: song.mediaPath,
              fileFingerprint: song.sourceFingerprint,
              fileSize: song.fileSize,
              modifiedAtMillis: song.modifiedAtMillis,
            ),
          )
          .toList(growable: false),
    );
  }

  Future<int> replaceSourceSongs({
    required String sourceType,
    required String sourceRootId,
    required List<SourceSongRecord> songs,
  }) async {
    final Database db = await database;
    _invalidateAggregateIndex();
    final int now = DateTime.now().millisecondsSinceEpoch;
    try {
      return await db.transaction((Transaction txn) async {
        final List<Map<String, Object?>> oldAggregateRows = await txn.query(
          aggregateSongLinksTable,
          columns: <String>[columnAggregateSongId],
          where: '$columnSourceType = ? AND $columnSourceRootId = ?',
          whereArgs: <Object?>[sourceType, sourceRootId],
        );
        final Set<String> affectedAggregateIds = oldAggregateRows
            .map(
              (Map<String, Object?> row) =>
                  row[columnAggregateSongId]?.toString() ?? '',
            )
            .where((String value) => value.isNotEmpty)
            .toSet();

        await txn.delete(
          aggregateSongLinksTable,
          where: '$columnSourceType = ? AND $columnSourceRootId = ?',
          whereArgs: <Object?>[sourceType, sourceRootId],
        );
        await txn.delete(
          sourceSongItemsTable,
          where: '$columnSourceType = ? AND $columnSourceRootId = ?',
          whereArgs: <Object?>[sourceType, sourceRootId],
        );

        final Batch insertBatch = txn.batch();
        for (final SourceSongRecord song in songs) {
          final String aggregateSongId = buildAggregateSongId(
            title: song.title,
            artist: song.artist,
          );
          affectedAggregateIds.add(aggregateSongId);
          insertBatch.insert(sourceSongItemsTable, <String, Object?>{
            columnSourceType: song.sourceType,
            columnSourceSongId: song.sourceSongId,
            columnSourceRootId: song.sourceRootId,
            columnTitle: song.title,
            columnArtist: song.artist,
            columnLanguagesJson: _encodeList(song.languages),
            columnTagsJson: _encodeList(song.tags),
            columnSearchIndex: song.searchIndex,
            columnMediaLocator: song.mediaLocator,
            columnFileFingerprint: song.fileFingerprint,
            columnFileSize: song.fileSize,
            columnModifiedAt: song.modifiedAtMillis,
            columnAvailabilityStatus: song.availabilityStatus,
            columnRawPayloadJson: song.rawPayloadJson,
            columnUpdatedAt: now,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
          insertBatch.insert(aggregateSongLinksTable, <String, Object?>{
            columnAggregateSongId: aggregateSongId,
            columnSourceType: song.sourceType,
            columnSourceSongId: song.sourceSongId,
            columnSourceRootId: song.sourceRootId,
            columnMatchScore: 1.0,
            columnIsPrimary: 0,
            columnLinkedAt: now,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        await insertBatch.commit(noResult: true);

        await _refreshAggregateEntries(txn, affectedAggregateIds);

        await txn.insert(sourceSyncStatesTable, <String, Object?>{
          columnSourceType: sourceType,
          columnSourceRootId: sourceRootId,
          columnSyncToken: null,
          columnLastSyncedAt: now,
          columnSyncStatus: 'ready',
          columnLastError: null,
        }, conflictAlgorithm: ConflictAlgorithm.replace);

        return songs.length;
      });
    } finally {
      _aggregateIndexGeneration += 1;
      _clearPageCursorCaches();
    }
  }

  Future<void> clearSourceSongs({
    required String sourceType,
    String? sourceRootId,
  }) async {
    final Database db = await database;
    _invalidateAggregateIndex();
    try {
      await db.transaction((Transaction txn) async {
        final String whereClause = sourceRootId == null
            ? '$columnSourceType = ?'
            : '$columnSourceType = ? AND $columnSourceRootId = ?';
        final List<Object?> whereArgs = sourceRootId == null
            ? <Object?>[sourceType]
            : <Object?>[sourceType, sourceRootId];

        final List<Map<String, Object?>> oldAggregateRows = await txn.query(
          aggregateSongLinksTable,
          columns: <String>[columnAggregateSongId],
          where: whereClause,
          whereArgs: whereArgs,
        );
        final Set<String> affectedAggregateIds = oldAggregateRows
            .map(
              (Map<String, Object?> row) =>
                  row[columnAggregateSongId]?.toString() ?? '',
            )
            .where((String value) => value.isNotEmpty)
            .toSet();

        await txn.delete(
          aggregateSongLinksTable,
          where: whereClause,
          whereArgs: whereArgs,
        );
        await txn.delete(
          sourceSongItemsTable,
          where: whereClause,
          whereArgs: whereArgs,
        );
        await txn.delete(
          sourceSyncStatesTable,
          where: whereClause,
          whereArgs: whereArgs,
        );

        await _refreshAggregateEntries(txn, affectedAggregateIds);
      });
    } finally {
      _aggregateIndexGeneration += 1;
      _clearPageCursorCaches();
    }
  }

  Future<void> upsertSourceSyncState({
    required String sourceType,
    required String sourceRootId,
    String? syncToken,
    int? lastSyncedAt,
    String syncStatus = 'configured',
    String? lastError,
  }) async {
    final Database db = await database;
    await db.insert(sourceSyncStatesTable, <String, Object?>{
      columnSourceType: sourceType,
      columnSourceRootId: sourceRootId,
      columnSyncToken: syncToken,
      columnLastSyncedAt: lastSyncedAt,
      columnSyncStatus: syncStatus,
      columnLastError: lastError,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<bool> hasConfiguredAggregateSources({
    String? activeLocalRootId,
  }) async {
    final Database db = await database;
    final String normalizedLocalRootId = activeLocalRootId?.trim() ?? '';
    final List<Map<String, Object?>> rows = await db.rawQuery(
      '''
      SELECT 1
      FROM $sourceSyncStatesTable
      WHERE (
          $columnSourceType != ?
          OR ($columnSourceType = ? AND $columnSourceRootId = ?)
        )
        AND $columnSyncStatus != ?
      LIMIT 1
      ''',
      <Object?>['local', 'local', normalizedLocalRootId, 'deleted'],
    );
    return rows.isNotEmpty;
  }

  Future<void> saveSelectedDirectory(String path) async {
    final String normalizedPath = path.trim();
    if (normalizedPath.isEmpty) {
      await clearSelectedDirectory();
      return;
    }

    final Database db = await database;
    await db.insert(appSettingsTable, <String, Object?>{
      columnSettingKey: settingSelectedDirectory,
      columnSettingValue: normalizedPath,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<String?> loadSelectedDirectory() async {
    final Database db = await database;
    final List<Map<String, Object?>> rows = await db.query(
      appSettingsTable,
      columns: <String>[columnSettingValue],
      where: '$columnSettingKey = ?',
      whereArgs: <Object?>[settingSelectedDirectory],
      limit: 1,
    );
    if (rows.isEmpty) {
      return null;
    }

    final String normalizedPath =
        (rows.first[columnSettingValue]?.toString() ?? '').trim();
    if (normalizedPath.isEmpty) {
      return null;
    }
    return normalizedPath;
  }

  Future<void> clearSelectedDirectory() async {
    final Database db = await database;
    await db.delete(
      appSettingsTable,
      where: '$columnSettingKey = ?',
      whereArgs: <Object?>[settingSelectedDirectory],
    );
  }

  Future<bool> hasLocalSongs({required String sourceRootId}) async {
    if (sourceRootId.trim().isEmpty) {
      return false;
    }
    final Database db = await database;
    final List<Map<String, Object?>> rows = await db.query(
      sourceSongItemsTable,
      columns: const <String>[columnSourceSongId],
      where:
          "$columnSourceType = ? AND $columnSourceRootId = ? AND $columnAvailabilityStatus = 'ready'",
      whereArgs: <Object?>['local', sourceRootId],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<List<Song>> loadLocalSongs({required String sourceRootId}) async {
    final Database db = await database;
    final List<Map<String, Object?>> rows = await db.rawQuery(
      '''
      SELECT
        l.$columnAggregateSongId,
        s.$columnSourceType,
        s.$columnSourceSongId,
        s.$columnTitle,
        s.$columnArtist,
        s.$columnLanguagesJson,
        s.$columnTagsJson,
        s.$columnSearchIndex,
        s.$columnMediaLocator
      FROM $sourceSongItemsTable s
      INNER JOIN $aggregateSongLinksTable l
        ON l.$columnSourceType = s.$columnSourceType
       AND l.$columnSourceSongId = s.$columnSourceSongId
      WHERE s.$columnSourceType = ?
        AND s.$columnSourceRootId = ?
        AND s.$columnAvailabilityStatus = 'ready'
      ORDER BY s.$columnTitle COLLATE NOCASE ASC,
               s.$columnArtist COLLATE NOCASE ASC
      ''',
      <Object?>['local', sourceRootId],
    );
    return rows.map(_mapSourceRowToSong).toList(growable: false);
  }

  Future<List<Song>> loadAggregateSongs({String? activeLocalRootId}) async {
    await _ensureAggregateIndexHealthy();
    final Database db = await database;
    final ({String clause, List<Object?> args}) availability =
        _buildAvailability(activeLocalRootId: activeLocalRootId);
    final List<Map<String, Object?>> rows = await db.rawQuery('''
      SELECT
        a.$columnAggregateSongId,
        a.$columnCanonicalTitle,
        a.$columnCanonicalArtist,
        a.$columnLanguagesJson,
        a.$columnTagsJson,
        a.$columnSearchIndex,
        s.$columnSourceType,
        s.$columnSourceSongId,
        s.$columnMediaLocator,
        s.$columnUpdatedAt
      FROM $aggregateSongItemsTable a
      INNER JOIN $aggregateSongLinksTable l
        ON l.$columnAggregateSongId = a.$columnAggregateSongId
      INNER JOIN $sourceSongItemsTable s
        ON s.$columnSourceType = l.$columnSourceType
       AND s.$columnSourceSongId = l.$columnSourceSongId
      WHERE ${availability.clause}
        AND s.$columnAvailabilityStatus = 'ready'
      ORDER BY a.$columnCanonicalTitle COLLATE NOCASE ASC,
               ${_sourcePriorityCase('s.$columnSourceType')} ASC,
               l.$columnMatchScore DESC,
               s.$columnUpdatedAt DESC
      ''', availability.args);

    final List<Song> songs = <Song>[];
    final Set<String> seenAggregateIds = <String>{};
    for (final Map<String, Object?> row in rows) {
      final String aggregateSongId =
          row[columnAggregateSongId]?.toString() ?? '';
      if (aggregateSongId.isEmpty || !seenAggregateIds.add(aggregateSongId)) {
        continue;
      }
      songs.add(_mapAggregateRowToSong(row));
    }
    return songs;
  }

  Future<List<Song>> loadAggregateSongsByIds({
    required List<String> aggregateSongIds,
    String? activeLocalRootId,
  }) async {
    if (aggregateSongIds.isEmpty) {
      return const <Song>[];
    }
    await _ensureAggregateIndexHealthy();
    final List<Song> songs = await _loadResolvedAggregateSongs(
      aggregateSongIds: aggregateSongIds,
      activeLocalRootId: activeLocalRootId,
    );
    final Map<String, Song> songsByAggregateId = <String, Song>{
      for (final Song song in songs) song.songId: song,
    };
    return aggregateSongIds
        .map((String songId) => songsByAggregateId[songId])
        .whereType<Song>()
        .toList(growable: false);
  }

  Future<SongPage> queryAggregateSongs({
    required int pageIndex,
    required int pageSize,
    String? activeLocalRootId,
    bool localOnly = false,
    String language = '',
    String artist = '',
    String searchQuery = '',
  }) async {
    final int normalizedPageIndex = pageIndex < 0 ? 0 : pageIndex;
    final int normalizedPageSize = pageSize <= 0 ? 1 : pageSize;
    if (localOnly &&
        (activeLocalRootId == null || activeLocalRootId.trim().isEmpty)) {
      return SongPage(
        songs: const <Song>[],
        totalCount: 0,
        pageIndex: normalizedPageIndex,
        pageSize: normalizedPageSize,
      );
    }
    await _ensureAggregateIndexHealthy();
    final Database db = await database;
    final String normalizedQuery = searchQuery.trim().toLowerCase();
    if (normalizedQuery.isNotEmpty) {
      return _queryAggregateSongsWithLiveSearch(
        db: db,
        pageIndex: normalizedPageIndex,
        pageSize: normalizedPageSize,
        activeLocalRootId: activeLocalRootId,
        localOnly: localOnly,
        language: language,
        artist: artist,
        searchQuery: normalizedQuery,
      );
    }
    final _SqlClause whereClause = _buildAggregateSongWhereClause(
      activeLocalRootId: activeLocalRootId,
      localOnly: localOnly,
      language: language,
      artist: artist,
      searchQuery: searchQuery,
      aggregateAlias: 'a',
    );
    final int queryGeneration = _aggregateIndexGeneration;
    final _SongPageCursorKey cursorKey = _SongPageCursorKey(
      activeLocalRootId: _normalizeCursorLocalRootId(
        activeLocalRootId: activeLocalRootId,
        localOnly: localOnly,
      ),
      localOnly: localOnly,
      language: language.trim(),
      artist: artist.trim(),
      pageSize: normalizedPageSize,
    );
    final _SongPageCursor? cachedCursor = _getLruEntry(
      _songPageCursors,
      cursorKey,
    );
    final bool useKeyset =
        normalizedPageIndex > 0 &&
        cachedCursor != null &&
        cachedCursor.pageIndex == normalizedPageIndex - 1 &&
        cachedCursor.totalCount > 0;

    final int totalCount;
    if (useKeyset) {
      totalCount = cachedCursor.totalCount;
    } else {
      totalCount = _firstIntValue(
        await db.rawQuery('''
          SELECT COUNT(*)
          FROM $aggregateSongItemsTable a
          WHERE ${whereClause.sql}
          ''', whereClause.args),
      );
      if (totalCount == 0) {
        if (_aggregateIndexGeneration == queryGeneration) {
          _songPageCursors.remove(cursorKey);
        }
        return SongPage(
          songs: const <Song>[],
          totalCount: 0,
          pageIndex: normalizedPageIndex,
          pageSize: normalizedPageSize,
        );
      }
    }

    final List<Map<String, Object?>> pageRows;
    if (useKeyset) {
      pageRows = await db.rawQuery(
        '''
        SELECT
          a.$columnAggregateSongId,
          a.$columnCanonicalTitle,
          a.$columnCanonicalArtist
        FROM $aggregateSongItemsTable a
        WHERE ${whereClause.sql}
          AND a.$columnCanonicalTitle >= ?
          AND (
            a.$columnCanonicalTitle > ?
            OR (
              a.$columnCanonicalTitle = ?
              AND a.$columnCanonicalArtist > ?
            )
            OR (
              a.$columnCanonicalTitle = ?
              AND a.$columnCanonicalArtist = ?
              AND a.$columnAggregateSongId > ?
            )
          )
        ORDER BY a.$columnCanonicalTitle ASC,
                 a.$columnCanonicalArtist ASC,
                 a.$columnAggregateSongId ASC
        LIMIT ?
        ''',
        <Object?>[
          ...whereClause.args,
          cachedCursor.lastTitle,
          cachedCursor.lastTitle,
          cachedCursor.lastTitle,
          cachedCursor.lastArtist,
          cachedCursor.lastTitle,
          cachedCursor.lastArtist,
          cachedCursor.lastAggregateSongId,
          normalizedPageSize,
        ],
      );
    } else if (normalizedPageIndex == 0) {
      pageRows = await db.rawQuery(
        '''
        SELECT
          a.$columnAggregateSongId,
          a.$columnCanonicalTitle,
          a.$columnCanonicalArtist
        FROM $aggregateSongItemsTable a
        WHERE ${whereClause.sql}
        ORDER BY a.$columnCanonicalTitle ASC,
                 a.$columnCanonicalArtist ASC,
                 a.$columnAggregateSongId ASC
        LIMIT ?
        ''',
        <Object?>[...whereClause.args, normalizedPageSize],
      );
    } else {
      pageRows = await db.rawQuery(
        '''
        SELECT
          a.$columnAggregateSongId,
          a.$columnCanonicalTitle,
          a.$columnCanonicalArtist
        FROM $aggregateSongItemsTable a
        WHERE ${whereClause.sql}
        ORDER BY a.$columnCanonicalTitle ASC,
                 a.$columnCanonicalArtist ASC,
                 a.$columnAggregateSongId ASC
        LIMIT ? OFFSET ?
        ''',
        <Object?>[
          ...whereClause.args,
          normalizedPageSize,
          normalizedPageIndex * normalizedPageSize,
        ],
      );
    }

    if (pageRows.isEmpty) {
      return SongPage(
        songs: const <Song>[],
        totalCount: totalCount,
        pageIndex: normalizedPageIndex,
        pageSize: normalizedPageSize,
      );
    }

    if (_aggregateIndexGeneration == queryGeneration) {
      final Map<String, Object?> lastRow = pageRows.last;
      final Object? lastTitle = lastRow[columnCanonicalTitle];
      final Object? lastArtist = lastRow[columnCanonicalArtist];
      final Object? lastAggregateSongId = lastRow[columnAggregateSongId];
      if (lastTitle is String &&
          lastArtist is String &&
          lastAggregateSongId is String) {
        _putLruEntry(
          _songPageCursors,
          cursorKey,
          _SongPageCursor(
            totalCount: totalCount,
            pageIndex: normalizedPageIndex,
            lastTitle: lastTitle,
            lastArtist: lastArtist,
            lastAggregateSongId: lastAggregateSongId,
          ),
        );
      }
    }

    final List<String> aggregateSongIds = pageRows
        .map((Map<String, Object?> row) => row[columnAggregateSongId])
        .whereType<String>()
        .toList(growable: false);
    final List<Song> songs = await _loadResolvedAggregateSongs(
      aggregateSongIds: aggregateSongIds,
      activeLocalRootId: activeLocalRootId,
      localOnly: localOnly,
    );
    final Map<String, Song> songsById = <String, Song>{
      for (final Song song in songs) song.songId: song,
    };
    return SongPage(
      songs: aggregateSongIds
          .map((String songId) => songsById[songId])
          .whereType<Song>()
          .toList(growable: false),
      totalCount: totalCount,
      pageIndex: normalizedPageIndex,
      pageSize: normalizedPageSize,
    );
  }

  Future<SongPage> _queryAggregateSongsWithLiveSearch({
    required Database db,
    required int pageIndex,
    required int pageSize,
    required String? activeLocalRootId,
    bool localOnly = false,
    required String language,
    required String artist,
    required String searchQuery,
  }) async {
    final _SqlClause baseWhereClause = _buildAggregateSongWhereClause(
      activeLocalRootId: activeLocalRootId,
      localOnly: localOnly,
      language: language,
      artist: artist,
      searchQuery: '',
      aggregateAlias: 'a',
    );
    final bool isInitialQuery = isPinyinInitialsQuery(searchQuery);
    final String escapedLikeArg = '%${_escapeLikePattern(searchQuery)}%';

    if (!isInitialQuery) {
      final String whereSql =
          "${baseWhereClause.sql} AND a.$columnSearchIndex LIKE ? ESCAPE '\\'";
      final List<Object?> whereArgs = <Object?>[
        ...baseWhereClause.args,
        escapedLikeArg,
      ];
      final int totalCount = _firstIntValue(
        await db.rawQuery('''
          SELECT COUNT(*)
          FROM $aggregateSongItemsTable a
          WHERE $whereSql
          ''', whereArgs),
      );
      if (totalCount == 0) {
        return SongPage(
          songs: const <Song>[],
          totalCount: 0,
          pageIndex: pageIndex,
          pageSize: pageSize,
        );
      }
      final List<Map<String, Object?>> pageRows = await db.rawQuery(
        '''
        SELECT a.$columnAggregateSongId
        FROM $aggregateSongItemsTable a
        WHERE $whereSql
        ORDER BY a.$columnCanonicalTitle COLLATE NOCASE ASC,
                 a.$columnCanonicalArtist COLLATE NOCASE ASC,
                 a.$columnAggregateSongId ASC
        LIMIT ? OFFSET ?
        ''',
        <Object?>[...whereArgs, pageSize, pageIndex * pageSize],
      );
      final List<String> pageIds = pageRows
          .map((Map<String, Object?> row) => row[columnAggregateSongId])
          .whereType<String>()
          .toList(growable: false);
      final List<Song> songs = await _loadResolvedAggregateSongs(
        aggregateSongIds: pageIds,
        activeLocalRootId: activeLocalRootId,
        localOnly: localOnly,
      );
      final Map<String, Song> songsById = <String, Song>{
        for (final Song song in songs) song.songId: song,
      };
      return SongPage(
        songs: pageIds
            .map((String songId) => songsById[songId])
            .whereType<Song>()
            .toList(growable: false),
        totalCount: totalCount,
        pageIndex: pageIndex,
        pageSize: pageSize,
      );
    }

    final List<Map<String, Object?>> candidateRows = await db.rawQuery(
      '''
      SELECT
        a.$columnAggregateSongId,
        a.$columnCanonicalTitle,
        a.$columnCanonicalArtist,
        a.$columnSearchIndex,
        a.$columnPinyinInitials
      FROM $aggregateSongItemsTable a
      WHERE ${baseWhereClause.sql}
        AND (
          a.$columnSearchIndex LIKE ? ESCAPE '\\'
          OR INSTR(a.$columnPinyinInitials, ?) > 0
          OR INSTR(a.$columnPinyinInitials, ?) > 0
        )
      ORDER BY a.$columnCanonicalTitle COLLATE NOCASE ASC,
               a.$columnCanonicalArtist COLLATE NOCASE ASC,
               a.$columnAggregateSongId ASC
      ''',
      <Object?>[
        ...baseWhereClause.args,
        escapedLikeArg,
        searchQuery,
        pinyinInitialsOverflowMarker,
      ],
    );
    final List<String> matchedIds = <String>[];
    for (final Map<String, Object?> row in candidateRows) {
      final String aggregateSongId =
          row[columnAggregateSongId]?.toString() ?? '';
      if (aggregateSongId.isEmpty) {
        continue;
      }
      final String searchIndex =
          row[columnSearchIndex]?.toString().toLowerCase() ?? '';
      final String pinyinInitials = row[columnPinyinInitials]?.toString() ?? '';
      final bool matched;
      if (searchIndex.contains(searchQuery)) {
        matched = true;
      } else if (pinyinInitials.contains(pinyinInitialsOverflowMarker)) {
        final String title = row[columnCanonicalTitle]?.toString() ?? '';
        final String rowArtist = row[columnCanonicalArtist]?.toString() ?? '';
        matched =
            matchesPinyinInitials(title, searchQuery) ||
            matchesPinyinInitials(rowArtist, searchQuery);
      } else {
        matched = pinyinInitials.contains(searchQuery);
      }
      if (matched) {
        matchedIds.add(aggregateSongId);
      }
    }
    final int start = pageIndex * pageSize;
    if (start >= matchedIds.length) {
      return SongPage(
        songs: const <Song>[],
        totalCount: matchedIds.length,
        pageIndex: pageIndex,
        pageSize: pageSize,
      );
    }
    final int end = (start + pageSize).clamp(0, matchedIds.length);
    final List<String> pageIds = matchedIds.sublist(start, end);
    final List<Song> pageSongs = await _loadResolvedAggregateSongs(
      aggregateSongIds: pageIds,
      activeLocalRootId: activeLocalRootId,
      localOnly: localOnly,
    );
    final Map<String, Song> songsById = <String, Song>{
      for (final Song song in pageSongs) song.songId: song,
    };
    return SongPage(
      songs: pageIds
          .map((String songId) => songsById[songId])
          .whereType<Song>()
          .toList(growable: false),
      totalCount: matchedIds.length,
      pageIndex: pageIndex,
      pageSize: pageSize,
    );
  }

  Future<ArtistPage> queryAggregateArtists({
    required int pageIndex,
    required int pageSize,
    String? activeLocalRootId,
    bool localOnly = false,
    String language = '',
    String searchQuery = '',
  }) async {
    final int normalizedPageIndex = pageIndex < 0 ? 0 : pageIndex;
    final int normalizedPageSize = pageSize <= 0 ? 1 : pageSize;
    if (localOnly &&
        (activeLocalRootId == null || activeLocalRootId.trim().isEmpty)) {
      return ArtistPage(
        artists: const <Artist>[],
        totalCount: 0,
        pageIndex: normalizedPageIndex,
        pageSize: normalizedPageSize,
      );
    }
    await _ensureAggregateIndexHealthy();
    final Database db = await database;
    final _SqlClause baseWhereClause = _buildAggregateSongWhereClause(
      activeLocalRootId: activeLocalRootId,
      localOnly: localOnly,
      language: language,
      searchQuery: '',
      aggregateAlias: 'aa',
    );
    final String artistNameFilter = searchQuery.trim().toLowerCase();

    if (artistNameFilter.isNotEmpty) {
      final bool isInitialQuery = isPinyinInitialsQuery(artistNameFilter);
      final String escapedLikeArg = '%${_escapeLikePattern(artistNameFilter)}%';

      if (!isInitialQuery) {
        final String whereSql =
            "${baseWhereClause.sql} AND aa.$columnArtistNameLower LIKE ? ESCAPE '\\'";
        final List<Object?> whereArgs = <Object?>[
          ...baseWhereClause.args,
          escapedLikeArg,
        ];
        final int totalCount = _firstIntValue(
          await db.rawQuery('''
            SELECT COUNT(DISTINCT aa.$columnArtistName COLLATE BINARY)
            FROM $aggregateSongArtistsTable aa
            WHERE $whereSql
            ''', whereArgs),
        );
        if (totalCount == 0) {
          return ArtistPage(
            artists: const <Artist>[],
            totalCount: 0,
            pageIndex: normalizedPageIndex,
            pageSize: normalizedPageSize,
          );
        }
        final List<Map<String, Object?>> rows = await db.rawQuery(
          '''
          SELECT
            aa.$columnArtistName,
            aa.$columnArtistNameLower,
            COUNT(DISTINCT aa.$columnAggregateSongId) AS song_count
          FROM $aggregateSongArtistsTable aa
          WHERE $whereSql
          GROUP BY aa.$columnArtistName, aa.$columnArtistName COLLATE BINARY
          ORDER BY aa.$columnArtistName ASC,
                   aa.$columnArtistName COLLATE BINARY ASC
          LIMIT ? OFFSET ?
          ''',
          <Object?>[
            ...whereArgs,
            normalizedPageSize,
            normalizedPageIndex * normalizedPageSize,
          ],
        );
        return ArtistPage(
          artists: rows.map(_mapArtistRow).toList(growable: false),
          totalCount: totalCount,
          pageIndex: normalizedPageIndex,
          pageSize: normalizedPageSize,
        );
      }

      final List<Map<String, Object?>> rows = await db.rawQuery(
        '''
        SELECT
          aa.$columnArtistName,
          aa.$columnArtistNameLower,
          aa.$columnArtistPinyinInitials,
          COUNT(DISTINCT aa.$columnAggregateSongId) AS song_count
        FROM $aggregateSongArtistsTable aa
        WHERE ${baseWhereClause.sql}
          AND (
            aa.$columnArtistNameLower LIKE ? ESCAPE '\\'
            OR INSTR(aa.$columnArtistPinyinInitials, ?) > 0
            OR INSTR(aa.$columnArtistPinyinInitials, ?) > 0
          )
        GROUP BY aa.$columnArtistName, aa.$columnArtistName COLLATE BINARY
        ORDER BY aa.$columnArtistName ASC,
                 aa.$columnArtistName COLLATE BINARY ASC
        ''',
        <Object?>[
          ...baseWhereClause.args,
          escapedLikeArg,
          artistNameFilter,
          pinyinInitialsOverflowMarker,
        ],
      );
      final List<Artist> matches = <Artist>[];
      for (final Map<String, Object?> row in rows) {
        final String artistName = row[columnArtistName]?.toString() ?? '未识别歌手';
        final String artistNameLower =
            row[columnArtistNameLower]?.toString() ?? '';
        final String artistPinyinInitials =
            row[columnArtistPinyinInitials]?.toString() ?? '';
        final bool matched;
        if (artistNameLower.contains(artistNameFilter)) {
          matched = true;
        } else if (artistPinyinInitials.contains(
          pinyinInitialsOverflowMarker,
        )) {
          matched = matchesPinyinInitials(artistName, artistNameFilter);
        } else {
          matched = artistPinyinInitials.contains(artistNameFilter);
        }
        if (matched) {
          matches.add(
            Artist(
              name: artistName,
              songCount: _readInt(row['song_count']),
              searchIndex: artistNameLower,
            ),
          );
        }
      }
      final int start = normalizedPageIndex * normalizedPageSize;
      final int end = (start + normalizedPageSize).clamp(0, matches.length);
      return ArtistPage(
        artists: start >= matches.length
            ? const <Artist>[]
            : matches.sublist(start, end),
        totalCount: matches.length,
        pageIndex: normalizedPageIndex,
        pageSize: normalizedPageSize,
      );
    }

    final int queryGeneration = _aggregateIndexGeneration;
    final _ArtistPageCursorKey cursorKey = _ArtistPageCursorKey(
      activeLocalRootId: _normalizeCursorLocalRootId(
        activeLocalRootId: activeLocalRootId,
        localOnly: localOnly,
      ),
      localOnly: localOnly,
      language: language.trim(),
      pageSize: normalizedPageSize,
    );
    final _ArtistPageCursor? cachedCursor = _getLruEntry(
      _artistPageCursors,
      cursorKey,
    );
    final bool useKeyset =
        normalizedPageIndex > 0 &&
        cachedCursor != null &&
        cachedCursor.pageIndex == normalizedPageIndex - 1 &&
        cachedCursor.totalCount > 0;

    final int totalCount;
    if (useKeyset) {
      totalCount = cachedCursor.totalCount;
    } else {
      totalCount = _firstIntValue(
        await db.rawQuery('''
          SELECT COUNT(DISTINCT aa.$columnArtistName COLLATE BINARY)
          FROM $aggregateSongArtistsTable aa
          WHERE ${baseWhereClause.sql}
          ''', baseWhereClause.args),
      );
      if (totalCount == 0) {
        if (_aggregateIndexGeneration == queryGeneration) {
          _artistPageCursors.remove(cursorKey);
        }
        return ArtistPage(
          artists: const <Artist>[],
          totalCount: 0,
          pageIndex: normalizedPageIndex,
          pageSize: normalizedPageSize,
        );
      }
    }

    final List<Map<String, Object?>> rows;
    if (useKeyset) {
      rows = await db.rawQuery(
        '''
        SELECT
          aa.$columnArtistName,
          aa.$columnArtistNameLower,
          COUNT(DISTINCT aa.$columnAggregateSongId) AS song_count
        FROM $aggregateSongArtistsTable aa
        WHERE ${baseWhereClause.sql}
          AND aa.$columnArtistName >= ?
          AND (
            aa.$columnArtistName > ?
            OR aa.$columnArtistName COLLATE BINARY > ?
          )
        GROUP BY aa.$columnArtistName, aa.$columnArtistName COLLATE BINARY
        ORDER BY aa.$columnArtistName ASC,
                 aa.$columnArtistName COLLATE BINARY ASC
        LIMIT ?
        ''',
        <Object?>[
          ...baseWhereClause.args,
          cachedCursor.lastArtistName,
          cachedCursor.lastArtistName,
          cachedCursor.lastArtistName,
          normalizedPageSize,
        ],
      );
    } else if (normalizedPageIndex == 0) {
      rows = await db.rawQuery(
        '''
        SELECT
          aa.$columnArtistName,
          aa.$columnArtistNameLower,
          COUNT(DISTINCT aa.$columnAggregateSongId) AS song_count
        FROM $aggregateSongArtistsTable aa
        WHERE ${baseWhereClause.sql}
        GROUP BY aa.$columnArtistName, aa.$columnArtistName COLLATE BINARY
        ORDER BY aa.$columnArtistName ASC,
                 aa.$columnArtistName COLLATE BINARY ASC
        LIMIT ?
        ''',
        <Object?>[...baseWhereClause.args, normalizedPageSize],
      );
    } else {
      rows = await db.rawQuery(
        '''
        SELECT
          aa.$columnArtistName,
          aa.$columnArtistNameLower,
          COUNT(DISTINCT aa.$columnAggregateSongId) AS song_count
        FROM $aggregateSongArtistsTable aa
        WHERE ${baseWhereClause.sql}
        GROUP BY aa.$columnArtistName, aa.$columnArtistName COLLATE BINARY
        ORDER BY aa.$columnArtistName ASC,
                 aa.$columnArtistName COLLATE BINARY ASC
        LIMIT ? OFFSET ?
        ''',
        <Object?>[
          ...baseWhereClause.args,
          normalizedPageSize,
          normalizedPageIndex * normalizedPageSize,
        ],
      );
    }

    if (rows.isEmpty) {
      return ArtistPage(
        artists: const <Artist>[],
        totalCount: totalCount,
        pageIndex: normalizedPageIndex,
        pageSize: normalizedPageSize,
      );
    }

    if (_aggregateIndexGeneration == queryGeneration) {
      final Object? lastArtistName = rows.last[columnArtistName];
      if (lastArtistName is String) {
        _putLruEntry(
          _artistPageCursors,
          cursorKey,
          _ArtistPageCursor(
            totalCount: totalCount,
            pageIndex: normalizedPageIndex,
            lastArtistName: lastArtistName,
          ),
        );
      }
    }

    return ArtistPage(
      artists: rows.map(_mapArtistRow).toList(growable: false),
      totalCount: totalCount,
      pageIndex: normalizedPageIndex,
      pageSize: normalizedPageSize,
    );
  }

  Future<void> _refreshAggregateEntries(
    DatabaseExecutor executor,
    Iterable<String> aggregateSongIds,
  ) async {
    final List<String> ids = aggregateSongIds
        .where((String id) => id.isNotEmpty)
        .toSet()
        .toList(growable: false);
    if (ids.isEmpty) {
      return;
    }

    for (int start = 0; start < ids.length; start += _sqlBatchSize) {
      final int end = (start + _sqlBatchSize).clamp(0, ids.length);
      final List<String> chunkIds = ids.sublist(start, end);
      final String placeholders = _placeholders(chunkIds.length);
      final List<Map<String, Object?>> rows = await executor.rawQuery('''
        SELECT
          l.$columnAggregateSongId,
          s.$columnSourceType,
          s.$columnSourceSongId,
          s.$columnTitle,
          s.$columnArtist,
          s.$columnLanguagesJson,
          s.$columnTagsJson,
          s.$columnSearchIndex,
          s.$columnUpdatedAt,
          l.$columnMatchScore
        FROM $aggregateSongLinksTable l
        INNER JOIN $sourceSongItemsTable s
          ON s.$columnSourceType = l.$columnSourceType
         AND s.$columnSourceSongId = l.$columnSourceSongId
        WHERE l.$columnAggregateSongId IN ($placeholders)
          AND s.$columnAvailabilityStatus = 'ready'
        ''', chunkIds);

      final Map<String, Map<String, Object?>> primaryByAggregateId =
          <String, Map<String, Object?>>{};
      for (final Map<String, Object?> row in rows) {
        final String aggregateSongId =
            row[columnAggregateSongId]?.toString() ?? '';
        if (aggregateSongId.isEmpty) {
          continue;
        }
        final Map<String, Object?>? current =
            primaryByAggregateId[aggregateSongId];
        if (current == null || _comparePrimaryCandidates(row, current) < 0) {
          primaryByAggregateId[aggregateSongId] = row;
        }
      }

      final Batch batch = executor.batch();
      batch.update(
        aggregateSongLinksTable,
        <String, Object?>{columnIsPrimary: 0},
        where: '$columnAggregateSongId IN ($placeholders)',
        whereArgs: chunkIds,
      );
      batch.delete(
        aggregateSongArtistsTable,
        where: '$columnAggregateSongId IN ($placeholders)',
        whereArgs: chunkIds,
      );
      batch.delete(
        aggregateSongLanguagesTable,
        where: '$columnAggregateSongId IN ($placeholders)',
        whereArgs: chunkIds,
      );

      final List<String> removedIds = <String>[
        for (final String aggregateSongId in chunkIds)
          if (!primaryByAggregateId.containsKey(aggregateSongId))
            aggregateSongId,
      ];
      if (removedIds.isNotEmpty) {
        batch.delete(
          aggregateSongItemsTable,
          where:
              '$columnAggregateSongId IN (${_placeholders(removedIds.length)})',
          whereArgs: removedIds,
        );
      }

      for (final MapEntry<String, Map<String, Object?>> entry
          in primaryByAggregateId.entries) {
        final String aggregateSongId = entry.key;
        final Map<String, Object?> primaryRow = entry.value;
        final String canonicalTitle =
            primaryRow[columnTitle]?.toString() ?? '未知歌曲';
        final String canonicalArtist =
            primaryRow[columnArtist]?.toString() ?? '未识别歌手';
        final String languagesJson =
            primaryRow[columnLanguagesJson]?.toString() ?? '[]';
        final String pinyinInitials = _buildSongPinyinInitials(
          title: canonicalTitle,
          artist: canonicalArtist,
        );
        batch.insert(aggregateSongItemsTable, <String, Object?>{
          columnAggregateSongId: aggregateSongId,
          columnCanonicalTitle: canonicalTitle,
          columnCanonicalArtist: canonicalArtist,
          columnLanguagesJson: languagesJson,
          columnTagsJson: primaryRow[columnTagsJson]?.toString() ?? '[]',
          columnSearchIndex: primaryRow[columnSearchIndex]?.toString() ?? '',
          columnPinyinInitials: pinyinInitials,
          columnPrimarySourceType:
              primaryRow[columnSourceType]?.toString() ?? 'local',
          columnPrimarySourceSongId:
              primaryRow[columnSourceSongId]?.toString() ?? '',
          columnUpdatedAt: _readInt(primaryRow[columnUpdatedAt]),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        batch.update(
          aggregateSongLinksTable,
          <String, Object?>{columnIsPrimary: 1},
          where:
              '$columnAggregateSongId = ? AND $columnSourceType = ? AND $columnSourceSongId = ?',
          whereArgs: <Object?>[
            aggregateSongId,
            primaryRow[columnSourceType],
            primaryRow[columnSourceSongId],
          ],
        );
        _queueDerivedAggregateRows(
          batch,
          aggregateSongId: aggregateSongId,
          canonicalArtist: canonicalArtist,
          languagesJson: languagesJson,
        );
      }

      await batch.commit(noResult: true);
    }
  }

  Future<void> _rebuildDerivedAggregateIndexes(
    DatabaseExecutor executor,
  ) async {
    await executor.delete(aggregateSongArtistsTable);
    await executor.delete(aggregateSongLanguagesTable);

    String? lastAggregateSongId;
    while (true) {
      final List<Map<String, Object?>> rows = await executor.query(
        aggregateSongItemsTable,
        columns: <String>[
          columnAggregateSongId,
          columnCanonicalTitle,
          columnCanonicalArtist,
          columnLanguagesJson,
        ],
        where: lastAggregateSongId == null
            ? null
            : '$columnAggregateSongId > ?',
        whereArgs: lastAggregateSongId == null
            ? null
            : <Object?>[lastAggregateSongId],
        orderBy: '$columnAggregateSongId ASC',
        limit: _sqlBatchSize,
      );
      if (rows.isEmpty) {
        break;
      }

      final Batch batch = executor.batch();
      for (final Map<String, Object?> row in rows) {
        final String aggregateSongId =
            row[columnAggregateSongId]?.toString() ?? '';
        if (aggregateSongId.isEmpty) {
          continue;
        }
        final String canonicalTitle =
            row[columnCanonicalTitle]?.toString() ?? '未知歌曲';
        final String canonicalArtist =
            row[columnCanonicalArtist]?.toString() ?? '未识别歌手';
        final String languagesJson =
            row[columnLanguagesJson]?.toString() ?? '[]';
        batch.update(
          aggregateSongItemsTable,
          <String, Object?>{
            columnPinyinInitials: _buildSongPinyinInitials(
              title: canonicalTitle,
              artist: canonicalArtist,
            ),
          },
          where: '$columnAggregateSongId = ?',
          whereArgs: <Object?>[aggregateSongId],
        );
        _queueDerivedAggregateRows(
          batch,
          aggregateSongId: aggregateSongId,
          canonicalArtist: canonicalArtist,
          languagesJson: languagesJson,
        );
      }
      await batch.commit(noResult: true);

      lastAggregateSongId = rows.last[columnAggregateSongId]?.toString();
      if (rows.length < _sqlBatchSize || lastAggregateSongId == null) {
        break;
      }
    }
  }

  void _queueDerivedAggregateRows(
    Batch batch, {
    required String aggregateSongId,
    required String canonicalArtist,
    required String languagesJson,
  }) {
    for (final String artistName in _extractArtistNames(canonicalArtist)) {
      batch.insert(aggregateSongArtistsTable, <String, Object?>{
        columnAggregateSongId: aggregateSongId,
        columnArtistName: artistName,
        columnArtistNameLower: artistName.toLowerCase(),
        columnArtistPinyinInitials: buildPinyinInitialsIndex(artistName),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    for (final String language in _decodeList(languagesJson).toSet()) {
      batch.insert(aggregateSongLanguagesTable, <String, Object?>{
        columnAggregateSongId: aggregateSongId,
        columnLanguage: language,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  Artist _mapArtistRow(Map<String, Object?> row) {
    return Artist(
      name: row[columnArtistName]?.toString() ?? '未识别歌手',
      songCount: _readInt(row['song_count']),
      searchIndex: row[columnArtistNameLower]?.toString() ?? '',
    );
  }

  Song _mapSourceRowToSong(Map<String, Object?> row) {
    return Song(
      songId: row[columnAggregateSongId]?.toString() ?? '',
      sourceId: row[columnSourceType]?.toString() ?? 'local',
      sourceSongId: row[columnSourceSongId]?.toString() ?? '',
      title: row[columnTitle]?.toString() ?? '未知歌曲',
      artist: row[columnArtist]?.toString() ?? '未识别歌手',
      languages: _decodeList(row[columnLanguagesJson]),
      tags: _decodeList(row[columnTagsJson]),
      searchIndex: row[columnSearchIndex]?.toString() ?? '',
      mediaPath: row[columnMediaLocator]?.toString() ?? '',
    );
  }

  Song _mapAggregateRowToSong(Map<String, Object?> row) {
    return Song(
      songId: row[columnAggregateSongId]?.toString() ?? '',
      sourceId: row[columnSourceType]?.toString() ?? 'local',
      sourceSongId: row[columnSourceSongId]?.toString() ?? '',
      title: row[columnCanonicalTitle]?.toString() ?? '未知歌曲',
      artist: row[columnCanonicalArtist]?.toString() ?? '未识别歌手',
      languages: _decodeList(row[columnLanguagesJson]),
      tags: _decodeList(row[columnTagsJson]),
      searchIndex: row[columnSearchIndex]?.toString() ?? '',
      mediaPath: row[columnMediaLocator]?.toString() ?? '',
    );
  }

  ({String clause, List<Object?> args}) _buildAvailability({
    required String? activeLocalRootId,
    bool localOnly = false,
    String tableAlias = 's',
  }) {
    if (localOnly) {
      return (
        clause:
            '($tableAlias.$columnSourceType = ? AND $tableAlias.$columnSourceRootId = ?)',
        args: <Object?>['local', activeLocalRootId],
      );
    }
    if (activeLocalRootId == null || activeLocalRootId.trim().isEmpty) {
      return (
        clause: '$tableAlias.$columnSourceType != ?',
        args: <Object?>['local'],
      );
    }
    return (
      clause:
          '(($tableAlias.$columnSourceType = ? AND $tableAlias.$columnSourceRootId = ?) OR $tableAlias.$columnSourceType != ?)',
      args: <Object?>['local', activeLocalRootId, 'local'],
    );
  }

  Future<List<Song>> _loadResolvedAggregateSongs({
    required List<String> aggregateSongIds,
    required String? activeLocalRootId,
    bool localOnly = false,
  }) async {
    if (aggregateSongIds.isEmpty) {
      return const <Song>[];
    }
    final Database db = await database;
    final ({String clause, List<Object?> args}) availability =
        _buildAvailability(
          activeLocalRootId: activeLocalRootId,
          localOnly: localOnly,
          tableAlias: 'l',
        );
    final String placeholders = List<String>.filled(
      aggregateSongIds.length,
      '?',
    ).join(', ');
    final List<Map<String, Object?>> rows = await db.rawQuery(
      '''
      SELECT
        a.$columnAggregateSongId,
        a.$columnCanonicalTitle,
        a.$columnCanonicalArtist,
        a.$columnLanguagesJson,
        a.$columnTagsJson,
        a.$columnSearchIndex,
        s.$columnSourceType,
        s.$columnSourceSongId,
        s.$columnMediaLocator,
        s.$columnUpdatedAt,
        l.$columnMatchScore
      FROM $aggregateSongItemsTable a
      INNER JOIN $aggregateSongLinksTable l
        ON l.$columnAggregateSongId = a.$columnAggregateSongId
      INNER JOIN $sourceSongItemsTable s
        ON s.$columnSourceType = l.$columnSourceType
       AND s.$columnSourceSongId = l.$columnSourceSongId
      WHERE a.$columnAggregateSongId IN ($placeholders)
        AND ${availability.clause}
        AND s.$columnAvailabilityStatus = 'ready'
      ORDER BY a.$columnCanonicalTitle COLLATE NOCASE ASC,
               a.$columnCanonicalArtist COLLATE NOCASE ASC,
               ${_sourcePriorityCase('s.$columnSourceType')} ASC,
               l.$columnMatchScore DESC,
               s.$columnUpdatedAt DESC,
               s.$columnSourceSongId ASC
      ''',
      <Object?>[...aggregateSongIds, ...availability.args],
    );
    final List<Song> songs = <Song>[];
    final Set<String> seenAggregateIds = <String>{};
    for (final Map<String, Object?> row in rows) {
      final String aggregateSongId =
          row[columnAggregateSongId]?.toString() ?? '';
      if (aggregateSongId.isEmpty || !seenAggregateIds.add(aggregateSongId)) {
        continue;
      }
      songs.add(_mapAggregateRowToSong(row));
    }
    return songs;
  }

  _SqlClause _buildAggregateSongWhereClause({
    required String? activeLocalRootId,
    bool localOnly = false,
    required String language,
    String artist = '',
    required String searchQuery,
    required String aggregateAlias,
  }) {
    final ({String clause, List<Object?> args}) availability =
        _buildAvailability(
          activeLocalRootId: activeLocalRootId,
          localOnly: localOnly,
          tableAlias: 'l',
        );
    final List<String> parts = <String>[
      _buildAvailabilityExistsClause(
        aggregateAlias: aggregateAlias,
        availabilityClause: availability.clause,
      ),
    ];
    final List<Object?> args = <Object?>[...availability.args];
    final String normalizedLanguage = language.trim();
    if (normalizedLanguage.isNotEmpty) {
      parts.add('''
        EXISTS (
          SELECT 1
          FROM $aggregateSongLanguagesTable al
          WHERE al.$columnAggregateSongId = $aggregateAlias.$columnAggregateSongId
            AND al.$columnLanguage = ?
        )
      ''');
      args.add(normalizedLanguage);
    }
    final String normalizedArtist = artist.trim();
    if (normalizedArtist.isNotEmpty) {
      parts.add('''
        EXISTS (
          SELECT 1
          FROM $aggregateSongArtistsTable aa
          WHERE aa.$columnAggregateSongId = $aggregateAlias.$columnAggregateSongId
            AND aa.$columnArtistName COLLATE BINARY = ?
        )
      ''');
      args.add(normalizedArtist);
    }
    final String normalizedQuery = searchQuery.trim().toLowerCase();
    if (normalizedQuery.isNotEmpty) {
      parts.add("$aggregateAlias.$columnSearchIndex LIKE ? ESCAPE '\\'");
      args.add('%${_escapeLikePattern(normalizedQuery)}%');
    }
    return _SqlClause(parts.join(' AND '), args);
  }

  String _buildAvailabilityExistsClause({
    required String aggregateAlias,
    required String availabilityClause,
  }) {
    return '''
      EXISTS (
        SELECT 1
        FROM $aggregateSongLinksTable l
        INNER JOIN $sourceSongItemsTable s
          ON s.$columnSourceType = l.$columnSourceType
         AND s.$columnSourceSongId = l.$columnSourceSongId
        WHERE l.$columnAggregateSongId = $aggregateAlias.$columnAggregateSongId
          AND $availabilityClause
          AND s.$columnAvailabilityStatus = 'ready'
      )
    ''';
  }

  String _encodeList(List<String> values) => jsonEncode(values);

  List<String> _decodeList(Object? rawValue) {
    if (rawValue is String && rawValue.isNotEmpty) {
      final Object? decoded = jsonDecode(rawValue);
      if (decoded is List) {
        return decoded
            .map((Object? item) => item?.toString().trim() ?? '')
            .where((String item) => item.isNotEmpty)
            .toList(growable: false);
      }
    }
    return const <String>[];
  }

  int _readInt(Object? value) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  int _firstIntValue(List<Map<String, Object?>> rows) {
    if (rows.isEmpty || rows.first.isEmpty) {
      return 0;
    }
    return _readInt(rows.first.values.first);
  }

  Future<Database> _openDatabase() async {
    configureSqfliteFactoryForPlatform();

    final String? overridePath = _databasePath?.trim();
    final String resolvedPath;
    if (overridePath != null && overridePath.isNotEmpty) {
      resolvedPath = overridePath;
    } else if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
      resolvedPath = inMemoryDatabasePath;
    } else {
      final Directory supportDirectory = await getApplicationSupportDirectory();
      resolvedPath = path.join(supportDirectory.path, _databaseName);
    }

    return openDatabase(
      resolvedPath,
      version: _databaseVersion,
      onCreate: (Database db, int version) async {
        await _createSchema(db);
      },
      onUpgrade: (Database db, int oldVersion, int newVersion) async {
        await _migrateSchema(
          db,
          oldVersion: oldVersion,
          newVersion: newVersion,
        );
      },
      onOpen: (Database db) async {
        if (resolvedPath != inMemoryDatabasePath) {
          try {
            await db.rawQuery('PRAGMA journal_mode = WAL');
            await db.rawQuery('PRAGMA synchronous = NORMAL');
          } catch (_) {}
        }
        await _ensureSchema(db);
      },
    );
  }

  Future<void> _createSchema(Database db) async {
    await _ensureSchema(db);
  }

  Future<void> _migrateSchema(
    Database db, {
    required int oldVersion,
    required int newVersion,
  }) async {
    await _ensureSchema(db, createIndexes: oldVersion >= 5);
    if (oldVersion < 4 && newVersion >= 4) {
      await _rebuildDerivedAggregateIndexes(db);
    }
    if (oldVersion < 5 && newVersion >= 5) {
      await _migrateAggregateCollationToV5(db);
    }
    await _ensureIndexes(db);
  }

  Future<void> _migrateAggregateCollationToV5(DatabaseExecutor db) async {
    await db.execute('DROP TABLE IF EXISTS ${aggregateSongItemsTable}_v5');
    await db.execute('''
      CREATE TABLE ${aggregateSongItemsTable}_v5 (
        $columnAggregateSongId TEXT PRIMARY KEY,
        $columnCanonicalTitle TEXT NOT NULL COLLATE NOCASE,
        $columnCanonicalArtist TEXT NOT NULL COLLATE NOCASE,
        $columnLanguagesJson TEXT NOT NULL DEFAULT '[]',
        $columnTagsJson TEXT NOT NULL DEFAULT '[]',
        $columnSearchIndex TEXT NOT NULL,
        $columnPinyinInitials TEXT NOT NULL DEFAULT '',
        $columnPrimarySourceType TEXT,
        $columnPrimarySourceSongId TEXT,
        $columnUpdatedAt INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      INSERT INTO ${aggregateSongItemsTable}_v5 (
        $columnAggregateSongId,
        $columnCanonicalTitle,
        $columnCanonicalArtist,
        $columnLanguagesJson,
        $columnTagsJson,
        $columnSearchIndex,
        $columnPinyinInitials,
        $columnPrimarySourceType,
        $columnPrimarySourceSongId,
        $columnUpdatedAt
      )
      SELECT
        $columnAggregateSongId,
        $columnCanonicalTitle,
        $columnCanonicalArtist,
        $columnLanguagesJson,
        $columnTagsJson,
        $columnSearchIndex,
        $columnPinyinInitials,
        $columnPrimarySourceType,
        $columnPrimarySourceSongId,
        $columnUpdatedAt
      FROM $aggregateSongItemsTable
    ''');
    await db.execute('DROP TABLE $aggregateSongItemsTable');
    await db.execute(
      'ALTER TABLE ${aggregateSongItemsTable}_v5 RENAME TO $aggregateSongItemsTable',
    );

    await db.execute('DROP TABLE IF EXISTS ${aggregateSongArtistsTable}_v5');
    await db.execute('''
      CREATE TABLE ${aggregateSongArtistsTable}_v5 (
        $columnAggregateSongId TEXT NOT NULL,
        $columnArtistName TEXT NOT NULL COLLATE NOCASE,
        $columnArtistNameLower TEXT NOT NULL,
        $columnArtistPinyinInitials TEXT NOT NULL DEFAULT '',
        PRIMARY KEY ($columnAggregateSongId, $columnArtistName COLLATE BINARY)
      )
    ''');
    await db.execute('''
      INSERT INTO ${aggregateSongArtistsTable}_v5 (
        $columnAggregateSongId,
        $columnArtistName,
        $columnArtistNameLower,
        $columnArtistPinyinInitials
      )
      SELECT
        $columnAggregateSongId,
        $columnArtistName,
        $columnArtistNameLower,
        $columnArtistPinyinInitials
      FROM $aggregateSongArtistsTable
    ''');
    await db.execute('DROP TABLE $aggregateSongArtistsTable');
    await db.execute(
      'ALTER TABLE ${aggregateSongArtistsTable}_v5 RENAME TO $aggregateSongArtistsTable',
    );
  }

  Future<void> _ensureSchema(
    DatabaseExecutor db, {
    bool createIndexes = true,
  }) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $sourceSongItemsTable (
        $columnSourceType TEXT NOT NULL,
        $columnSourceSongId TEXT NOT NULL,
        $columnSourceRootId TEXT,
        $columnTitle TEXT NOT NULL,
        $columnArtist TEXT NOT NULL,
        $columnLanguagesJson TEXT NOT NULL DEFAULT '[]',
        $columnTagsJson TEXT NOT NULL DEFAULT '[]',
        $columnSearchIndex TEXT NOT NULL,
        $columnMediaLocator TEXT,
        $columnFileFingerprint TEXT,
        $columnFileSize INTEGER,
        $columnModifiedAt INTEGER,
        $columnAvailabilityStatus TEXT NOT NULL DEFAULT 'ready',
        $columnRawPayloadJson TEXT NOT NULL DEFAULT '{}',
        $columnUpdatedAt INTEGER NOT NULL,
        PRIMARY KEY ($columnSourceType, $columnSourceSongId)
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $aggregateSongItemsTable (
        $columnAggregateSongId TEXT PRIMARY KEY,
        $columnCanonicalTitle TEXT NOT NULL COLLATE NOCASE,
        $columnCanonicalArtist TEXT NOT NULL COLLATE NOCASE,
        $columnLanguagesJson TEXT NOT NULL DEFAULT '[]',
        $columnTagsJson TEXT NOT NULL DEFAULT '[]',
        $columnSearchIndex TEXT NOT NULL,
        $columnPinyinInitials TEXT NOT NULL DEFAULT '',
        $columnPrimarySourceType TEXT,
        $columnPrimarySourceSongId TEXT,
        $columnUpdatedAt INTEGER NOT NULL
      )
    ''');
    await _ensureColumnExists(
      db,
      tableName: aggregateSongItemsTable,
      columnName: columnPinyinInitials,
      definition: "TEXT NOT NULL DEFAULT ''",
    );
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $aggregateSongLinksTable (
        $columnAggregateSongId TEXT NOT NULL,
        $columnSourceType TEXT NOT NULL,
        $columnSourceSongId TEXT NOT NULL,
        $columnSourceRootId TEXT,
        $columnMatchScore REAL NOT NULL DEFAULT 1.0,
        $columnIsPrimary INTEGER NOT NULL DEFAULT 0,
        $columnLinkedAt INTEGER NOT NULL,
        PRIMARY KEY ($columnAggregateSongId, $columnSourceType, $columnSourceSongId)
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $aggregateSongArtistsTable (
        $columnAggregateSongId TEXT NOT NULL,
        $columnArtistName TEXT NOT NULL COLLATE NOCASE,
        $columnArtistNameLower TEXT NOT NULL,
        $columnArtistPinyinInitials TEXT NOT NULL DEFAULT '',
        PRIMARY KEY ($columnAggregateSongId, $columnArtistName COLLATE BINARY)
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $aggregateSongLanguagesTable (
        $columnAggregateSongId TEXT NOT NULL,
        $columnLanguage TEXT NOT NULL,
        PRIMARY KEY ($columnAggregateSongId, $columnLanguage)
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $sourceSyncStatesTable (
        $columnSourceType TEXT NOT NULL,
        $columnSourceRootId TEXT NOT NULL,
        $columnSyncToken TEXT,
        $columnLastSyncedAt INTEGER,
        $columnSyncStatus TEXT NOT NULL DEFAULT 'idle',
        $columnLastError TEXT,
        PRIMARY KEY ($columnSourceType, $columnSourceRootId)
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $appSettingsTable (
        $columnSettingKey TEXT NOT NULL PRIMARY KEY,
        $columnSettingValue TEXT
      )
    ''');
    if (createIndexes) {
      await _ensureIndexes(db);
    }
  }

  Future<void> _ensureIndexes(DatabaseExecutor db) async {
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_source_song_root
      ON $sourceSongItemsTable($columnSourceType, $columnSourceRootId, $columnTitle, $columnArtist)
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_aggregate_song_title
      ON $aggregateSongItemsTable($columnCanonicalTitle, $columnCanonicalArtist)
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_aggregate_song_order
      ON $aggregateSongItemsTable($columnCanonicalTitle COLLATE NOCASE ASC, $columnCanonicalArtist COLLATE NOCASE ASC, $columnAggregateSongId ASC)
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_aggregate_links_source
      ON $aggregateSongLinksTable($columnSourceType, $columnSourceSongId)
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_aggregate_links_root
      ON $aggregateSongLinksTable($columnSourceType, $columnSourceRootId)
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_aggregate_links_agg_source_root
      ON $aggregateSongLinksTable($columnAggregateSongId, $columnSourceType, $columnSourceRootId, $columnSourceSongId)
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_aggregate_song_artists_name
      ON $aggregateSongArtistsTable($columnArtistName, $columnAggregateSongId)
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_aggregate_song_artists_order
      ON $aggregateSongArtistsTable($columnArtistName COLLATE NOCASE ASC, $columnArtistName COLLATE BINARY ASC, $columnAggregateSongId ASC)
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_aggregate_song_artists_lower
      ON $aggregateSongArtistsTable($columnArtistNameLower, $columnAggregateSongId)
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_aggregate_song_languages_lang
      ON $aggregateSongLanguagesTable($columnLanguage, $columnAggregateSongId)
    ''');
  }

  Future<void> _ensureColumnExists(
    DatabaseExecutor db, {
    required String tableName,
    required String columnName,
    required String definition,
  }) async {
    final List<Map<String, Object?>> columns = await db.rawQuery(
      'PRAGMA table_info($tableName)',
    );
    final bool exists = columns.any(
      (Map<String, Object?> row) => row['name']?.toString() == columnName,
    );
    if (!exists) {
      await db.execute(
        'ALTER TABLE $tableName ADD COLUMN $columnName $definition',
      );
    }
  }

  Future<void> _ensureAggregateIndexHealthy() {
    if (_aggregateIndexVerified) {
      return Future<void>.value();
    }
    final Future<void> pending = _pendingAggregateIndexCheck ??=
        _verifyAndRepairAggregateIndex();
    return pending.whenComplete(() {
      if (identical(_pendingAggregateIndexCheck, pending)) {
        _pendingAggregateIndexCheck = null;
      }
    });
  }

  void _invalidateAggregateIndex() {
    _aggregateIndexGeneration += 1;
    _aggregateIndexVerified = false;
    _clearPageCursorCaches();
  }

  void _clearPageCursorCaches() {
    _songPageCursors.clear();
    _artistPageCursors.clear();
  }

  static String _normalizeCursorLocalRootId({
    required String? activeLocalRootId,
    required bool localOnly,
  }) {
    if (localOnly) {
      return activeLocalRootId ?? '';
    }
    if (activeLocalRootId == null || activeLocalRootId.trim().isEmpty) {
      return '';
    }
    return activeLocalRootId;
  }

  static V? _getLruEntry<K, V>(Map<K, V> cache, K key) {
    final V? value = cache.remove(key);
    if (value != null) {
      cache[key] = value;
    }
    return value;
  }

  static void _putLruEntry<K, V>(Map<K, V> cache, K key, V value) {
    cache.remove(key);
    while (cache.length >= _maxPageCursorCacheEntries) {
      cache.remove(cache.keys.first);
    }
    cache[key] = value;
  }

  Future<void> _verifyAndRepairAggregateIndex() async {
    final int generation = _aggregateIndexGeneration;
    final Database db = await database;
    await _ensureSchema(db);
    final bool didRepair = await db.transaction((Transaction txn) async {
      final List<Map<String, Object?>> missingLinkRows = await txn.query(
        sourceSongItemsTable,
        columns: <String>[
          columnSourceType,
          columnSourceSongId,
          columnSourceRootId,
          columnTitle,
          columnArtist,
          columnUpdatedAt,
        ],
        where:
            '''
            $columnAvailabilityStatus = 'ready'
            AND NOT EXISTS (
              SELECT 1
              FROM $aggregateSongLinksTable l
              WHERE l.$columnSourceType = $sourceSongItemsTable.$columnSourceType
                AND l.$columnSourceSongId = $sourceSongItemsTable.$columnSourceSongId
            )
            ''',
      );
      final Set<String> aggregateIdsToRefresh = <String>{};
      final int now = DateTime.now().millisecondsSinceEpoch;
      if (missingLinkRows.isNotEmpty) {
        final Batch linkBatch = txn.batch();
        for (final Map<String, Object?> row in missingLinkRows) {
          final String title = row[columnTitle]?.toString() ?? '';
          final String artist = row[columnArtist]?.toString() ?? '';
          if (title.isEmpty || artist.isEmpty) {
            continue;
          }
          final String aggregateSongId = buildAggregateSongId(
            title: title,
            artist: artist,
          );
          aggregateIdsToRefresh.add(aggregateSongId);
          linkBatch.insert(aggregateSongLinksTable, <String, Object?>{
            columnAggregateSongId: aggregateSongId,
            columnSourceType: row[columnSourceType]?.toString() ?? '',
            columnSourceSongId: row[columnSourceSongId]?.toString() ?? '',
            columnSourceRootId: row[columnSourceRootId]?.toString(),
            columnMatchScore: 1.0,
            columnIsPrimary: 0,
            columnLinkedAt: _readInt(row[columnUpdatedAt]) > 0
                ? _readInt(row[columnUpdatedAt])
                : now,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        await linkBatch.commit(noResult: true);
      }

      final List<Map<String, Object?>> missingAggregateRows = await txn
          .rawQuery('''
        SELECT DISTINCT l.$columnAggregateSongId
        FROM $aggregateSongLinksTable l
        INNER JOIN $sourceSongItemsTable s
          ON s.$columnSourceType = l.$columnSourceType
         AND s.$columnSourceSongId = l.$columnSourceSongId
        LEFT JOIN $aggregateSongItemsTable a
          ON a.$columnAggregateSongId = l.$columnAggregateSongId
        WHERE s.$columnAvailabilityStatus = 'ready'
          AND a.$columnAggregateSongId IS NULL
        ''');
      aggregateIdsToRefresh.addAll(
        missingAggregateRows
            .map(
              (Map<String, Object?> row) =>
                  row[columnAggregateSongId]?.toString() ?? '',
            )
            .where((String value) => value.isNotEmpty),
      );

      final List<Map<String, Object?>> staleAggregateRows = await txn.rawQuery(
        '''
        SELECT a.$columnAggregateSongId
        FROM $aggregateSongItemsTable a
        WHERE NOT EXISTS (
          SELECT 1
          FROM $aggregateSongLinksTable l
          INNER JOIN $sourceSongItemsTable s
            ON s.$columnSourceType = l.$columnSourceType
           AND s.$columnSourceSongId = l.$columnSourceSongId
          WHERE l.$columnAggregateSongId = a.$columnAggregateSongId
            AND s.$columnAvailabilityStatus = 'ready'
        )
        ''',
      );
      aggregateIdsToRefresh.addAll(
        staleAggregateRows
            .map(
              (Map<String, Object?> row) =>
                  row[columnAggregateSongId]?.toString() ?? '',
            )
            .where((String value) => value.isNotEmpty),
      );

      final List<Map<String, Object?>> missingDerivedRows = await txn.rawQuery(
        '''
        SELECT a.$columnAggregateSongId
        FROM $aggregateSongItemsTable a
        WHERE (
            TRIM(REPLACE(a.$columnCanonicalArtist, '&', '')) != ''
            AND NOT EXISTS (
              SELECT 1
              FROM $aggregateSongArtistsTable aa
              WHERE aa.$columnAggregateSongId = a.$columnAggregateSongId
            )
          )
          OR (
            TRIM(a.$columnLanguagesJson) NOT IN ('', '[]')
            AND NOT EXISTS (
              SELECT 1
              FROM $aggregateSongLanguagesTable al
              WHERE al.$columnAggregateSongId = a.$columnAggregateSongId
            )
          )
        ''',
      );
      aggregateIdsToRefresh.addAll(
        missingDerivedRows
            .map(
              (Map<String, Object?> row) =>
                  row[columnAggregateSongId]?.toString() ?? '',
            )
            .where((String value) => value.isNotEmpty),
      );

      final List<Map<String, Object?>> emptyPinyinRows = await txn.query(
        aggregateSongItemsTable,
        columns: <String>[
          columnAggregateSongId,
          columnCanonicalTitle,
          columnCanonicalArtist,
        ],
        where: "$columnPinyinInitials = ''",
      );
      for (final Map<String, Object?> row in emptyPinyinRows) {
        final String aggregateSongId =
            row[columnAggregateSongId]?.toString() ?? '';
        if (aggregateSongId.isEmpty) {
          continue;
        }
        final String expectedInitials = _buildSongPinyinInitials(
          title: row[columnCanonicalTitle]?.toString() ?? '',
          artist: row[columnCanonicalArtist]?.toString() ?? '',
        );
        if (expectedInitials.isNotEmpty) {
          aggregateIdsToRefresh.add(aggregateSongId);
        }
      }

      await _refreshAggregateEntries(txn, aggregateIdsToRefresh);
      return aggregateIdsToRefresh.isNotEmpty;
    });
    if (didRepair) {
      _clearPageCursorCaches();
    }
    if (_aggregateIndexGeneration == generation) {
      if (didRepair) {
        _aggregateIndexGeneration += 1;
      }
      _aggregateIndexVerified = true;
    }
  }

  static String _buildSongPinyinInitials({
    required String title,
    required String artist,
  }) {
    final String titleInitials = buildPinyinInitialsIndex(title);
    final String artistInitials = buildPinyinInitialsIndex(artist);
    if (titleInitials.isEmpty) {
      return artistInitials;
    }
    if (artistInitials.isEmpty) {
      return titleInitials;
    }
    return '$titleInitials $artistInitials';
  }

  static List<String> _extractArtistNames(String artistDisplayName) {
    final Set<String> seen = <String>{};
    final List<String> artists = <String>[];
    for (final String part in artistDisplayName.split('&')) {
      final String trimmed = part.trim();
      if (trimmed.isNotEmpty && seen.add(trimmed)) {
        artists.add(trimmed);
      }
    }
    return artists;
  }

  static String _escapeLikePattern(String value) {
    return value
        .replaceAll(r'\', r'\\')
        .replaceAll('%', r'\%')
        .replaceAll('_', r'\_');
  }

  static String _placeholders(int count) {
    return List<String>.filled(count, '?').join(', ');
  }

  double _readDouble(Object? value) {
    if (value is double) {
      return value;
    }
    if (value is num) {
      return value.toDouble();
    }
    return double.tryParse(value?.toString() ?? '') ?? 0.0;
  }

  int _comparePrimaryCandidates(
    Map<String, Object?> left,
    Map<String, Object?> right,
  ) {
    final int priorityCompare = _sourcePriority(
      left[columnSourceType]?.toString() ?? '',
    ).compareTo(_sourcePriority(right[columnSourceType]?.toString() ?? ''));
    if (priorityCompare != 0) {
      return priorityCompare;
    }
    final int scoreCompare = _readDouble(
      right[columnMatchScore],
    ).compareTo(_readDouble(left[columnMatchScore]));
    if (scoreCompare != 0) {
      return scoreCompare;
    }
    final int updatedCompare = _readInt(
      right[columnUpdatedAt],
    ).compareTo(_readInt(left[columnUpdatedAt]));
    if (updatedCompare != 0) {
      return updatedCompare;
    }
    return (left[columnSourceSongId]?.toString() ?? '').compareTo(
      right[columnSourceSongId]?.toString() ?? '',
    );
  }

  static int _sourcePriority(String sourceType) {
    return switch (sourceType) {
      'local' => 0,
      'smb' => 1,
      'webdav' => 2,
      '115' => 3,
      'baidu_pan' => 4,
      _ => 9,
    };
  }

  static String _sourcePriorityCase(String expression) {
    return "CASE $expression WHEN 'local' THEN 0 WHEN 'smb' THEN 1 WHEN 'webdav' THEN 2 WHEN '115' THEN 3 WHEN 'baidu_pan' THEN 4 ELSE 9 END";
  }
}

class _SqlClause {
  const _SqlClause(this.sql, this.args);

  final String sql;
  final List<Object?> args;
}

class _SongPageCursorKey {
  const _SongPageCursorKey({
    required this.activeLocalRootId,
    required this.localOnly,
    required this.language,
    required this.artist,
    required this.pageSize,
  });

  final String activeLocalRootId;
  final bool localOnly;
  final String language;
  final String artist;
  final int pageSize;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is _SongPageCursorKey &&
            activeLocalRootId == other.activeLocalRootId &&
            localOnly == other.localOnly &&
            language == other.language &&
            artist == other.artist &&
            pageSize == other.pageSize;
  }

  @override
  int get hashCode =>
      Object.hash(activeLocalRootId, localOnly, language, artist, pageSize);
}

class _SongPageCursor {
  const _SongPageCursor({
    required this.totalCount,
    required this.pageIndex,
    required this.lastTitle,
    required this.lastArtist,
    required this.lastAggregateSongId,
  });

  final int totalCount;
  final int pageIndex;
  final String lastTitle;
  final String lastArtist;
  final String lastAggregateSongId;
}

class _ArtistPageCursorKey {
  const _ArtistPageCursorKey({
    required this.activeLocalRootId,
    required this.localOnly,
    required this.language,
    required this.pageSize,
  });

  final String activeLocalRootId;
  final bool localOnly;
  final String language;
  final int pageSize;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is _ArtistPageCursorKey &&
            activeLocalRootId == other.activeLocalRootId &&
            localOnly == other.localOnly &&
            language == other.language &&
            pageSize == other.pageSize;
  }

  @override
  int get hashCode =>
      Object.hash(activeLocalRootId, localOnly, language, pageSize);
}

class _ArtistPageCursor {
  const _ArtistPageCursor({
    required this.totalCount,
    required this.pageIndex,
    required this.lastArtistName,
  });

  final int totalCount;
  final int pageIndex;
  final String lastArtistName;
}
