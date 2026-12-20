import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:maimai_ktv/core/models/artist.dart';
import 'package:maimai_ktv/core/models/artist_page.dart';
import 'package:maimai_ktv/core/models/song.dart';
import 'package:maimai_ktv/core/models/song_page.dart';
import 'package:maimai_ktv/features/ktv/application/ktv_state.dart';
import 'package:maimai_ktv/features/ktv/application/library_session.dart';
import 'package:maimai_ktv/features/song_profile/data/song_profile_repository.dart';

import '../../../test_support/ktv_test_doubles.dart';

void main() {
  test(
    'loadNextLibraryPage skips intermediate loading write on normal append and gates concurrency',
    () async {
      final List<Song> page0 = List<Song>.generate(
        2,
        (int index) => buildRemoteSong(
          title: 'Song $index',
          artist: 'Artist $index',
          sourceId: 'webdav',
          sourceSongId: 'song-$index',
        ),
      );
      final List<Song> page1 = List<Song>.generate(
        2,
        (int index) => buildRemoteSong(
          title: 'Song ${index + 2}',
          artist: 'Artist ${index + 2}',
          sourceId: 'webdav',
          sourceSongId: 'song-${index + 2}',
        ),
      );
      final _ControlledLibraryRepository repository =
          _ControlledLibraryRepository(pages: <int, List<Song>>{1: page1});
      KtvState state = KtvState(
        route: KtvRoute.songBook,
        songBookMode: SongBookMode.songs,
        library: LibraryState(
          scope: LibraryScope.aggregated,
          pageSongs: page0,
          totalCount: 4,
          pageIndex: 0,
          pageSize: 2,
        ),
      );
      final List<KtvState> writes = <KtvState>[];
      final LibrarySession session = LibrarySession(
        directoryRepository: createTestMediaLibraryRepository(
          hasConfiguredAggregatedSources: true,
        ),
        libraryRepository: repository,
        songProfileRepository: _EmptySongProfileRepository(),
        readState: () => state,
        writeState: (KtvState nextState) {
          writes.add(nextState);
          state = nextState;
        },
        allLanguagesLabel: '全部',
      );
      addTearDown(session.dispose);

      final Future<void> firstLoad = session.loadNextLibraryPage();
      final Future<void> duplicateLoad = session.loadNextLibraryPage();

      expect(writes, isEmpty);
      expect(repository.queryCalls, 1);

      repository.completePage(1, totalCount: 4);
      await Future.wait<void>(<Future<void>>[firstLoad, duplicateLoad]);

      expect(writes, hasLength(1));
      expect(writes.single.isLoadingLibraryPage, isFalse);
      expect(writes.single.libraryPageIndex, 1);
      expect(writes.single.libraryPageSongs, hasLength(4));
    },
  );

  test(
    'loadNextLibraryPage emits loading state when retrying after an error',
    () async {
      final List<Song> page0 = <Song>[
        buildRemoteSong(
          title: 'Song 0',
          artist: 'Artist 0',
          sourceId: 'webdav',
          sourceSongId: 'song-0',
        ),
      ];
      final List<Song> page1 = <Song>[
        buildRemoteSong(
          title: 'Song 1',
          artist: 'Artist 1',
          sourceId: 'webdav',
          sourceSongId: 'song-1',
        ),
      ];
      final _ControlledLibraryRepository repository =
          _ControlledLibraryRepository(pages: <int, List<Song>>{1: page1});
      KtvState state = KtvState(
        route: KtvRoute.songBook,
        songBookMode: SongBookMode.songs,
        library: LibraryState(
          scope: LibraryScope.aggregated,
          pageSongs: page0,
          totalCount: 2,
          pageIndex: 0,
          pageSize: 1,
          loadMoreErrorMessage: '加载更多歌曲失败',
        ),
      );
      final List<KtvState> writes = <KtvState>[];
      final LibrarySession session = LibrarySession(
        directoryRepository: createTestMediaLibraryRepository(
          hasConfiguredAggregatedSources: true,
        ),
        libraryRepository: repository,
        songProfileRepository: _EmptySongProfileRepository(),
        readState: () => state,
        writeState: (KtvState nextState) {
          writes.add(nextState);
          state = nextState;
        },
        allLanguagesLabel: '全部',
      );
      addTearDown(session.dispose);

      final Future<void> retry = session.loadNextLibraryPage();
      expect(writes, hasLength(1));
      expect(writes.single.isLoadingLibraryPage, isTrue);
      expect(writes.single.libraryLoadMoreErrorMessage, isNull);

      repository.completePage(1, totalCount: 2);
      await retry;

      expect(writes, hasLength(2));
      expect(writes.last.isLoadingLibraryPage, isFalse);
      expect(writes.last.libraryPageSongs, hasLength(2));
    },
  );

  test(
    'appending duplicate or empty songs and artists reuses existing list instances',
    () async {
      final Song song = buildRemoteSong(
        title: 'Song 0',
        artist: 'Artist 0',
        sourceId: 'webdav',
        sourceSongId: 'song-0',
      );
      final List<Song> initialSongs = List<Song>.unmodifiable(<Song>[song]);
      final _ControlledLibraryRepository songRepo =
          _ControlledLibraryRepository(
            pages: <int, List<Song>>{
              1: <Song>[song],
            },
          );
      KtvState songState = KtvState(
        route: KtvRoute.songBook,
        songBookMode: SongBookMode.songs,
        library: LibraryState(
          scope: LibraryScope.aggregated,
          pageSongs: initialSongs,
          totalCount: 2,
          pageIndex: 0,
          pageSize: 1,
        ),
      );
      final LibrarySession songSession = LibrarySession(
        directoryRepository: createTestMediaLibraryRepository(
          hasConfiguredAggregatedSources: true,
        ),
        libraryRepository: songRepo,
        songProfileRepository: _EmptySongProfileRepository(),
        readState: () => songState,
        writeState: (KtvState nextState) => songState = nextState,
        allLanguagesLabel: '全部',
      );
      addTearDown(songSession.dispose);

      final Future<void> songLoad = songSession.loadNextLibraryPage();
      songRepo.completePage(1, totalCount: 2);
      await songLoad;
      expect(identical(songState.libraryPageSongs, initialSongs), isTrue);

      final Artist artist = const Artist(
        name: 'Artist 0',
        songCount: 1,
        searchIndex: 'artist 0',
      );
      final List<Artist> initialArtists = List<Artist>.unmodifiable(<Artist>[
        artist,
      ]);
      final _ControlledLibraryRepository artistRepo =
          _ControlledLibraryRepository(
            artistPages: <int, List<Artist>>{1: const <Artist>[]},
          );
      KtvState artistState = KtvState(
        route: KtvRoute.songBook,
        songBookMode: SongBookMode.artists,
        library: LibraryState(
          scope: LibraryScope.aggregated,
          pageArtists: initialArtists,
          totalCount: 2,
          pageIndex: 0,
          pageSize: 1,
        ),
      );
      final LibrarySession artistSession = LibrarySession(
        directoryRepository: createTestMediaLibraryRepository(
          hasConfiguredAggregatedSources: true,
        ),
        libraryRepository: artistRepo,
        songProfileRepository: _EmptySongProfileRepository(),
        readState: () => artistState,
        writeState: (KtvState nextState) => artistState = nextState,
        allLanguagesLabel: '全部',
      );
      addTearDown(artistSession.dispose);

      final Future<void> artistLoad = artistSession.loadNextLibraryPage();
      artistRepo.completeArtistPage(1, totalCount: 2);
      await artistLoad;
      expect(identical(artistState.libraryPageArtists, initialArtists), isTrue);
    },
  );

  test(
    'incremental append preserves previous snapshot lengths, deduplicates, and resets on reload',
    () async {
      final Song s0 = buildRemoteSong(
        title: 'Song 0',
        artist: 'Artist 0',
        sourceId: 'webdav',
        sourceSongId: 's-0',
      );
      final Song s1 = buildRemoteSong(
        title: 'Song 1',
        artist: 'Artist 1',
        sourceId: 'webdav',
        sourceSongId: 's-1',
      );
      final Song s2 = buildRemoteSong(
        title: 'Song 2',
        artist: 'Artist 2',
        sourceId: 'webdav',
        sourceSongId: 's-2',
      );
      final Song s3 = buildRemoteSong(
        title: 'Song 3',
        artist: 'Artist 3',
        sourceId: 'webdav',
        sourceSongId: 's-3',
      );
      final Song s4 = buildRemoteSong(
        title: 'Song 4',
        artist: 'Artist 4',
        sourceId: 'webdav',
        sourceSongId: 's-4',
      );
      final _ControlledLibraryRepository repo = _ControlledLibraryRepository(
        pages: <int, List<Song>>{
          0: <Song>[s0, s1],
          1: <Song>[s1, s2],
          2: <Song>[s3],
        },
      );
      final _MutableFavoriteProfileRepository profiles =
          _MutableFavoriteProfileRepository(<String>{s0.songId, s3.songId});
      KtvState state = const KtvState(
        route: KtvRoute.songBook,
        songBookMode: SongBookMode.songs,
        library: LibraryState(scope: LibraryScope.aggregated, pageSize: 2),
      );
      final LibrarySession session = LibrarySession(
        directoryRepository: createTestMediaLibraryRepository(
          hasConfiguredAggregatedSources: true,
        ),
        libraryRepository: repo,
        songProfileRepository: profiles,
        readState: () => state,
        writeState: (KtvState nextState) => state = nextState,
        allLanguagesLabel: '全部',
      );
      addTearDown(session.dispose);

      // Page 0 (non-append).
      final Future<void> p0 = session.reloadLibraryPage(
        pageIndex: 0,
        pageSize: 2,
      );
      repo.completePage(0, totalCount: 5);
      await p0;
      final List<Song> snap0 = state.libraryPageSongs;
      final Set<String> fav0 = state.libraryFavoriteSongIds;
      expect(snap0, <Song>[s0, s1]);
      expect(fav0, <String>{s0.songId});

      // Page 1 (append with duplicate s1 and no new favorites).
      final Future<void> p1 = session.loadNextLibraryPage();
      repo.completePage(1, totalCount: 5);
      await p1;
      final List<Song> snap1 = state.libraryPageSongs;
      expect(snap1, <Song>[s0, s1, s2]);
      expect(snap0, hasLength(2));
      expect(() => snap0[2], throwsRangeError);
      expect(() => snap0.add(s3), throwsUnsupportedError);
      expect(identical(state.libraryFavoriteSongIds, fav0), isTrue);

      // Page 2 (append with new favorite s3).
      final Future<void> p2 = session.loadNextLibraryPage();
      repo.completePage(2, totalCount: 5);
      await p2;
      final List<Song> snap2 = state.libraryPageSongs;
      expect(snap2, <Song>[s0, s1, s2, s3]);
      expect(snap0, hasLength(2));
      expect(snap1, hasLength(3));
      expect(fav0, <String>{s0.songId});
      expect(state.libraryFavoriteSongIds, <String>{s0.songId, s3.songId});

      // Non-append reload resets cleanly without disturbing prior snapshots.
      repo.pages[0] = <Song>[s4];
      final Future<void> reload = session.reloadLibraryPage(
        pageIndex: 0,
        pageSize: 2,
      );
      repo.completePage(0, totalCount: 1);
      await reload;
      expect(state.libraryPageSongs, <Song>[s4]);
      expect(snap0, <Song>[s0, s1]);
      expect(snap1, <Song>[s0, s1, s2]);
      expect(snap2, <Song>[s0, s1, s2, s3]);

      // External replacement with same length resyncs cleanly on append.
      state = state.copyWith(
        libraryPageSongs: <Song>[s2],
        libraryTotalCount: 2,
        libraryPageSize: 1,
      );
      repo.pages[1] = <Song>[s3];
      final Future<void> resyncAppend = session.loadNextLibraryPage();
      repo.completePage(1, totalCount: 2);
      await resyncAppend;
      expect(state.libraryPageSongs, <Song>[s2, s3]);
    },
  );
}

