import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import '../../../core/models/artist.dart';
import '../../../core/models/artist_page.dart';
import '../../../core/models/song.dart';
import '../../../core/models/song_page.dart';
import '../../media_library/data/aggregated_library_repository.dart';
import '../../media_library/data/media_library_repository.dart';
import '../../song_profile/data/song_profile_repository.dart';
import 'ktv_state.dart';

typedef KtvStateReader = KtvState Function();
typedef KtvStateWriter = void Function(KtvState nextState);

class LibrarySession {
  LibrarySession({
    required MediaLibraryRepository directoryRepository,
    required AggregatedLibraryRepository libraryRepository,
    required SongProfileRepository songProfileRepository,
    required KtvStateReader readState,
    required KtvStateWriter writeState,
    required this.allLanguagesLabel,
  }) : _directoryRepository = directoryRepository,
       _libraryRepository = libraryRepository,
       _songProfileRepository = songProfileRepository,
       _readState = readState,
       _stateWriter = writeState;

  final MediaLibraryRepository _directoryRepository;
  final AggregatedLibraryRepository _libraryRepository;
  final SongProfileRepository _songProfileRepository;
  final KtvStateReader _readState;
  final KtvStateWriter _stateWriter;
  bool _disposed = false;

  void _writeState(KtvState state) {
    if (!_disposed) _stateWriter(state);
  }

  void dispose() {
    _disposed = true;
    _libraryQueryGeneration += 1;
    _activeAppendGeneration = null;
    _resetSongBuffer();
    _resetArtistBuffer();
    _resetFavoriteIdBuffer();
  }

  final String allLanguagesLabel;

  int _libraryQueryGeneration = 0;
  int _refreshGeneration = 0;
  int? _activeAppendGeneration;
  List<Song> _accumulatedSongs = <Song>[];
  Set<Song> _accumulatedSongSet = <Song>{};
  List<Song>? _lastEmittedSongs;
  List<Artist> _accumulatedArtists = <Artist>[];
  Set<String> _accumulatedArtistNames = <String>{};
  List<Artist>? _lastEmittedArtists;
  Set<String> _accumulatedFavoriteIds = <String>{};
  Set<String>? _lastEmittedFavoriteIds;

  bool _isCurrentRefresh(int generation, String? directory) =>
      !_disposed &&
      generation == _refreshGeneration &&
      _readState().scanDirectoryPath == directory;

  Future<void> restoreSavedDirectory() async {
    final String? savedDirectory = await _directoryRepository
        .loadSelectedDirectory();
    if (savedDirectory == null) {
      await _syncConfiguredSourceFlags(localDirectory: null);
      await reloadLibraryPage(pageIndex: 0);
      return;
    }

    final bool hasAccess = await _directoryRepository.ensureDirectoryAccess(
      savedDirectory,
    );
    if (!hasAccess) {
      await _directoryRepository.clearDirectoryAccess(path: savedDirectory);
      await _syncConfiguredSourceFlags(localDirectory: null);
      await reloadLibraryPage(pageIndex: 0);
      return;
    }

    await _directoryRepository.markSourceConfigured(
      sourceType: 'local',
      sourceRootId: savedDirectory,
    );
    _writeState(
      _readState().copyWith(
        scanDirectoryPath: savedDirectory,
        hasConfiguredAggregatedSources: true,
      ),
    );
    await reloadLibraryPage(pageIndex: 0);
  }

  Future<void> handleSelectedDirectory(String directory) async {
    await _directoryRepository.markSourceConfigured(
      sourceType: 'local',
      sourceRootId: directory,
    );
    _writeState(
      _readState().copyWith(
        scanDirectoryPath: directory,
        hasConfiguredAggregatedSources: true,
      ),
    );
    await _directoryRepository.saveSelectedDirectory(directory);
    await scanLibrary(directory);
  }

