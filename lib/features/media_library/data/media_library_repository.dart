import 'package:flutter/foundation.dart';
import 'package:file_selector/file_selector.dart';

import '../../../core/models/artist_page.dart';
import '../../../core/models/song.dart';
import '../../../core/models/song_identity.dart';
import '../../../core/models/song_page.dart';
import 'android_storage_data_source.dart';
import 'media_index_store.dart';
import 'media_library_data_source.dart';
import 'scan_directory_data_source.dart';
import 'song_metadata_parser.dart';

class MediaLibraryRepository {
  factory MediaLibraryRepository({
    MediaLibraryDataSource? mediaLibraryDataSource,
    ScanDirectoryDataSource? scanDirectoryDataSource,
    AndroidStorageDataSource? androidStorageDataSource,
    MediaIndexStore? mediaIndexStore,
  }) {
    final MediaIndexStore resolvedMediaIndexStore =
        mediaIndexStore ?? MediaIndexStore();
    final AndroidStorageDataSource resolvedAndroidStorageDataSource =
        androidStorageDataSource ?? AndroidStorageDataSource();
    return MediaLibraryRepository._(
      mediaLibraryDataSource:
          mediaLibraryDataSource ?? MediaLibraryDataSource(),
      scanDirectoryDataSource:
          scanDirectoryDataSource ??
          ScanDirectoryDataSource(
            androidStorageDataSource: resolvedAndroidStorageDataSource,
            mediaIndexStore: resolvedMediaIndexStore,
          ),
      androidStorageDataSource: resolvedAndroidStorageDataSource,
      mediaIndexStore: resolvedMediaIndexStore,
    );
  }

  MediaLibraryRepository._({
    required MediaLibraryDataSource mediaLibraryDataSource,
    required ScanDirectoryDataSource scanDirectoryDataSource,
    required AndroidStorageDataSource androidStorageDataSource,
    required MediaIndexStore mediaIndexStore,
  }) : _mediaLibraryDataSource = mediaLibraryDataSource,
       _scanDirectoryDataSource = scanDirectoryDataSource,
       _androidStorageDataSource = androidStorageDataSource,
       _mediaIndexStore = mediaIndexStore;

  final MediaLibraryDataSource _mediaLibraryDataSource;
  final ScanDirectoryDataSource _scanDirectoryDataSource;
  final AndroidStorageDataSource _androidStorageDataSource;
  final MediaIndexStore _mediaIndexStore;
  final Map<String, List<Song>> _cachedSongsByDirectory =
      <String, List<Song>>{};

  MediaIndexStore get mediaIndexStore => _mediaIndexStore;

  Future<String?> pickDirectory({String? initialDirectory}) {
    return _scanDirectoryDataSource.pickDirectory(
      initialDirectory: initialDirectory,
    );
  }

  Future<List<XFile>> pickImportFiles({String? initialDirectory}) {
    return _scanDirectoryDataSource.pickImportFiles(
      initialDirectory: initialDirectory,
    );
  }

  Future<String?> importPickedFiles(List<XFile> selectedFiles) {
    return _scanDirectoryDataSource.importPickedFiles(selectedFiles);
  }

  Future<bool> ensureDirectoryAccess(String path) {
    return _scanDirectoryDataSource.ensureDirectoryAccess(path);
  }

  Future<void> clearDirectoryAccess({String? path}) {
    return _scanDirectoryDataSource.clearDirectoryAccess(path: path);
  }

  Future<void> saveSelectedDirectory(String path) {
    return _scanDirectoryDataSource.saveSelectedDirectory(path);
  }

  Future<String?> loadSelectedDirectory() {
    return _scanDirectoryDataSource.loadSelectedDirectory();
  }

  Future<void> markSourceConfigured({
    required String sourceType,
    required String sourceRootId,
  }) {
    return _mediaIndexStore.upsertSourceSyncState(
      sourceType: sourceType,
      sourceRootId: sourceRootId,
    );
  }

  Future<bool> hasConfiguredAggregatedSources({String? localDirectory}) async {
    if (localDirectory != null && localDirectory.trim().isNotEmpty) {
      return true;
    }
    return _mediaIndexStore.hasConfiguredAggregateSources(
      activeLocalRootId: localDirectory,
    );
  }

