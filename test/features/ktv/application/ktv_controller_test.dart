import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ktv2/ktv2.dart';
import 'package:maimai_ktv/core/models/song.dart';
import 'package:maimai_ktv/features/ktv/application/download_manager_models.dart';
import 'package:maimai_ktv/features/ktv/application/ktv_controller.dart';
import 'package:maimai_ktv/features/ktv/application/ktv_state.dart';
import 'package:maimai_ktv/features/ktv/application/playable_song_resolver.dart';
import 'package:maimai_ktv/features/ktv/application/playback_session_store.dart';
import 'package:maimai_ktv/features/media_library/data/cloud/cloud_playback_cache.dart';
import 'package:maimai_ktv/features/media_library/data/cloud/cloud_song_download_service.dart';
import 'package:maimai_ktv/features/song_profile/data/song_profile_repository.dart';

import '../../../test_support/ktv_test_doubles.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> settleControllerRefresh() {
    return Future<void>.delayed(const Duration(milliseconds: 260));
  }

  group('KtvController', () {
    test(
      'completed song preserves pending downloads across session restoration',
      () async {
        final Song current = buildLocalSong(
          title: '当前',
          artist: '歌手',
          mediaPath: '/current.mp4',
        );
        final Song pending = buildRemoteSong(
          title: '等待',
          artist: '歌手',
          sourceId: 'webdav',
          sourceSongId: '/pending.mp4',
        );
        final player = _ClearingPlayerController();
        final store = MemoryPlaybackSessionStore(
          initialSession: PersistedPlaybackSession(
            queuedSongs: [current, pending],
            playbackProgress: 0,
            wasPlaying: true,
            audioOutputMode: AudioOutputMode.original,
          ),
        );
        final controller = KtvController(
          mediaLibraryRepository: createTestMediaLibraryRepository(),
          aggregatedLibraryRepository: FakeAggregatedLibraryRepository(),
          songProfileRepository: _FakeSongProfileRepository(),
          playerController: player,
          songDownloadServices: {
            'webdav': FakeCloudSongDownloadService(sourceId: 'webdav'),
          },
          downloadTaskStore: MemoryDownloadTaskStore(),
          playbackSessionStore: store,
        );
        addTearDown(controller.dispose);
        await controller.initialize();
        player.setState(
          const PlayerState(
            currentMediaPath: '/current.mp4',
            isPlaybackCompleted: true,
          ),
        );
        await pumpEventQueue();
        expect(controller.queuedSongs, [pending]);
        expect(player.hasMedia, isFalse);
        expect((await store.loadSession())!.queuedSongs, [pending]);
        await controller.restorePlaybackSessionIfNeeded(force: true);
        expect(controller.queuedSongs, [pending]);
        expect(player.hasMedia, isFalse);
        controller.removeQueuedSong(pending);
        await pumpEventQueue();
        expect(controller.queuedSongs, isEmpty);
      },
    );

    test(
      'downloaded path is used both for restoration and a new request',
      () async {
        final directory = await Directory.systemTemp.createTemp('ktv-offline-');
        addTearDown(() => directory.delete(recursive: true));
        final file = await File(
          '${directory.path}/song.mp4',
        ).writeAsString('media');
        final song = buildRemoteSong(
          title: '离线',
          artist: '歌手',
          sourceId: 'webdav',
          sourceSongId: '/offline.mp4',
        );
        final player = _ClearingPlayerController();
        final controller = KtvController(
          mediaLibraryRepository: createTestMediaLibraryRepository(),
          aggregatedLibraryRepository: FakeAggregatedLibraryRepository(),
          songProfileRepository: _FakeSongProfileRepository(),
          playerController: player,
          playableSongResolver: _OfflineResolver(),
          songDownloadServices: {
            'webdav': FakeCloudSongDownloadService(
              sourceId: 'webdav',
              downloadedSongs: [
                CloudDownloadedSongRecord(
                  sourceId: 'webdav',
                  sourceSongId: song.sourceSongId,
                  title: song.title,
                  artist: song.artist,
                  savedPath: file.path,
                  savedAtMillis: 1,
                ),
              ],
            ),
          },
          downloadTaskStore: MemoryDownloadTaskStore(),
          playbackSessionStore: MemoryPlaybackSessionStore(
            initialSession: PersistedPlaybackSession(
              queuedSongs: [song],
              playbackProgress: 0.25,
              wasPlaying: false,
              audioOutputMode: AudioOutputMode.accompaniment,
            ),
          ),
        );
        addTearDown(controller.dispose);
        await controller.initialize();
        expect(player.currentMediaPath, file.path);
        expect(player.isPlaying, isFalse);
        expect(player.audioOutputMode, AudioOutputMode.accompaniment);
        await controller.clearQueueAndPlayback();
        await controller.requestSong(song);
        expect(player.currentMediaPath, file.path);
        expect(player.isPlaying, isTrue);
      },
    );

    test(
      'startup restores cached songs and playback before remote refresh finishes',
      () async {
        final song = buildLocalSong(
          title: '缓存歌曲',
          artist: '歌手',
          mediaPath: '/cached.mp4',
        );
        final repository = _BlockedRefreshRepository(song);
        final player = FakePlayerController();
        final controller = KtvController(
          mediaLibraryRepository: createTestMediaLibraryRepository(
            savedDirectory: '/music',
          ),
          aggregatedLibraryRepository: repository,
          songProfileRepository: _FakeSongProfileRepository(),
          playerController: player,
          downloadTaskStore: MemoryDownloadTaskStore(),
          playbackSessionStore: MemoryPlaybackSessionStore(
            initialSession: PersistedPlaybackSession(
              queuedSongs: [song],
              playbackProgress: 0,
              wasPlaying: true,
              audioOutputMode: AudioOutputMode.original,
            ),
          ),
        );
        addTearDown(controller.dispose);
        await controller.initialize().timeout(const Duration(seconds: 2));
        expect(controller.librarySongs, [song]);
        expect(player.isPlaying, isTrue);
        expect(controller.isScanningLibrary, isTrue);
        repository.refresh.completeError(StateError('NAS offline'));
        await pumpEventQueue();
        expect(controller.librarySongs, [song]);
        expect(controller.libraryScanErrorMessage, contains('NAS offline'));
        expect(controller.isScanningLibrary, isFalse);
      },
    );

    test('scan failure preserves the last indexed songs', () async {
      final song = buildLocalSong(title: '已有歌曲', artist: '歌手');
      final repository = _BlockedRefreshRepository(song);
      final controller = KtvController(
        mediaLibraryRepository: createTestMediaLibraryRepository(),
        aggregatedLibraryRepository: repository,
        songProfileRepository: _FakeSongProfileRepository(),
        playerController: FakePlayerController(),
        downloadTaskStore: MemoryDownloadTaskStore(),
        playbackSessionStore: MemoryPlaybackSessionStore(),
      );
      addTearDown(controller.dispose);
      final scan = controller.scanLibrary('/music');
      repository.refresh.completeError(StateError('source unavailable'));
      expect(await scan, isFalse);
      expect(controller.librarySongs, [song]);
      expect(controller.libraryTotalCount, 1);
      expect(
        controller.libraryScanErrorMessage,
        contains('source unavailable'),
      );
    });

    test(
      'an older scan cannot overwrite the new directory or its loading state',
      () async {
        final repository = _ConcurrentRefreshRepository();
        final controller = KtvController(
          mediaLibraryRepository: createTestMediaLibraryRepository(),
          aggregatedLibraryRepository: repository,
          songProfileRepository: _FakeSongProfileRepository(),
          playerController: FakePlayerController(),
          downloadTaskStore: MemoryDownloadTaskStore(),
          playbackSessionStore: MemoryPlaybackSessionStore(),
        );
        addTearDown(controller.dispose);
        final oldScan = controller.scanLibrary('/old');
        final newScan = controller.scanLibrary('/new');
        repository.pending['/old']!.completeError(
          StateError('old source failed'),
        );
        expect(await oldScan, isFalse);
        expect(controller.scanDirectoryPath, '/new');
        expect(controller.libraryScanErrorMessage, isNull);
        expect(controller.isScanningLibrary, isTrue);
        repository.pending['/new']!.complete();
        expect(await newScan, isTrue);
        expect(controller.isScanningLibrary, isFalse);
      },
    );

    test(
      'background refresh can finish after the controller is disposed',
      () async {
        final repository = _BlockedRefreshRepository(
          buildLocalSong(title: '缓存', artist: '歌手'),
        );
        final controller = KtvController(
          mediaLibraryRepository: createTestMediaLibraryRepository(
            savedDirectory: '/music',
          ),
          aggregatedLibraryRepository: repository,
          songProfileRepository: _FakeSongProfileRepository(),
          playerController: FakePlayerController(),
          downloadTaskStore: MemoryDownloadTaskStore(),
          playbackSessionStore: MemoryPlaybackSessionStore(),
        );
        await controller.initialize();
        controller.dispose();
        repository.refresh.completeError(StateError('offline'));
        await pumpEventQueue();
      },
    );

    test('initialize restores saved local directory and loads songs', () async {
      final FakeMediaIndexStore mediaIndexStore = FakeMediaIndexStore(
        savedDirectory: '/music',
      );
      final KtvController controller = KtvController(
        mediaLibraryRepository: createTestMediaLibraryRepository(
          savedDirectory: '/music',
          accessibleDirectories: <String>{'/music'},
          mediaIndexStore: mediaIndexStore,
        ),
        aggregatedLibraryRepository: FakeAggregatedLibraryRepository(
          localSongsByDirectory: <String, List<Song>>{
            '/music': <Song>[buildLocalSong(title: '海阔天空', artist: 'Beyond')],
          },
        ),
        songProfileRepository: _FakeSongProfileRepository(),
        playerController: FakePlayerController(),
        downloadTaskStore: MemoryDownloadTaskStore(),
        playbackSessionStore: MemoryPlaybackSessionStore(),
      );
      addTearDown(controller.dispose);

      await controller.initialize();

      expect(controller.route, KtvRoute.home);
      expect(controller.scanDirectoryPath, '/music');
      expect(controller.libraryTotalCount, 1);
      expect(controller.librarySongs.single.title, '海阔天空');
      expect(controller.breadcrumbLabel, '主页');
      expect(controller.currentSubtitle, '已从本地目录加载 1 首歌曲。');
      expect(
        mediaIndexStore.configuredSources,
        contains((sourceType: 'local', sourceRootId: '/music')),
      );
    });

    test('scanLibrary resets filters and reloads local songs', () async {
      final KtvController controller = KtvController(
        mediaLibraryRepository: createTestMediaLibraryRepository(),
        aggregatedLibraryRepository: FakeAggregatedLibraryRepository(
          localSongsByDirectory: <String, List<Song>>{
            '/library': <Song>[
              buildLocalSong(
                title: 'Blue Sky',
                artist: 'Singer A',
                language: 'English',
              ),
              buildLocalSong(title: '青花瓷', artist: '周杰伦', language: '国语'),
            ],
          },
        ),
        songProfileRepository: _FakeSongProfileRepository(),
        playerController: FakePlayerController(),
        downloadTaskStore: MemoryDownloadTaskStore(),
        playbackSessionStore: MemoryPlaybackSessionStore(),
      );
      addTearDown(controller.dispose);

      controller.selectLanguage('English');
      controller.setSearchQuery('blue');

      final bool success = await controller.scanLibrary('/library');
      expect(success, isTrue);
      expect(controller.selectedLanguage, KtvController.allLanguagesLabel);
      expect(controller.searchQuery, isEmpty);
      expect(controller.libraryTotalCount, 2);

      controller.selectLanguage('国语');
      await settleControllerRefresh();
      expect(controller.librarySongs.single.title, '青花瓷');

      controller.setSearchQuery('周杰');
      await settleControllerRefresh();
      expect(controller.librarySongs.single.artist, '周杰伦');
    });

    test(
      'artist navigation updates breadcrumbs and goes back correctly',
      () async {
        final KtvController controller = KtvController(
          mediaLibraryRepository: createTestMediaLibraryRepository(),
          aggregatedLibraryRepository: FakeAggregatedLibraryRepository(
            aggregatedSongs: <Song>[
              buildRemoteSong(
                title: '青花瓷',
                artist: '周杰伦',
                sourceId: 'baidu_pan',
                sourceSongId: 'song-1',
              ),
              buildRemoteSong(
                title: '夜曲',
                artist: '周杰伦',
                sourceId: 'baidu_pan',
                sourceSongId: 'song-2',
              ),
              buildRemoteSong(
                title: '后来',
                artist: '刘若英',
                sourceId: 'baidu_pan',
                sourceSongId: 'song-3',
              ),
            ],
          ),
          songProfileRepository: _FakeSongProfileRepository(),
          playerController: FakePlayerController(),
          downloadTaskStore: MemoryDownloadTaskStore(),
          playbackSessionStore: MemoryPlaybackSessionStore(),
        );
        addTearDown(controller.dispose);

        controller.enterSongBook(mode: SongBookMode.artists);
        await settleControllerRefresh();

        expect(controller.route, KtvRoute.songBook);
        expect(controller.songBookMode, SongBookMode.artists);
        expect(controller.breadcrumbLabel, '主页 / 歌星');
        expect(
          controller.libraryArtists.map((artist) => artist.name),
          containsAll(<String>['周杰伦', '刘若英']),
        );

        await controller.selectArtist('周杰伦');

        expect(controller.songBookMode, SongBookMode.songs);
        expect(controller.selectedArtist, '周杰伦');
        expect(controller.breadcrumbLabel, '主页 / 歌星 / 周杰伦');
        expect(
          controller.librarySongs.map((song) => song.title),
          containsAll(<String>['青花瓷', '夜曲']),
        );

        expect(await controller.navigateBack(), isTrue);
        expect(controller.songBookMode, SongBookMode.artists);
        expect(controller.selectedArtist, isNull);
        expect(controller.breadcrumbLabel, '主页 / 歌星');

        expect(await controller.navigateBack(), isTrue);
        expect(controller.route, KtvRoute.home);
        expect(controller.breadcrumbLabel, '主页');
      },
    );

    test('aggregated song book works without a local directory', () async {
      final Song remoteSong = buildRemoteSong(
        title: '遥远的她',
        artist: '张学友',
        sourceId: '115',
        sourceSongId: '115-song-1',
      );
      final KtvController controller = KtvController(
        mediaLibraryRepository: createTestMediaLibraryRepository(
          hasConfiguredAggregatedSources: true,
        ),
        aggregatedLibraryRepository: FakeAggregatedLibraryRepository(
          aggregatedSongs: <Song>[remoteSong],
        ),
        songProfileRepository: _FakeSongProfileRepository(),
        playerController: FakePlayerController(),
        downloadTaskStore: MemoryDownloadTaskStore(),
        playbackSessionStore: MemoryPlaybackSessionStore(),
      );
      addTearDown(controller.dispose);

      controller.enterSongBook(mode: SongBookMode.songs);
      await settleControllerRefresh();

      expect(controller.scanDirectoryPath, isNull);
      expect(controller.libraryScope, LibraryScope.aggregated);
      expect(controller.librarySongs, <Song>[remoteSong]);
      expect(controller.libraryTotalCount, 1);
      expect(controller.currentSubtitle, '已从聚合曲库加载 1 首歌曲。');
    });

    test(
      'loadMoreLibraryItems appends fixed-size song batches through the last page',
      () async {
        const int pageSize = LibraryState.defaultPageSize;
        const int totalSongs = pageSize * 2 + 6;
        final List<Song> songs = List<Song>.generate(
          totalSongs,
          (int index) => buildRemoteSong(
            title: '歌曲 ${index.toString().padLeft(3, '0')}',
            artist: '歌手 ${index % 5}',
            sourceId: 'baidu_pan',
            sourceSongId: 'song-$index',
          ),
        );
        final KtvController controller = KtvController(
          mediaLibraryRepository: createTestMediaLibraryRepository(
            hasConfiguredAggregatedSources: true,
          ),
          aggregatedLibraryRepository: FakeAggregatedLibraryRepository(
            aggregatedSongs: songs,
          ),
          songProfileRepository: _FakeSongProfileRepository(),
          playerController: FakePlayerController(),
          downloadTaskStore: MemoryDownloadTaskStore(),
          playbackSessionStore: MemoryPlaybackSessionStore(),
        );
        addTearDown(controller.dispose);

        controller.enterSongBook(
          mode: SongBookMode.songs,
          scope: LibraryScope.aggregated,
        );
        await settleControllerRefresh();

        expect(controller.libraryPageSize, LibraryState.defaultPageSize);
        expect(controller.libraryPageIndex, 0);
        expect(controller.libraryTotalCount, totalSongs);
        expect(controller.librarySongs, hasLength(pageSize));
        expect(controller.hasMoreLibraryItems, isTrue);

        await controller.loadMoreLibraryItems();

        expect(controller.libraryPageIndex, 1);
        expect(controller.librarySongs, hasLength(pageSize * 2));
        expect(controller.hasMoreLibraryItems, isTrue);

        await controller.loadMoreLibraryItems();

        expect(controller.libraryPageIndex, 2);
        expect(controller.librarySongs, hasLength(totalSongs));
        expect(controller.hasMoreLibraryItems, isFalse);
        final List<String> loadedSongIds = controller.librarySongs
            .map((Song song) => song.songId)
            .toList(growable: false);
        expect(loadedSongIds.toSet(), hasLength(totalSongs));

        await controller.loadMoreLibraryItems();

        expect(controller.libraryPageIndex, 2);
        expect(
          controller.librarySongs.map((Song song) => song.songId),
          orderedEquals(loadedSongIds),
        );
      },
    );

    test('loadMoreLibraryItems preserves already loaded artists', () async {
      const int pageSize = LibraryState.defaultPageSize;
      const int totalArtists = pageSize + 8;
      final List<Song> songs = List<Song>.generate(
        totalArtists,
        (int index) => buildRemoteSong(
          title: '代表作 ${index.toString().padLeft(3, '0')}',
          artist: '歌手 ${index.toString().padLeft(3, '0')}',
          sourceId: 'baidu_pan',
          sourceSongId: 'artist-song-$index',
        ),
      );
      final KtvController controller = KtvController(
        mediaLibraryRepository: createTestMediaLibraryRepository(
          hasConfiguredAggregatedSources: true,
        ),
        aggregatedLibraryRepository: FakeAggregatedLibraryRepository(
          aggregatedSongs: songs,
        ),
        songProfileRepository: _FakeSongProfileRepository(),
        playerController: FakePlayerController(),
        downloadTaskStore: MemoryDownloadTaskStore(),
        playbackSessionStore: MemoryPlaybackSessionStore(),
      );
      addTearDown(controller.dispose);

      controller.enterSongBook(
        mode: SongBookMode.artists,
        scope: LibraryScope.aggregated,
      );
      await settleControllerRefresh();

      final List<String> firstBatch = controller.libraryArtists
          .map((artist) => artist.name)
          .toList(growable: false);
      expect(firstBatch, hasLength(LibraryState.defaultPageSize));
      expect(controller.hasMoreLibraryItems, isTrue);

      await controller.loadMoreLibraryItems();

      final List<String> allArtists = controller.libraryArtists
          .map((artist) => artist.name)
          .toList(growable: false);
      expect(allArtists, hasLength(totalArtists));
      expect(allArtists.take(firstBatch.length), orderedEquals(firstBatch));
      expect(allArtists.toSet(), hasLength(totalArtists));
      expect(controller.hasMoreLibraryItems, isFalse);
    });

    test(
      'favorite batches can advance past unresolved profile song IDs',
      () async {
        final Song validSong = buildRemoteSong(
          title: '仍然有效',
          artist: '测试歌手',
          sourceId: 'baidu_pan',
          sourceSongId: 'valid-song',
        );
        final _MutableSongProfileRepository profiles =
            _MutableSongProfileRepository(
              favoriteSongIds: <String>[
                ...List<String>.generate(
                  LibraryState.defaultPageSize,
                  (int index) => 'stale-$index',
                ),
                validSong.songId,
              ],
            );
        final KtvController controller = KtvController(
          mediaLibraryRepository: createTestMediaLibraryRepository(
            hasConfiguredAggregatedSources: true,
          ),
          aggregatedLibraryRepository: FakeAggregatedLibraryRepository(
            aggregatedSongs: <Song>[validSong],
          ),
          songProfileRepository: profiles,
          playerController: FakePlayerController(),
          downloadTaskStore: MemoryDownloadTaskStore(),
          playbackSessionStore: MemoryPlaybackSessionStore(),
        );
        addTearDown(controller.dispose);

        controller.enterFavoritesBook();
        await settleControllerRefresh();

        expect(controller.librarySongs, isEmpty);
        expect(controller.libraryPageIndex, 0);
        expect(controller.hasMoreLibraryItems, isTrue);

        await controller.loadMoreLibraryItems();

        expect(controller.librarySongs, <Song>[validSong]);
        expect(controller.libraryPageIndex, 1);
        expect(controller.hasMoreLibraryItems, isFalse);
      },
    );

    test(
      'favorite refresh preserves the loaded prefix after removal',
      () async {
        const int pageSize = LibraryState.defaultPageSize;
        const int totalSongs = pageSize * 2 + 6;
        final List<Song> songs = List<Song>.generate(
          totalSongs,
          (int index) => buildRemoteSong(
            title: '收藏歌曲 ${index.toString().padLeft(3, '0')}',
            artist: '测试歌手',
            sourceId: 'baidu_pan',
            sourceSongId: 'favorite-$index',
          ),
        );
        final _MutableSongProfileRepository profiles =
            _MutableSongProfileRepository(
              favoriteSongIds: songs.map((Song song) => song.songId).toList(),
            );
        final KtvController controller = KtvController(
          mediaLibraryRepository: createTestMediaLibraryRepository(
            hasConfiguredAggregatedSources: true,
          ),
          aggregatedLibraryRepository: FakeAggregatedLibraryRepository(
            aggregatedSongs: songs,
          ),
          songProfileRepository: profiles,
          playerController: FakePlayerController(),
          downloadTaskStore: MemoryDownloadTaskStore(),
          playbackSessionStore: MemoryPlaybackSessionStore(),
        );
        addTearDown(controller.dispose);

        controller.enterFavoritesBook();
        await settleControllerRefresh();
        await controller.loadMoreLibraryItems();

        expect(controller.libraryPageIndex, 1);
        expect(controller.librarySongs, hasLength(pageSize * 2));

        final Song removedSong = songs[10];
        final Song backfilledSong = songs[pageSize * 2];
        await controller.toggleFavorite(removedSong);

        expect(controller.libraryPageIndex, 1);
        expect(controller.libraryPageSize, LibraryState.defaultPageSize);
        expect(controller.librarySongs, hasLength(pageSize * 2));
        expect(controller.librarySongs, isNot(contains(removedSong)));
        expect(controller.librarySongs, contains(backfilledSong));
        expect(controller.libraryTotalCount, totalSongs - 1);
        expect(controller.hasMoreLibraryItems, isTrue);
      },
    );

    test(
      'resolveSongSelectionAction distinguishes queue, start, and resume',
      () async {
        final Song localSong = buildLocalSong(title: '本地歌曲', artist: '歌手甲');
        final Song downloadedRemoteSong = buildRemoteSong(
          title: '已下载云端歌曲',
          artist: '歌手乙',
          sourceId: 'baidu_pan',
          sourceSongId: 'remote-downloaded',
        );
        final Song pendingRemoteSong = buildRemoteSong(
          title: '待下载云端歌曲',
          artist: '歌手丙',
          sourceId: 'baidu_pan',
          sourceSongId: 'remote-pending',
        );
        final Song pausedRemoteSong = buildRemoteSong(
          title: '暂停云端歌曲',
          artist: '歌手丁',
          sourceId: 'baidu_pan',
          sourceSongId: 'remote-paused',
        );
        final KtvController controller = KtvController(
          mediaLibraryRepository: createTestMediaLibraryRepository(),
          aggregatedLibraryRepository: FakeAggregatedLibraryRepository(),
          songProfileRepository: _FakeSongProfileRepository(),
          playerController: FakePlayerController(),
          songDownloadServices: <String, FakeCloudSongDownloadService>{
            'baidu_pan': FakeCloudSongDownloadService(
              sourceId: 'baidu_pan',
              downloadedSongs: <CloudDownloadedSongRecord>[
                CloudDownloadedSongRecord(
                  sourceId: 'baidu_pan',
                  sourceSongId: downloadedRemoteSong.sourceSongId,
                  title: downloadedRemoteSong.title,
                  artist: downloadedRemoteSong.artist,
                  savedPath: '/tmp/downloaded.mp4',
                  savedAtMillis: 1,
                ),
              ],
            ),
          },
          downloadTaskStore: MemoryDownloadTaskStore(<DownloadingSongItem>[
            DownloadingSongItem(
              songId: pausedRemoteSong.songId,
              sourceId: pausedRemoteSong.sourceId,
              sourceSongId: pausedRemoteSong.sourceSongId,
              title: pausedRemoteSong.title,
              artist: pausedRemoteSong.artist,
              startedAtMillis: 1,
              updatedAtMillis: 2,
              status: DownloadTaskStatus.paused,
            ),
          ]),
          playbackSessionStore: MemoryPlaybackSessionStore(),
        );
        addTearDown(controller.dispose);

        await controller.initialize();

        expect(
          controller.resolveSongSelectionAction(localSong),
          SongSelectionAction.queue,
        );
        expect(
          controller.resolveSongSelectionAction(downloadedRemoteSong),
          SongSelectionAction.queue,
        );
        expect(
          controller.resolveSongSelectionAction(pendingRemoteSong),
          SongSelectionAction.startDownload,
        );
        expect(
          controller.resolveSongSelectionAction(pausedRemoteSong),
          SongSelectionAction.resumeDownload,
        );
      },
    );

    test(
      'limits concurrent downloads to maxConcurrentDownloads in FIFO order',
      () async {
        final _ControllableDownloadService downloader =
            _ControllableDownloadService(sourceId: 'webdav');
        final KtvController controller = KtvController(
          mediaLibraryRepository: createTestMediaLibraryRepository(),
          aggregatedLibraryRepository: FakeAggregatedLibraryRepository(),
          songProfileRepository: _FakeSongProfileRepository(),
          playerController: FakePlayerController(),
          songDownloadServices: <String, CloudSongDownloadService>{
            'webdav': downloader,
          },
          downloadTaskStore: MemoryDownloadTaskStore(),
          playbackSessionStore: MemoryPlaybackSessionStore(),
          maxConcurrentDownloads: 2,
        );
        addTearDown(controller.dispose);

        final Song song1 = buildRemoteSong(
          title: '歌曲1',
          artist: '歌手',
          sourceId: 'webdav',
          sourceSongId: '/song-1.mp4',
        );
        final Song song2 = buildRemoteSong(
          title: '歌曲2',
          artist: '歌手',
          sourceId: 'webdav',
          sourceSongId: '/song-2.mp4',
        );
        final Song song3 = buildRemoteSong(
          title: '歌曲3',
          artist: '歌手',
          sourceId: 'webdav',
          sourceSongId: '/song-3.mp4',
        );

        final Future<CloudSongDownloadResult> download1 = controller
            .downloadSongToLocal(song1);
        final Future<CloudSongDownloadResult> download2 = controller
            .downloadSongToLocal(song2);
        final Future<CloudSongDownloadResult> download3 = controller
            .downloadSongToLocal(song3);
        await pumpEventQueue();

        expect(downloader.startedSongIds, <String>[
          '/song-1.mp4',
          '/song-2.mp4',
        ]);
        expect(controller.findDownloadTaskForSong(song3)?.phaseLabel, '排队等待下载');

        downloader.complete('/song-1.mp4');
        await download1;
        await pumpEventQueue();

        expect(downloader.startedSongIds, <String>[
          '/song-1.mp4',
          '/song-2.mp4',
          '/song-3.mp4',
        ]);
        expect(
          controller.findDownloadTaskForSong(song3)?.phaseLabel,
          isNot('排队等待下载'),
        );

        downloader.complete('/song-2.mp4');
        downloader.complete('/song-3.mp4');
        await Future.wait<CloudSongDownloadResult>(
          <Future<CloudSongDownloadResult>>[download2, download3],
        );
        expect(controller.downloadingSongs, isEmpty);
        expect(controller.downloadedSongs, hasLength(3));
      },
    );

    test(
      'cancelling and pausing waiting downloads removes or pauses them cleanly',
      () async {
        final _ControllableDownloadService downloader =
            _ControllableDownloadService(sourceId: 'webdav');
        final KtvController controller = KtvController(
          mediaLibraryRepository: createTestMediaLibraryRepository(),
          aggregatedLibraryRepository: FakeAggregatedLibraryRepository(),
          songProfileRepository: _FakeSongProfileRepository(),
          playerController: FakePlayerController(),
          songDownloadServices: <String, CloudSongDownloadService>{
            'webdav': downloader,
          },
          downloadTaskStore: MemoryDownloadTaskStore(),
          playbackSessionStore: MemoryPlaybackSessionStore(),
          maxConcurrentDownloads: 1,
        );
        addTearDown(controller.dispose);

        final Song song1 = buildRemoteSong(
          title: '歌曲1',
          artist: '歌手',
          sourceId: 'webdav',
          sourceSongId: '/song-1.mp4',
        );
        final Song song2 = buildRemoteSong(
          title: '歌曲2',
          artist: '歌手',
          sourceId: 'webdav',
          sourceSongId: '/song-2.mp4',
        );
        final Song song3 = buildRemoteSong(
          title: '歌曲3',
          artist: '歌手',
          sourceId: 'webdav',
          sourceSongId: '/song-3.mp4',
        );

        final Future<CloudSongDownloadResult> download1 = controller
            .downloadSongToLocal(song1);
        final Future<CloudSongDownloadResult> download2 = controller
            .downloadSongToLocal(song2);
        final Future<CloudSongDownloadResult> download3 = controller
            .downloadSongToLocal(song3);
        await pumpEventQueue();

        final Future<Object?> download2Error = download2.then<Object?>(
          (_) => null,
          onError: (Object error) => error,
        );
        final Future<Object?> download3Error = download3.then<Object?>(
          (_) => null,
          onError: (Object error) => error,
        );

        controller.cancelDownload(
          sourceId: song2.sourceId,
          sourceSongId: song2.sourceSongId,
        );
        controller.pauseDownload(
          sourceId: song3.sourceId,
          sourceSongId: song3.sourceSongId,
        );

        expect(await download2Error, isA<CloudDownloadCancelledException>());
        expect(await download3Error, isA<CloudDownloadPausedException>());
        expect(controller.findDownloadTaskForSong(song2), isNull);
        expect(
          controller.findDownloadTaskForSong(song3)?.status,
          DownloadTaskStatus.paused,
        );
        expect(downloader.startedSongIds, <String>['/song-1.mp4']);
        expect(downloader.deletedPartialSongIds, <String>['/song-2.mp4']);

        downloader.complete('/song-1.mp4');
        await download1;
        await pumpEventQueue();
        expect(downloader.startedSongIds, <String>['/song-1.mp4']);
      },
    );

    test(
      'downloadProgressListenable notifies on progress ticks without notifying KtvController listeners',
      () async {
        final _ControllableDownloadService downloader =
            _ControllableDownloadService(sourceId: 'webdav');
        final KtvController controller = KtvController(
          mediaLibraryRepository: createTestMediaLibraryRepository(),
          aggregatedLibraryRepository: FakeAggregatedLibraryRepository(),
          songProfileRepository: _FakeSongProfileRepository(),
          playerController: FakePlayerController(),
          songDownloadServices: <String, CloudSongDownloadService>{
            'webdav': downloader,
          },
          downloadTaskStore: MemoryDownloadTaskStore(),
          playbackSessionStore: MemoryPlaybackSessionStore(),
        );
        addTearDown(controller.dispose);

        final Song song = buildRemoteSong(
          title: '进度歌曲',
          artist: '歌手',
          sourceId: 'webdav',
          sourceSongId: '/progress.mp4',
        );

        int mainNotifications = 0;
        int progressNotifications = 0;
        controller.addListener(() => mainNotifications += 1);
        controller.downloadProgressListenable.addListener(
          () => progressNotifications += 1,
        );

        final Future<CloudSongDownloadResult> download = controller
            .downloadSongToLocal(song);
        await pumpEventQueue();

        final int mainAfterStart = mainNotifications;
        final int progressAfterStart = progressNotifications;
        expect(mainAfterStart, greaterThan(0));
        expect(progressAfterStart, greaterThan(0));

        downloader.emitProgress(
          '/progress.mp4',
          const CloudDownloadProgress(phaseLabel: '下载中', value: 0.45),
        );
        await Future<void>.delayed(const Duration(milliseconds: 220));

        expect(mainNotifications, mainAfterStart);
        expect(progressNotifications, progressAfterStart + 1);
        expect(controller.downloadProgressForSong(song), closeTo(0.45, 0.001));

        downloader.complete('/progress.mp4');
        await download;
        expect(mainNotifications, greaterThan(mainAfterStart));
      },
    );
  });
}