class _ControlledLibraryRepository extends FakeAggregatedLibraryRepository {
  _ControlledLibraryRepository({
    this.pages = const <int, List<Song>>{},
    this.artistPages = const <int, List<Artist>>{},
  });

  final Map<int, List<Song>> pages;
  final Map<int, List<Artist>> artistPages;
  final Map<int, Completer<SongPage>> _songCompleters =
      <int, Completer<SongPage>>{};
  final Map<int, Completer<ArtistPage>> _artistCompleters =
      <int, Completer<ArtistPage>>{};
  int queryCalls = 0;

  @override
  Future<SongPage> querySongs({
    required LibraryScope scope,
    required int pageIndex,
    required int pageSize,
    String? localDirectory,
    String? language,
    String? artist,
    String searchQuery = '',
  }) {
    queryCalls += 1;
    final Completer<SongPage> completer = Completer<SongPage>();
    _songCompleters[pageIndex] = completer;
    return completer.future;
  }

  void completePage(int pageIndex, {required int totalCount}) {
    _songCompleters
        .remove(pageIndex)!
        .complete(
          SongPage(
            songs: pages[pageIndex] ?? const <Song>[],
            totalCount: totalCount,
            pageIndex: pageIndex,
            pageSize: pages[pageIndex]?.length ?? 1,
          ),
        );
  }