  Future<int> scanLibrary(String directory) async {
    if (_usesIndexedAndroidLibrary(directory)) {
      final List<AndroidLibrarySong> androidSongs =
          await _androidStorageDataSource.scanLibrary(directory);
      return _replaceLocalSongs(
        sourceRootId: directory,
        songs: androidSongs
            .map(_mapIndexedAndroidLibrarySong)
            .toList(growable: false),
      );
    }

    final Map<String, CachedLocalSongFingerprint> fingerprintCache =
        await _mediaIndexStore.loadLocalFingerprintCache(
          sourceRootId: directory,
        );
    final List<LibrarySong> songs = await _mediaLibraryDataSource.scanLibrary(
      directory,
      cachedFingerprintsByPath: fingerprintCache,
    );
    return _replaceLocalSongs(sourceRootId: directory, songs: songs);
  }

  Future<SongPage> querySongs({
    required String directory,
    required int pageIndex,
    required int pageSize,
    String? language,
    String? artist,
    String searchQuery = '',
  }) async {
    await _ensureLocalIndexLoaded(directory);
    return _mediaIndexStore.queryAggregateSongs(
      pageIndex: pageIndex,
      pageSize: pageSize,
      activeLocalRootId: directory,
      localOnly: true,
      language: (language ?? '').trim(),
      artist: (artist ?? '').trim(),
      searchQuery: searchQuery.trim().toLowerCase(),
    );
  }

  Future<List<Song>> loadAllSongs({required String directory}) async {
    final List<Song>? cachedSongs = _cachedSongsByDirectory[directory];
    if (cachedSongs != null) {
      return cachedSongs;
    }
    return _loadOrRestoreLocalSongs(directory);
  }

  Future<List<Song>> getSongsByIds({
    required String directory,
    required List<String> songIds,
  }) async {
    if (songIds.isEmpty) {
      return const <Song>[];
    }

    final List<Song> songs = await loadAllSongs(directory: directory);
    final Map<String, Song> songsById = <String, Song>{
      for (final Song song in songs) song.songId: song,
    };
    return songIds
        .map((String songId) => songsById[songId])
        .whereType<Song>()
        .toList(growable: false);
  }

  Future<Song?> getSongById({
    required String directory,
    required String songId,
  }) async {
    final List<Song> songs = await getSongsByIds(
      directory: directory,
      songIds: <String>[songId],
    );
    if (songs.isEmpty) {
      return null;
    }
    return songs.first;
  }

  Future<ArtistPage> queryArtists({
    required String directory,
    required int pageIndex,
    required int pageSize,
    String? language,
    String searchQuery = '',
  }) async {
    await _ensureLocalIndexLoaded(directory);
    return _mediaIndexStore.queryAggregateArtists(
      pageIndex: pageIndex,
      pageSize: pageSize,
      activeLocalRootId: directory,
      localOnly: true,
      language: (language ?? '').trim(),
      searchQuery: searchQuery.trim().toLowerCase(),
    );
  }

  Future<List<Song>> loadAggregatedSongs({String? localDirectory}) {
    return _mediaIndexStore.loadAggregateSongs(
      activeLocalRootId: localDirectory,
    );
  }

  Future<SongPage> queryAggregatedSongs({
    required int pageIndex,
    required int pageSize,
    String? localDirectory,
    String? language,
    String? artist,
    String searchQuery = '',
  }) {
    return _mediaIndexStore.queryAggregateSongs(
      pageIndex: pageIndex,
      pageSize: pageSize,
      activeLocalRootId: localDirectory,
      language: (language ?? '').trim(),
      artist: (artist ?? '').trim(),
      searchQuery: searchQuery.trim().toLowerCase(),
    );
  }

  Future<ArtistPage> queryAggregatedArtists({
    required int pageIndex,
    required int pageSize,
    String? localDirectory,
    String? language,
    String searchQuery = '',
  }) {
    return _mediaIndexStore.queryAggregateArtists(
      pageIndex: pageIndex,
      pageSize: pageSize,
      activeLocalRootId: localDirectory,
      language: (language ?? '').trim(),
      searchQuery: searchQuery.trim().toLowerCase(),
    );
  }

  Future<List<Song>> getAggregatedSongsByIds({
    required List<String> songIds,
    String? localDirectory,
  }) {
    return _mediaIndexStore.loadAggregateSongsByIds(
      aggregateSongIds: songIds,
      activeLocalRootId: localDirectory,
    );
  }

  Future<Song?> getAggregatedSongById({
    required String songId,
    String? localDirectory,
  }) async {
    final List<Song> songs = await getAggregatedSongsByIds(
      songIds: <String>[songId],
      localDirectory: localDirectory,
    );
    if (songs.isEmpty) {
      return null;
    }
    return songs.first;
  }