  Future<bool> scanLibrary(String directory) async {
    if (_disposed) return false;
    final int generation = ++_refreshGeneration;
    _writeState(
      _readState().copyWith(
        scanDirectoryPath: directory,
        hasConfiguredAggregatedSources: true,
        isScanningLibrary: true,
        libraryScanErrorMessage: null,
        selectedLanguage: allLanguagesLabel,
        searchQuery: '',
        libraryPageIndex: 0,
      ),
    );

    try {
      await _refreshSourcesAndRetainIndex(directory, generation);
      if (!_isCurrentRefresh(generation, directory)) return false;
      await reloadLibraryPage(pageIndex: 0, clearErrorMessage: true);
      return true;
    } catch (error) {
      if (!_isCurrentRefresh(generation, directory)) return false;
      _writeState(
        _readState().copyWith(libraryScanErrorMessage: '刷新数据源失败：$error'),
      );
      return false;
    } finally {
      if (_isCurrentRefresh(generation, directory)) {
        _writeState(_readState().copyWith(isScanningLibrary: false));
      }
    }
  }

  Future<void> loadNextLibraryPage() {
    final KtvState state = _readState();
    if (state.route != KtvRoute.songBook ||
        state.isLoadingLibraryPage ||
        _activeAppendGeneration != null ||
        !state.hasMoreLibraryItems) {
      return Future<void>.value();
    }
    return reloadLibraryPage(
      pageIndex: state.libraryPageIndex + 1,
      pageSize: state.libraryPageSize,
      append: true,
    );
  }

  Future<void> refreshLoadedLibraryItems() {
    final KtvState state = _readState();
    final int retainedPageIndex = state.libraryPageIndex;
    final int retainedPageSize = state.libraryPageSize;
    return reloadLibraryPage(
      pageIndex: 0,
      pageSize: retainedPageSize * (retainedPageIndex + 1),
      retainedPageIndex: retainedPageIndex,
      retainedPageSize: retainedPageSize,
    );
  }

  Future<void> refreshLibraryIndexInBackground(String directory) async {
    if (_disposed || _readState().scanDirectoryPath != directory) {
      return;
    }
    final int generation = ++_refreshGeneration;
    _writeState(
      _readState().copyWith(
        isScanningLibrary: true,
        libraryScanErrorMessage: null,
      ),
    );
    try {
      await _refreshSourcesAndRetainIndex(directory, generation);
      if (!_isCurrentRefresh(generation, directory)) {
        return;
      }
      await reloadLibraryPage(
        pageIndex: 0,
        pageSize: _readState().libraryPageSize,
        clearErrorMessage: true,
      );
    } catch (error) {
      if (!_isCurrentRefresh(generation, directory)) {
        return;
      }
      _writeState(
        _readState().copyWith(libraryScanErrorMessage: '后台刷新本地目录失败：$error'),
      );
    } finally {
      if (_isCurrentRefresh(generation, directory)) {
        _writeState(_readState().copyWith(isScanningLibrary: false));
      }
    }
  }

  Future<void> refreshConfiguredSources() async {
    if (_disposed) return;
    final int generation = ++_refreshGeneration;
    final KtvState state = _readState();
    final String? directory = state.scanDirectoryPath;
    _writeState(
      state.copyWith(isScanningLibrary: true, libraryScanErrorMessage: null),
    );
    try {
      await _refreshSourcesAndRetainIndex(directory, generation);
      if (!_isCurrentRefresh(generation, directory)) return;
      await _syncConfiguredSourceFlags(localDirectory: directory);
      if (!_isCurrentRefresh(generation, directory)) return;
      await reloadLibraryPage(
        pageIndex: 0,
        pageSize: state.libraryPageSize,
        clearErrorMessage: true,
      );
    } catch (error) {
      if (!_isCurrentRefresh(generation, directory)) return;
      _writeState(
        _readState().copyWith(libraryScanErrorMessage: '刷新数据源失败：$error'),
      );
    } finally {
      if (_isCurrentRefresh(generation, directory)) {
        _writeState(_readState().copyWith(isScanningLibrary: false));
      }
    }
  }