  @override
  Future<ArtistPage> queryArtists({
    required LibraryScope scope,
    required int pageIndex,
    required int pageSize,
    String? localDirectory,
    String? language,
    String searchQuery = '',
  }) {
    queryCalls += 1;
    final Completer<ArtistPage> completer = Completer<ArtistPage>();
    _artistCompleters[pageIndex] = completer;
    return completer.future;
  }

  void completeArtistPage(int pageIndex, {required int totalCount}) {
    _artistCompleters
        .remove(pageIndex)!
        .complete(
          ArtistPage(
            artists: artistPages[pageIndex] ?? const <Artist>[],
            totalCount: totalCount,
            pageIndex: pageIndex,
            pageSize: 1,
          ),
        );
  }
}

class _EmptySongProfileRepository extends SongProfileRepository {
  @override
  Future<Set<String>> loadFavoriteSongIds(Iterable<String> songIds) async {
    return const <String>{};
  }
}

class _MutableFavoriteProfileRepository extends SongProfileRepository {
  _MutableFavoriteProfileRepository(this._favoriteIds);

  final Set<String> _favoriteIds;

  @override
  Future<Set<String>> loadFavoriteSongIds(Iterable<String> songIds) async {
    return songIds.where(_favoriteIds.contains).toSet();
  }
}