class _FakeSongProfileRepository extends SongProfileRepository {
  @override
  Future<void> recordSongRequested({required Song song}) async {}

  @override
  Future<void> recordSongStarted({required Song song}) async {}

  @override
  Future<Set<String>> loadFavoriteSongIds(Iterable<String> songIds) async {
    return <String>{};
  }

  @override
  Future<void> close() async {}
}

class _MutableSongProfileRepository extends SongProfileRepository {
  _MutableSongProfileRepository({required List<String> favoriteSongIds})
    : _favoriteSongIds = Set<String>.of(favoriteSongIds);

  final Set<String> _favoriteSongIds;

  @override
  Future<bool> toggleFavorite({required Song song}) async {
    if (_favoriteSongIds.remove(song.songId)) {
      return false;
    }
    _favoriteSongIds.add(song.songId);
    return true;
  }

  @override
  Future<Set<String>> loadFavoriteSongIds(Iterable<String> songIds) async {
    return songIds.where(_favoriteSongIds.contains).toSet();
  }

  @override
  Future<List<String>> queryFavoriteSongIds({
    required int pageIndex,
    required int pageSize,
    String? language,
    String? artist,
    String searchQuery = '',
  }) async {
    final List<String> songIds = _favoriteSongIds.toList(growable: false);
    final int start = pageIndex * pageSize;
    if (start >= songIds.length) {
      return const <String>[];
    }
    final int end = (start + pageSize).clamp(0, songIds.length);
    return songIds.sublist(start, end);
  }