  // Reload the last successful index even when one or more sources fail.
  Future<void> _refreshSourcesAndRetainIndex(
    String? directory,
    int generation,
  ) async {
    try {
      await _libraryRepository.refreshSources(localDirectory: directory);
    } catch (_) {
      if (_isCurrentRefresh(generation, directory)) {
        await reloadLibraryPage(pageIndex: 0);
      }
      rethrow;
    }
  }

  Future<void> reloadLibraryPage({
    int? pageIndex,
    int? pageSize,
    bool clearErrorMessage = false,
    bool append = false,
    int? retainedPageIndex,
    int? retainedPageSize,
  }) async {
    if (_disposed) return;
    final KtvState state = _readState();
    final String? directory = state.scanDirectoryPath;
    final bool requiresLocalDirectory =
        state.libraryScope == LibraryScope.localOnly;
    if (requiresLocalDirectory && directory == null) {
      _resetSongBuffer();
      _resetArtistBuffer();
      _resetFavoriteIdBuffer();
      _writeState(
        state.copyWith(
          libraryPageSongs: const <Song>[],
          libraryPageArtists: const <Artist>[],
          libraryFavoriteSongIds: const <String>{},
          libraryTotalCount: 0,
          libraryPageIndex: 0,
          isLoadingLibraryPage: false,
          libraryLoadMoreErrorMessage: null,
        ),
      );
      return;
    }

    final int targetPageSize = math.max(1, pageSize ?? state.libraryPageSize);
    final int targetPageIndex = math.max(
      0,
      pageIndex ?? state.libraryPageIndex,
    );
    final int loadingPageIndex = math.max(
      0,
      retainedPageIndex ?? (append ? state.libraryPageIndex : targetPageIndex),
    );
    final int resultPageIndex = math.max(
      0,
      retainedPageIndex ?? targetPageIndex,
    );
    final int resultPageSize = math.max(1, retainedPageSize ?? targetPageSize);
    final int generation = ++_libraryQueryGeneration;
    _activeAppendGeneration = append ? generation : null;

    final bool shouldEmitLoadingState =
        !append ||
        state.libraryLoadMoreErrorMessage != null ||
        state.libraryPageSize != resultPageSize ||
        (clearErrorMessage && state.libraryScanErrorMessage != null);
    if (shouldEmitLoadingState) {
      _writeState(
        state.copyWith(
          isLoadingLibraryPage: true,
          libraryPageIndex: loadingPageIndex,
          libraryPageSize: resultPageSize,
          libraryLoadMoreErrorMessage: null,
          libraryScanErrorMessage: clearErrorMessage
              ? null
              : state.libraryScanErrorMessage,
        ),
      );
    }

    try {
      final KtvState currentState = _readState();
      final String? language =
          currentState.selectedLanguage == allLanguagesLabel
          ? null
          : currentState.selectedLanguage;
      final String searchQuery = currentState.searchQuery;
      if (currentState.songBookMode == SongBookMode.artists &&
          currentState.selectedArtist == null) {
        await _loadArtistPage(
          generation: generation,
          directory: directory,
          scope: currentState.libraryScope,
          language: language,
          searchQuery: searchQuery,
          pageIndex: targetPageIndex,
          pageSize: targetPageSize,
          clearErrorMessage: clearErrorMessage,
          append: append,
          resultPageIndex: resultPageIndex,
          resultPageSize: resultPageSize,
        );
        return;
      }

      if (currentState.songBookMode == SongBookMode.favorites) {
        await _loadFavoritePage(
          generation: generation,
          directory: directory,
          language: language,
          artist: currentState.selectedArtist,
          searchQuery: searchQuery,
          pageIndex: targetPageIndex,
          pageSize: targetPageSize,
          clearErrorMessage: clearErrorMessage,
          append: append,
          resultPageIndex: resultPageIndex,
          resultPageSize: resultPageSize,
        );
        return;
      }

      if (currentState.songBookMode == SongBookMode.frequent) {
        await _loadFrequentPage(
          generation: generation,
          directory: directory,
          language: language,
          artist: currentState.selectedArtist,
          searchQuery: searchQuery,
          pageIndex: targetPageIndex,
          pageSize: targetPageSize,
          clearErrorMessage: clearErrorMessage,
          append: append,
          resultPageIndex: resultPageIndex,
          resultPageSize: resultPageSize,
        );
        return;
      }

      await _loadSongPage(
        generation: generation,
        directory: directory,
        scope: currentState.libraryScope,
        language: language,
        artist: currentState.selectedArtist,
        searchQuery: searchQuery,
        pageIndex: targetPageIndex,
        pageSize: targetPageSize,
        clearErrorMessage: clearErrorMessage,
        append: append,
        resultPageIndex: resultPageIndex,
        resultPageSize: resultPageSize,
      );
    } catch (error) {
      if (generation != _libraryQueryGeneration) {
        return;
      }
      final KtvState currentState = _readState();
      if (!append) {
        _resetSongBuffer();
        _resetArtistBuffer();
        _resetFavoriteIdBuffer();
      }
      _writeState(
        append
            ? currentState.copyWith(
                isLoadingLibraryPage: false,
                libraryLoadMoreErrorMessage: '加载更多歌曲失败：$error',
              )
            : currentState.copyWith(
                libraryPageSongs: const <Song>[],
                libraryPageArtists: const <Artist>[],
                libraryFavoriteSongIds: const <String>{},
                libraryTotalCount: 0,
                isLoadingLibraryPage: false,
                libraryScanErrorMessage: '加载歌曲列表失败：$error',
                libraryLoadMoreErrorMessage: null,
              ),
      );
    } finally {
      if (_activeAppendGeneration == generation) {
        _activeAppendGeneration = null;
      }
    }
  }