  Future<void> _ensureLocalIndexLoaded(String directory) async {
    if (_cachedSongsByDirectory.containsKey(directory)) {
      return;
    }
    final bool hasStoredSongs = await _mediaIndexStore.hasLocalSongs(
      sourceRootId: directory,
    );
    if (hasStoredSongs) {
      return;
    }
    await scanLibrary(directory);
  }

  Future<List<Song>> _loadOrRestoreLocalSongs(String directory) async {
    final List<Song>? cachedSongs = _cachedSongsByDirectory[directory];
    if (cachedSongs != null) {
      return cachedSongs;
    }
    final List<Song> storedSongs = await _mediaIndexStore.loadLocalSongs(
      sourceRootId: directory,
    );
    if (storedSongs.isNotEmpty) {
      _cachedSongsByDirectory[directory] = storedSongs;
      return storedSongs;
    }
    await scanLibrary(directory);
    return _cachedSongsByDirectory[directory] ?? const <Song>[];
  }

  Song _mapLibrarySong(LibrarySong song) {
    return Song(
      songId: buildAggregateSongId(title: song.title, artist: song.artist),
      sourceId: 'local',
      sourceSongId: song.sourceSongId,
      title: song.title,
      artist: song.artist,
      languages: song.languages,
      tags: song.tags,
      searchIndex: song.searchIndex,
      mediaPath: song.mediaPath,
    );
  }

  LibrarySong _mapIndexedAndroidLibrarySong(AndroidLibrarySong song) {
    final String title = song.title;
    final String artist = song.artist;
    final String safeExtension = song.extension.trim().isEmpty
        ? 'mp4'
        : song.extension.trim().toLowerCase();
    final String fallbackFileName = '$artist - $title.$safeExtension';
    final String fileName = song.fileName.trim().isEmpty
        ? fallbackFileName
        : song.fileName.trim();
    final ParsedSongMetadata? parsedFallback = song.languages.isEmpty
        ? const SongMetadataParser().parseFileName(fileName)
        : null;
    final List<String> languages = song.languages.isNotEmpty
        ? song.languages
        : parsedFallback!.languages;
    final List<String> tags = song.tags.isNotEmpty
        ? song.tags
        : (song.languages.isEmpty ? parsedFallback!.tags : const <String>[]);
    final String locator = song.mediaPath.trim().isNotEmpty
        ? song.mediaPath.trim()
        : '$artist/$fileName';
    final String raw =
        '$title $artist ${languages.join(' ')} ${tags.join(' ')} '
                '$fileName $safeExtension'
            .toLowerCase();
    return _IndexedAndroidLibrarySong(
      title: title,
      artist: artist,
      mediaPath: song.mediaPath,
      fileName: fileName,
      relativePath: fileName,
      fileSize: song.fileSize,
      modifiedAtMillis: song.modifiedAtMillis,
      sourceFingerprint: buildLocalMetadataFingerprint(
        locator: locator,
        fileSize: song.fileSize > 0 ? song.fileSize : null,
        modifiedAtMillis: song.modifiedAtMillis > 0
            ? song.modifiedAtMillis
            : null,
      ),
      extension: safeExtension,
      languages: languages,
      tags: tags,
      searchIndexOverride: raw,
    );
  }

  Future<int> _replaceLocalSongs({
    required String sourceRootId,
    required List<LibrarySong> songs,
  }) async {
    final int count = await _mediaIndexStore.replaceLocalSongs(
      sourceRootId: sourceRootId,
      songs: songs,
    );
    _cachedSongsByDirectory[sourceRootId] = songs
        .map(_mapLibrarySong)
        .toList(growable: false);
    return count;
  }

  bool _usesIndexedAndroidLibrary(String directory) {
    return !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android &&
        _androidStorageDataSource.isDocumentTreeUri(directory);
  }
}

class _IndexedAndroidLibrarySong extends LibrarySong {
  const _IndexedAndroidLibrarySong({
    required super.title,
    required super.artist,
    required super.mediaPath,
    required super.fileName,
    required super.relativePath,
    required super.fileSize,
    required super.modifiedAtMillis,
    required super.sourceFingerprint,
    required super.extension,
    required super.languages,
    required super.tags,
    required this.searchIndexOverride,
  });

  final String searchIndexOverride;

  @override
  String get searchIndex => searchIndexOverride;
}