  @override
  Future<int> countFavoriteSongs({
    String? language,
    String? artist,
    String searchQuery = '',
  }) async {
    return _favoriteSongIds.length;
  }

  @override
  Future<void> close() async {}
}

class _ClearingPlayerController extends FakePlayerController {
  @override
  Future<void> clearMedia() async => setState(const PlayerState());
}

class _OfflineResolver implements PlayableSongResolver {
  @override
  Future<PlayableMediaResolution> resolve(Song song) async =>
      throw StateError('network unavailable');
}

class _BlockedRefreshRepository extends FakeAggregatedLibraryRepository {
  _BlockedRefreshRepository(Song song)
    : super(
        localSongsByDirectory: {
          '/music': [song],
        },
      );
  final Completer<void> refresh = Completer<void>();

  @override
  Future<void> refreshSources({String? localDirectory}) => refresh.future;
}

class _ConcurrentRefreshRepository extends FakeAggregatedLibraryRepository {
  final Map<String, Completer<void>> pending = {};

  @override
  Future<void> refreshSources({String? localDirectory}) {
    final completer = Completer<void>();
    pending[localDirectory!] = completer;
    return completer.future;
  }
}

class _ControllableDownloadService extends FakeCloudSongDownloadService {
  _ControllableDownloadService({required super.sourceId});