  Future<void> _loadArtistPage({
    required int generation,
    required String? directory,
    required LibraryScope scope,
    required String? language,
    required String searchQuery,
    required int pageIndex,
    required int pageSize,
    required bool clearErrorMessage,
    required bool append,
    required int resultPageIndex,
    required int resultPageSize,
  }) async {
    final ArtistPage page = await _libraryRepository.queryArtists(
      scope: scope,
      pageIndex: pageIndex,
      pageSize: pageSize,
      localDirectory: directory,
      language: language,
      searchQuery: searchQuery,
    );
    if (generation != _libraryQueryGeneration) {
      return;
    }

    final int totalPages = page.totalPages;
    if (page.totalCount > 0 && pageIndex >= totalPages) {
      if (append) {
        _writeState(
          _readState().copyWith(
            libraryTotalCount: page.totalCount,
            isLoadingLibraryPage: false,
            libraryLoadMoreErrorMessage: null,
          ),
        );
        return;
      }
      await reloadLibraryPage(
        pageIndex: totalPages - 1,
        pageSize: pageSize,
        clearErrorMessage: clearErrorMessage,
      );
      return;
    }

    final KtvState currentState = _readState();
    _resetSongBuffer();
    _resetFavoriteIdBuffer();
    _writeState(
      currentState.copyWith(
        libraryPageSongs: const <Song>[],
        libraryPageArtists: append
            ? _appendArtists(currentState.libraryPageArtists, page.artists)
            : _replaceArtists(page.artists),
        libraryFavoriteSongIds: const <String>{},
        hasConfiguredAggregatedSources:
            currentState.hasConfiguredAggregatedSources || page.totalCount > 0,
        libraryTotalCount: page.totalCount,
        libraryPageIndex: resultPageIndex,
        libraryPageSize: resultPageSize,
        isLoadingLibraryPage: false,
        libraryLoadMoreErrorMessage: null,
        libraryScanErrorMessage: clearErrorMessage
            ? null
            : currentState.libraryScanErrorMessage,
      ),
    );
  }

  Future<void> _loadSongPage({
    required int generation,
    required String? directory,
    required LibraryScope scope,
    required String? language,
    required String? artist,
    required String searchQuery,
    required int pageIndex,
    required int pageSize,
    required bool clearErrorMessage,
    required bool append,
    required int resultPageIndex,
    required int resultPageSize,
  }) async {
    final SongPage page = await _libraryRepository.querySongs(
      scope: scope,
      pageIndex: pageIndex,
      pageSize: pageSize,
      localDirectory: directory,
      language: language,
      artist: artist,
      searchQuery: searchQuery,
    );
    if (generation != _libraryQueryGeneration) {
      return;
    }

    final int totalPages = page.totalPages;
    if (page.totalCount > 0 && pageIndex >= totalPages) {
      if (append) {
        _writeState(
          _readState().copyWith(
            libraryTotalCount: page.totalCount,
            isLoadingLibraryPage: false,
            libraryLoadMoreErrorMessage: null,
          ),
        );
        return;
      }
      await reloadLibraryPage(
        pageIndex: totalPages - 1,
        pageSize: pageSize,
        clearErrorMessage: clearErrorMessage,
      );
      return;
    }

    final Set<String> favoriteSongIds = await _songProfileRepository
        .loadFavoriteSongIds(page.songs.map((Song song) => song.songId));
    if (generation != _libraryQueryGeneration) {
      return;
    }

    final KtvState currentState = _readState();
    _resetArtistBuffer();
    _writeState(
      currentState.copyWith(
        libraryPageSongs: append
            ? _appendSongs(currentState.libraryPageSongs, page.songs)
            : _replaceSongs(page.songs),
        libraryPageArtists: const <Artist>[],
        libraryFavoriteSongIds: append
            ? _appendFavoriteIds(
                currentState.libraryFavoriteSongIds,
                favoriteSongIds,
              )
            : _replaceFavoriteIds(favoriteSongIds),
        hasConfiguredAggregatedSources:
            currentState.hasConfiguredAggregatedSources || page.totalCount > 0,
        libraryTotalCount: page.totalCount,
        libraryPageIndex: resultPageIndex,
        libraryPageSize: resultPageSize,
        isLoadingLibraryPage: false,
        libraryLoadMoreErrorMessage: null,
        libraryScanErrorMessage: clearErrorMessage
            ? null
            : currentState.libraryScanErrorMessage,
      ),
    );
  }

  Future<void> _loadFavoritePage({
    required int generation,
    required String? directory,
    required String? language,
    required String? artist,
    required String searchQuery,
    required int pageIndex,
    required int pageSize,
    required bool clearErrorMessage,
    required bool append,
    required int resultPageIndex,
    required int resultPageSize,
  }) async {
    final List<String> favoriteSongIds = await _songProfileRepository
        .queryFavoriteSongIds(
          pageIndex: pageIndex,
          pageSize: pageSize,
          language: language,
          artist: artist,
          searchQuery: searchQuery,
        );
    if (generation != _libraryQueryGeneration) {
      return;
    }

    final List<Song> songs = await _libraryRepository.getSongsByIds(
      songIds: favoriteSongIds,
      localDirectory: directory,
    );
    if (generation != _libraryQueryGeneration) {
      return;
    }

    final int totalCount = await _songProfileRepository.countFavoriteSongs(
      language: language,
      artist: artist,
      searchQuery: searchQuery,
    );
    if (generation != _libraryQueryGeneration) {
      return;
    }

    final KtvState currentState = _readState();
    _resetArtistBuffer();
    _writeState(
      currentState.copyWith(
        libraryPageSongs: append
            ? _appendSongs(currentState.libraryPageSongs, songs)
            : _replaceSongs(songs),
        libraryPageArtists: const <Artist>[],
        libraryFavoriteSongIds: append
            ? _appendFavoriteIds(
                currentState.libraryFavoriteSongIds,
                favoriteSongIds,
              )
            : _replaceFavoriteIds(favoriteSongIds),
        hasConfiguredAggregatedSources:
            currentState.hasConfiguredAggregatedSources || songs.isNotEmpty,
        libraryTotalCount: totalCount,
        libraryPageIndex: resultPageIndex,
        libraryPageSize: resultPageSize,
        isLoadingLibraryPage: false,
        libraryLoadMoreErrorMessage: null,
        libraryScanErrorMessage: clearErrorMessage
            ? null
            : currentState.libraryScanErrorMessage,
      ),
    );
  }