  final List<String> startedSongIds = <String>[];
  final List<String> deletedPartialSongIds = <String>[];
  final Map<String, Completer<CloudSongDownloadResult>> _completers =
      <String, Completer<CloudSongDownloadResult>>{};
  final Map<String, void Function(CloudDownloadProgress)> _progressCallbacks =
      <String, void Function(CloudDownloadProgress)>{};

  @override
  Future<CloudSongDownloadResult> downloadSong({
    required Song song,
    String? preferredDirectory,
    void Function(CloudDownloadProgress progress)? onProgress,
    CloudDownloadCancellationToken? cancellationToken,
  }) {
    startedSongIds.add(song.sourceSongId);
    final Completer<CloudSongDownloadResult> completer =
        Completer<CloudSongDownloadResult>();
    _completers[song.sourceSongId] = completer;
    if (onProgress != null) {
      _progressCallbacks[song.sourceSongId] = onProgress;
    }
    return completer.future;
  }

  void emitProgress(String sourceSongId, CloudDownloadProgress progress) {
    _progressCallbacks[sourceSongId]?.call(progress);
  }

  void complete(String sourceSongId) {
    _completers
        .remove(sourceSongId)
        ?.complete(
          CloudSongDownloadResult(
            savedPath: '/tmp$sourceSongId',
            usedPreferredDirectory: false,
          ),
        );
  }

  @override
  Future<void> deletePartialDownload({
    required Song song,
    String? preferredDirectory,
  }) async {
    deletedPartialSongIds.add(song.sourceSongId);
  }
}