  Future<void> _loadFrequentPage({
    required int generation,
    required String? directory,
    required String? language,
    required String? artist,
    required String searchQuery,
    required int pageIndex,
    required int pageSize,
    required bool clearErrorMessage,
    required bool append,
    required int resultPageIndex,
    required int resultPageSize,
  }) async {
    final List<String> songIds = await _songProfileRepository
        .queryFrequentSongIds(
          pageIndex: pageIndex,
          pageSize: pageSize,
          language: language,
          artist: artist,
          searchQuery: searchQuery,
        );
    if (generation != _libraryQueryGeneration) {
      return;
    }

    final List<Song> songs = await _libraryRepository.getSongsByIds(
      songIds: songIds,
      localDirectory: directory,
    );
    if (generation != _libraryQueryGeneration) {
      return;
    }

    final Set<String> favoriteSongIds = await _songProfileRepository
        .loadFavoriteSongIds(songIds);
    if (generation != _libraryQueryGeneration) {
      return;
    }

    final int totalCount = await _songProfileRepository.countFrequentSongs(
      language: language,
      artist: artist,
      searchQuery: searchQuery,
    );
    if (generation != _libraryQueryGeneration) {
      return;
    }

    final KtvState currentState = _readState();
    _resetArtistBuffer();
    _writeState(
      currentState.copyWith(
        libraryPageSongs: append
            ? _appendSongs(currentState.libraryPageSongs, songs)
            : _replaceSongs(songs),
        libraryPageArtists: const <Artist>[],
        libraryFavoriteSongIds: append
            ? _appendFavoriteIds(
                currentState.libraryFavoriteSongIds,
                favoriteSongIds,
              )
            : _replaceFavoriteIds(favoriteSongIds),
        hasConfiguredAggregatedSources:
            currentState.hasConfiguredAggregatedSources || songs.isNotEmpty,
        libraryTotalCount: totalCount,
        libraryPageIndex: resultPageIndex,
        libraryPageSize: resultPageSize,
        isLoadingLibraryPage: false,
        libraryLoadMoreErrorMessage: null,
        libraryScanErrorMessage: clearErrorMessage
            ? null
            : currentState.libraryScanErrorMessage,
      ),
    );
  }

  void _resetSongBuffer() {
    _accumulatedSongs = <Song>[];
    _accumulatedSongSet = <Song>{};
    _lastEmittedSongs = null;
  }

  void _resetArtistBuffer() {
    _accumulatedArtists = <Artist>[];
    _accumulatedArtistNames = <String>{};
    _lastEmittedArtists = null;
  }

  void _resetFavoriteIdBuffer() {
    _accumulatedFavoriteIds = <String>{};
    _lastEmittedFavoriteIds = null;
  }

  List<Song> _replaceSongs(List<Song> songs) {
    if (songs.isEmpty) {
      _resetSongBuffer();
      _lastEmittedSongs = const <Song>[];
      return const <Song>[];
    }
    final List<Song> backing = List<Song>.of(songs);
    _accumulatedSongs = backing;
    _accumulatedSongSet = Set<Song>.of(backing);
    final List<Song> snapshot = _FrozenLengthListView<Song>(
      backing,
      backing.length,
    );
    _lastEmittedSongs = snapshot;
    return snapshot;
  }

  List<Song> _appendSongs(List<Song> currentSongs, Iterable<Song> nextPage) {
    if (!identical(currentSongs, _lastEmittedSongs) ||
        currentSongs.length != _accumulatedSongs.length) {
      _accumulatedSongs = List<Song>.of(currentSongs);
      _accumulatedSongSet = Set<Song>.of(currentSongs);
      _lastEmittedSongs = currentSongs;
    }
    bool added = false;
    for (final Song song in nextPage) {
      if (_accumulatedSongSet.add(song)) {
        _accumulatedSongs.add(song);
        added = true;
      }
    }
    if (!added) {
      return _lastEmittedSongs!;
    }
    final List<Song> snapshot = _FrozenLengthListView<Song>(
      _accumulatedSongs,
      _accumulatedSongs.length,
    );
    _lastEmittedSongs = snapshot;
    return snapshot;
  }

  List<Artist> _replaceArtists(List<Artist> artists) {
    if (artists.isEmpty) {
      _resetArtistBuffer();
      _lastEmittedArtists = const <Artist>[];
      return const <Artist>[];
    }
    final List<Artist> backing = List<Artist>.of(artists);
    _accumulatedArtists = backing;
    _accumulatedArtistNames = <String>{
      for (final Artist artist in backing) artist.name,
    };
    final List<Artist> snapshot = _FrozenLengthListView<Artist>(
      backing,
      backing.length,
    );
    _lastEmittedArtists = snapshot;
    return snapshot;
  }

  List<Artist> _appendArtists(
    List<Artist> currentArtists,
    Iterable<Artist> nextPage,
  ) {
    if (!identical(currentArtists, _lastEmittedArtists) ||
        currentArtists.length != _accumulatedArtists.length) {
      _accumulatedArtists = List<Artist>.of(currentArtists);
      _accumulatedArtistNames = <String>{
        for (final Artist artist in currentArtists) artist.name,
      };
      _lastEmittedArtists = currentArtists;
    }
    bool added = false;
    for (final Artist artist in nextPage) {
      if (_accumulatedArtistNames.add(artist.name)) {
        _accumulatedArtists.add(artist);
        added = true;
      }
    }
    if (!added) {
      return _lastEmittedArtists!;
    }
    final List<Artist> snapshot = _FrozenLengthListView<Artist>(
      _accumulatedArtists,
      _accumulatedArtists.length,
    );
    _lastEmittedArtists = snapshot;
    return snapshot;
  }

  Set<String> _replaceFavoriteIds(Iterable<String> nextIds) {
    final Set<String> seeded = Set<String>.of(nextIds);
    _accumulatedFavoriteIds = seeded;
    final Set<String> snapshot = seeded.isEmpty
        ? const <String>{}
        : Set<String>.unmodifiable(seeded);
    _lastEmittedFavoriteIds = snapshot;
    return snapshot;
  }

  Set<String> _appendFavoriteIds(
    Set<String> currentIds,
    Iterable<String> nextPage,
  ) {
    if (!identical(currentIds, _lastEmittedFavoriteIds)) {
      _accumulatedFavoriteIds = Set<String>.of(currentIds);
      _lastEmittedFavoriteIds = currentIds;
    }
    bool added = false;
    for (final String id in nextPage) {
      if (_accumulatedFavoriteIds.add(id)) {
        added = true;
      }
    }
    if (!added) {
      return _lastEmittedFavoriteIds!;
    }
    final Set<String> snapshot = Set<String>.unmodifiable(
      _accumulatedFavoriteIds,
    );
    _lastEmittedFavoriteIds = snapshot;
    return snapshot;
  }

  Future<void> _syncConfiguredSourceFlags({
    required String? localDirectory,
  }) async {
    final bool hasConfiguredAggregatedSources = await _directoryRepository
        .hasConfiguredAggregatedSources(localDirectory: localDirectory);
    _writeState(
      _readState().copyWith(
        hasConfiguredAggregatedSources: hasConfiguredAggregatedSources,
      ),
    );
  }
}

class _FrozenLengthListView<E> extends ListBase<E> {
  _FrozenLengthListView(this._backing, this._length)
    : assert(_length >= 0 && _length <= _backing.length);

  final List<E> _backing;
  final int _length;

  @override
  int get length => _length;

  @override
  set length(int newLength) {
    throw UnsupportedError('Cannot modify an unmodifiable list');
  }

  @override
  E operator [](int index) {
    RangeError.checkValidIndex(index, this, 'index', _length);
    return _backing[index];
  }

  @override
  void operator []=(int index, E value) {
    throw UnsupportedError('Cannot modify an unmodifiable list');
  }
}
