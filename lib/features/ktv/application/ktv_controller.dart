import 'dart:async';
import 'dart:collection';
import 'package:flutter/foundation.dart';
import 'package:ktv2/ktv2.dart';

import '../../../core/async/serial_task_queue.dart';
import '../../../core/models/artist.dart';
import '../../../core/models/song.dart';
import '../../media_library/data/aggregated_library_repository.dart';
import '../../media_library/data/baidu_pan/baidu_pan_song_download_service.dart';
import '../../media_library/data/cloud/cloud_song_download_service.dart';
import '../../media_library/data/local_song_source_adapter.dart';
import '../../media_library/data/media_library_repository.dart';
import '../../song_profile/data/song_profile_repository.dart';
import 'download_manager_models.dart';
import 'download_session.dart';
import 'download_task_store.dart';
import 'library_session.dart';
import 'navigation_history.dart';
import 'playback_session_store.dart';
import 'playback_queue_manager.dart';
import 'playable_song_resolver.dart';
import 'ktv_state.dart';

export 'ktv_state.dart' show KtvRoute, SongBookMode, LibraryScope, KtvState;

enum SongSelectionAction { queue, startDownload, resumeDownload, downloading }

class KtvController extends ChangeNotifier {
  KtvController({
    MediaLibraryRepository? mediaLibraryRepository,
    AggregatedLibraryRepository? aggregatedLibraryRepository,
    SongProfileRepository? songProfileRepository,
    PlayerController? playerController,
    PlayableSongResolver? playableSongResolver,
    BaiduPanSongDownloadService? baiduPanSongDownloadService,
    Map<String, CloudSongDownloadService>? songDownloadServices,
    DownloadTaskStore? downloadTaskStore,
    PlaybackSessionStore? playbackSessionStore,
    int maxConcurrentDownloads = 2,
  }) : _mediaLibraryRepository =
           mediaLibraryRepository ?? MediaLibraryRepository(),
       _songProfileRepository =
           songProfileRepository ?? SongProfileRepository(),
       playerController = playerController ?? createPlayerController(),
       _playableSongResolver =
           playableSongResolver ?? const DefaultPlayableSongResolver(),
       _playbackSessionStore = playbackSessionStore ?? PlaybackSessionStore() {
    _aggregatedLibraryRepository =
        aggregatedLibraryRepository ??
        DefaultAggregatedLibraryRepository(
          mediaLibraryRepository: _mediaLibraryRepository,
          localSource: LocalSongSourceAdapter(
            repository: _mediaLibraryRepository,
          ),
        );
    _downloadSession = DownloadSession(
      songDownloadServices: _resolveSongDownloadServices(
        playableSongResolver: playableSongResolver,
        baiduPanSongDownloadService: baiduPanSongDownloadService,
        songDownloadServices: songDownloadServices,
      ),
      downloadTaskStore: downloadTaskStore ?? DownloadTaskStore(),
      maxConcurrentDownloads: maxConcurrentDownloads,
      readPreferredDirectory: () => _state.scanDirectoryPath,
      onTasksChanged: () {
        if (!_disposed) {
          notifyListeners();
          _libraryContentNotifier.emit();
        }
      },
      onPreferredDirectoryDownloadSaved: (String directory) {
        unawaited(_librarySession.refreshLibraryIndexInBackground(directory));
      },
      onSongDownloaded: _handleSongDownloaded,
    );
    this.playerController.addListener(_handlePlayerControllerChanged);
  }

  static const String allLanguagesLabel = '全部';
  static const Duration _searchRefreshDebounce = Duration(milliseconds: 180);

  static BaiduPanSongDownloadService? _createDefaultDownloadService(
    PlayableSongResolver? resolver,
  ) {
    if (resolver is! DefaultPlayableSongResolver) {
      return null;
    }
    final playbackCache = resolver.baiduPanPlaybackCache;
    if (playbackCache == null) {
      return null;
    }
    return BaiduPanSongDownloadService(playbackCache: playbackCache);
  }

  static Map<String, CloudSongDownloadService> _resolveSongDownloadServices({
    required PlayableSongResolver? playableSongResolver,
    required BaiduPanSongDownloadService? baiduPanSongDownloadService,
    required Map<String, CloudSongDownloadService>? songDownloadServices,
  }) {
    final Map<String, CloudSongDownloadService> resolvedServices =
        <String, CloudSongDownloadService>{...?songDownloadServices};
    final BaiduPanSongDownloadService? baiduService =
        baiduPanSongDownloadService ??
        _createDefaultDownloadService(playableSongResolver);
    if (baiduService != null) {
      resolvedServices[baiduService.sourceId] = baiduService;
    }
    return Map<String, CloudSongDownloadService>.unmodifiable(resolvedServices);
  }

  final MediaLibraryRepository _mediaLibraryRepository;
  late final AggregatedLibraryRepository _aggregatedLibraryRepository;
  final SongProfileRepository _songProfileRepository;
  final PlayerController playerController;
  final PlayableSongResolver _playableSongResolver;
  final PlaybackSessionStore _playbackSessionStore;
  late final DownloadSession _downloadSession;
  late final PlayableSongResolver _downloadedFirstResolver =
      DownloadedFirstSongResolver(
        downloadedPathForSong: (Song song) =>
            _downloadSession.downloadedPathForSong(song),
        fallback: _playableSongResolver,
      );
  late final PlaybackQueueManager _playbackQueueManager = PlaybackQueueManager(
    playerController: playerController,
    playableSongResolver: _downloadedFirstResolver,
    isActive: () => !_disposed,
  );
  late final LibrarySession _librarySession = LibrarySession(
    directoryRepository: _mediaLibraryRepository,
    libraryRepository: _aggregatedLibraryRepository,
    songProfileRepository: _songProfileRepository,
    readState: () => _state,
    writeState: _setState,
    allLanguagesLabel: allLanguagesLabel,
  );
  final NavigationHistory _navigationHistory = NavigationHistory();

  KtvState _state = const KtvState();
  late String _lastBreadcrumbLabel = _navigationHistory.breadcrumbLabel;
  final _SignalNotifier _shellLayoutNotifier = _SignalNotifier();
  final _SignalNotifier _libraryContentNotifier = _SignalNotifier();
  final _SignalNotifier _filterHeaderNotifier = _SignalNotifier();
  bool _didInitialize = false;
  bool _disposed = false;
  final SerialTaskQueue _playbackOperations = SerialTaskQueue();
  bool _isForeground = true;
  bool _hasReadyDownload = false;

  Future<void> _schedulePlayback(Future<void> Function() operation) {
    return _playbackOperations.run(() async {
      if (_disposed) return;
      await operation();
    });
  }

  void setPlaybackForeground(bool foreground) {
    _isForeground = foreground;
    if (foreground && _hasReadyDownload) _scheduleReadyDownload();
  }

  void _scheduleReadyDownload() {
    unawaited(
      _schedulePlayback(_startReadyDownload).catchError((Object error) {
        // The completed file remains downloaded even when playback cannot start.
        debugPrint('Failed to start downloaded queue item: $error');
      }),
    );
  }

  Future<void> _startReadyDownload() async {
    if (!_isForeground || !_hasReadyDownload) return;
    final queue = _normalizeQueuedSongs(_state.queuedSongs);
    _setState(_state.copyWith(queuedSongs: queue));
    _hasReadyDownload = false;
    if (!playerController.hasMedia &&
        queue.isNotEmpty &&
        isSongPlayable(queue.first)) {
      final nextQueue = await _playbackQueueManager.requestSong(
        queue,
        queue.first,
        canStartPlayback: () => _isForeground && !_disposed,
      );
      if (_disposed) return;
      if (!_isForeground && !playerController.hasMedia) {
        _hasReadyDownload = true;
      }
      _setState(_state.copyWith(queuedSongs: nextQueue));
      await _recordSongStartedIfPlaying(queue.first);
    }
    await _persistPlaybackSession();
  }

  Future<void> _recordSongStartedIfPlaying(Song song) async {
    if (!_disposed &&
        playerController.isPlaying &&
        playerController.playbackError == null) {
      await _recordSongStarted(song);
    }
  }

  Timer? _pendingSearchRefresh;
  bool _lastPlaybackCompleted = false;
  bool _isHandlingPlaybackCompletion = false;

  MediaLibraryRepository get mediaLibraryRepository => _mediaLibraryRepository;
  KtvState get state => _state;
  Listenable get downloadProgressListenable =>
      _downloadSession.downloadProgressListenable;
  Listenable get shellLayoutListenable => _shellLayoutNotifier;
  Listenable get libraryContentListenable => _libraryContentNotifier;
  Listenable get filterHeaderListenable => _filterHeaderNotifier;

  KtvRoute get route => _state.route;
  SongBookMode get songBookMode => _state.songBookMode;
  LibraryScope get libraryScope => _state.libraryScope;
  String get selectedLanguage => _state.selectedLanguage;
  String? get selectedArtist => _state.selectedArtist;
  String get searchQuery => _state.searchQuery;
  String? get libraryScanErrorMessage => _state.libraryScanErrorMessage;
  String? get scanDirectoryPath => _state.scanDirectoryPath;
  bool get isScanningLibrary => _state.isScanningLibrary;
  bool get isLoadingLibraryPage => _state.isLoadingLibraryPage;
  bool get hasMoreLibraryItems => _state.hasMoreLibraryItems;
  bool get hasConfiguredDirectory => _state.hasConfiguredDirectory;
  bool get hasConfiguredAggregatedSources =>
      _state.hasConfiguredAggregatedSources;
  bool get canNavigateBack => _navigationHistory.canNavigateBack;
  List<Song> get queuedSongs => UnmodifiableListView<Song>(_state.queuedSongs);
  List<Song> get librarySongs =>
      UnmodifiableListView<Song>(_state.libraryPageSongs);
  List<Artist> get libraryArtists =>
      UnmodifiableListView<Artist>(_state.libraryPageArtists);
  Set<String> get favoriteSongIds =>
      UnmodifiableSetView<String>(_state.libraryFavoriteSongIds);
  Set<String> get downloadingSongIds => _downloadSession.downloadingSongIds;
  double? downloadProgressForSong(Song song) =>
      _downloadSession.downloadProgressForSong(song);
  Map<String, double> get downloadingSongProgressByKey =>
      _downloadSession.downloadingSongProgressByKey;
  Map<String, DownloadTaskStatus> get downloadTaskStatusByKey =>
      _downloadSession.downloadTaskStatusByKey;
  Set<String> get downloadedSongKeys => _downloadSession.downloadedSongKeys;
  Set<String> get downloadableSourceIds =>
      _downloadSession.downloadableSourceIds;
  List<DownloadingSongItem> get downloadingSongs =>
      _downloadSession.downloadingSongs;
  List<DownloadedSongItem> get downloadedSongs =>
      _downloadSession.downloadedSongs;

  List<Song> get filteredSongs => librarySongs;
  int get libraryTotalCount => _state.libraryTotalCount;
  int get libraryPageIndex => _state.libraryPageIndex;
  int get libraryPageSize => _state.libraryPageSize;
  int get libraryTotalPages => _state.libraryTotalPages;
  String? get libraryLoadMoreErrorMessage => _state.libraryLoadMoreErrorMessage;
  List<Song> get filteredQueuedSongs => _state.filteredQueuedSongs();

  String get currentTitle => _state.currentTitle;

  String get currentSubtitle => _state.currentSubtitle;

  bool get hasNextPlayableQueuedSong {
    final Iterable<Song> tailQueue = _state.queuedSongs.skip(
      playerController.hasMedia ? 1 : 0,
    );
    return tailQueue.any(isSongPlayable);
  }

  String get breadcrumbLabel => _navigationHistory.breadcrumbLabel;

  Future<void> initialize() async {
    if (_didInitialize) {
      return;
    }
    _didInitialize = true;
    await _librarySession.restoreSavedDirectory();
    await _downloadSession.initialize();
    if (_disposed) return;
    await restorePlaybackSessionIfNeeded(force: true);
    if (_disposed) return;
    if (_downloadSession.hasDownloadServices) {
      notifyListeners();
      _libraryContentNotifier.emit();
    }
    unawaited(_clearExpiredPlaybackCaches());
    unawaited(_librarySession.refreshConfiguredSources());
  }

  Future<void> _clearExpiredPlaybackCaches() async {
    if (_playableSongResolver case final CachePrunableSongResolver prunable) {
      try {
        await prunable.clearExpiredCaches();
      } catch (error) {
        debugPrint('Failed to prune expired playback caches: $error');
      }
    }
  }

  void setSearchQuery(String query) {
    if (_state.searchQuery == query) {
      return;
    }
    _setState(_state.copyWith(searchQuery: query));
    _scheduleLibraryRefresh(resetPage: true);
  }

  void enterSongBook({
    SongBookMode mode = SongBookMode.songs,
    LibraryScope? scope,
  }) {
    if (!_navigationHistory.enterSongBook(mode: mode, scope: scope)) {
      return;
    }
    _applyNavigationState(_navigationHistory.current);
    unawaited(_librarySession.reloadLibraryPage(pageIndex: 0));
  }

  void enterFavoritesBook() {
    enterSongBook(mode: SongBookMode.favorites);
  }

  void enterFrequentBook() {
    enterSongBook(mode: SongBookMode.frequent);
  }

  void enterQueueList() {
    if (!_navigationHistory.enterQueueList(
      songBookMode: _state.songBookMode,
      libraryScope: _state.libraryScope,
      selectedArtist: _state.selectedArtist,
    )) {
      return;
    }
    _applyNavigationState(_navigationHistory.current);
  }

  void returnHome() {
    if (!_navigationHistory.returnHome()) {
      return;
    }
    _applyNavigationState(_navigationHistory.current);
  }

  Future<void> selectArtist(String artist) async {
    if (!_navigationHistory.selectArtist(artist)) {
      return;
    }
    _applyNavigationState(_navigationHistory.current);
    await _librarySession.reloadLibraryPage(pageIndex: 0);
  }

  Future<bool> returnFromSelectedArtist() async {
    if (!canNavigateBack) {
      return false;
    }
    return navigateBack();
  }

  Future<bool> navigateBack() async {
    final NavigationDestination? target = _navigationHistory.navigateBack();
    if (target == null) {
      return false;
    }
    _applyNavigationState(target);
    if (target.route == KtvRoute.home) {
      return true;
    }
    await _librarySession.reloadLibraryPage(pageIndex: 0);
    return true;
  }

  void selectLanguage(String language) {
    if (_state.selectedLanguage == language) {
      return;
    }
    _setState(_state.copyWith(selectedLanguage: language));
    unawaited(_librarySession.reloadLibraryPage(pageIndex: 0));
  }

  Future<void> handleSelectedDirectory(String directory) async {
    await _librarySession.handleSelectedDirectory(directory);
  }

  Future<bool> scanLibrary(String directory) async {
    _pendingSearchRefresh?.cancel();
    return _librarySession.scanLibrary(directory);
  }

  Future<void> refreshConfiguredSources() {
    _pendingSearchRefresh?.cancel();
    return _librarySession.refreshConfiguredSources();
  }

  Future<void> loadMoreLibraryItems() {
    return _librarySession.loadNextLibraryPage();
  }

  SongSelectionAction resolveSongSelectionAction(Song song) {
    if (!supportsDownload(song) || isSongDownloaded(song)) {
      return SongSelectionAction.queue;
    }
    final DownloadingSongItem? task = findDownloadTaskForSong(song);
    if (task == null) {
      return SongSelectionAction.startDownload;
    }
    if (task.isDownloading) {
      return SongSelectionAction.downloading;
    }
    return SongSelectionAction.resumeDownload;
  }

  Future<void> requestSong(Song song) =>
      _schedulePlayback(() => _requestSong(song));

  Future<void> enqueuePendingSong(Song song) =>
      _schedulePlayback(() => _enqueuePendingSong(song));

  Future<void> skipCurrentSong() => _schedulePlayback(_skipCurrentSong);

  Future<void> clearQueueAndPlayback() =>
      _schedulePlayback(_clearQueueAndPlayback);

  Future<void> persistPlaybackSession({List<Song>? queuedSongs}) =>
      _schedulePlayback(
        () => _persistPlaybackSession(queuedSongs: queuedSongs),
      );

  Future<void> restorePlaybackSessionIfNeeded({bool force = false}) =>
      _schedulePlayback(() => _restorePlaybackSessionIfNeeded(force: force));

  Future<void> _requestSong(Song song) async {
    if (!isSongPlayable(song)) {
      await _enqueuePendingSong(song);
      return;
    }
    final bool startsPlaybackImmediately =
        !(_state.queuedSongs.isNotEmpty && playerController.hasMedia);
    await _recordSongRequested(song);
    if (_disposed) return;
    final List<Song> normalizedQueue = _normalizeQueuedSongs(
      _state.queuedSongs,
    );
    final List<Song> nextQueue = startsPlaybackImmediately
        ? await _playbackQueueManager.requestSong(normalizedQueue, song)
        : _insertPlayableSong(normalizedQueue, song);
    if (_disposed) return;
    _setState(_state.copyWith(queuedSongs: nextQueue));
    if (startsPlaybackImmediately) {
      await _recordSongStartedIfPlaying(song);
    }
    await _persistPlaybackSession();
    await _reloadSongProfileDrivenPageIfNeeded();
  }

  Future<void> _enqueuePendingSong(Song song) async {
    final List<Song> nextQueue = _normalizeQueuedSongs(_state.queuedSongs);
    if (nextQueue.contains(song)) {
      return;
    }
    await _recordSongRequested(song);
    if (_disposed) return;
    nextQueue.add(song);
    _setState(_state.copyWith(queuedSongs: nextQueue));
    await _persistPlaybackSession();
    await _reloadSongProfileDrivenPageIfNeeded();
  }

  Future<CloudSongDownloadResult> downloadSongToLocal(Song song) =>
      _downloadSession.downloadSongToLocal(song);

  Future<CloudSongDownloadResult> resumeDownload({
    required String sourceId,
    required String sourceSongId,
    Song? song,
  }) => _downloadSession.resumeDownload(
    sourceId: sourceId,
    sourceSongId: sourceSongId,
    song: song,
  );

  void pauseDownload({
    required String sourceId,
    required String sourceSongId,
  }) => _downloadSession.pauseDownload(
    sourceId: sourceId,
    sourceSongId: sourceSongId,
  );

  void cancelDownload({
    required String sourceId,
    required String sourceSongId,
  }) => _downloadSession.cancelDownload(
    sourceId: sourceId,
    sourceSongId: sourceSongId,
  );

  Future<void> deleteDownloadedSong({
    required String sourceId,
    required String sourceSongId,
  }) => _schedulePlayback(() async {
    final String downloadKey = DownloadSession.buildDownloadKey(
      sourceId: sourceId,
      sourceSongId: sourceSongId,
    );
    if (playerController.hasMedia &&
        ((_state.queuedSongs.isNotEmpty &&
                buildDownloadKeyForSong(_state.queuedSongs.first) ==
                    downloadKey) ||
            _downloadSession.downloadedPathForKey(downloadKey) ==
                playerController.currentMediaPath)) {
      throw StateError('歌曲正在播放或暂停中，请切歌或停止播放后再删除下载');
    }
    await _downloadSession.deleteDownloadedSong(
      sourceId: sourceId,
      sourceSongId: sourceSongId,
    );
  });

  Future<void> prioritizeQueuedSong(Song song) => _schedulePlayback(() async {
    final List<Song> nextQueue = _normalizeQueuedSongs(
      _playbackQueueManager.prioritizeQueuedSong(_state.queuedSongs, song),
    );
    _setState(_state.copyWith(queuedSongs: nextQueue));
    await _persistPlaybackSession();
  });

  Future<void> removeQueuedSong(Song song) => _schedulePlayback(() async {
    final List<Song> nextQueue = _normalizeQueuedSongs(
      _playbackQueueManager.removeQueuedSong(_state.queuedSongs, song),
    );
    _setState(_state.copyWith(queuedSongs: nextQueue));
    await _persistPlaybackSession();
  });

  Future<void> togglePlayback() => _schedulePlayback(() async {
    if (playerController.hasMedia) await playerController.togglePlayback();
  });

  Future<void> toggleAudioMode() => _schedulePlayback(() async {
    if (playerController.hasMedia) {
      await playerController.toggleAudioOutputMode();
    }
  });

  Future<void> restartPlayback() => _schedulePlayback(() async {
    if (!playerController.hasMedia) return;
    await playerController.seekToProgress(0);
    if (!playerController.isPlaying) await playerController.togglePlayback();
  });

  Future<void> _skipCurrentSong() async {
    final hadMedia = playerController.hasMedia;
    final List<Song> normalizedQueue = _normalizeQueuedSongs(
      _state.queuedSongs,
    );
    final List<Song> nextQueue = await _playbackQueueManager.skipCurrentSong(
      normalizedQueue,
      canPlaySong: isSongPlayable,
    );
    if (_disposed) return;
    if (_sameQueue(nextQueue, normalizedQueue) &&
        (hadMedia || !playerController.hasMedia)) {
      return;
    }
    if (nextQueue.isNotEmpty) {
      await _recordSongStartedIfPlaying(nextQueue.first);
    }
    _setState(_state.copyWith(queuedSongs: nextQueue));
    await _persistPlaybackSession();
    await _reloadSongProfileDrivenPageIfNeeded();
  }

  Future<void> toggleFavorite(Song song) async {
    final bool isFavorite = await _songProfileRepository.toggleFavorite(
      song: song,
    );
    if (_disposed) return;
    final Set<String> nextFavoriteSongIds = _state.libraryFavoriteSongIds
        .toSet();
    if (isFavorite) {
      nextFavoriteSongIds.add(song.songId);
    } else {
      nextFavoriteSongIds.remove(song.songId);
    }
    _setState(
      _state.copyWith(
        libraryFavoriteSongIds: Set<String>.unmodifiable(nextFavoriteSongIds),
      ),
    );

    if (_state.songBookMode == SongBookMode.favorites) {
      await _librarySession.refreshLoadedLibraryItems();
    }
  }

  Future<void> stopPlayback() =>
      _schedulePlayback(_playbackQueueManager.stopPlayback);

  Future<void> preparePlaybackForBackground({
    required bool shouldStopPlayback,
  }) => _schedulePlayback(() async {
    await _persistPlaybackSession();
    if (shouldStopPlayback) await _playbackQueueManager.stopPlayback();
  });

  Future<void> _clearQueueAndPlayback() async {
    _hasReadyDownload = false;
    _setState(_state.copyWith(queuedSongs: const <Song>[]));
    await _playbackSessionStore.clearSession();
    await playerController.clearMedia();
  }

  Future<void> _persistPlaybackSession({List<Song>? queuedSongs}) async {
    final List<Song> normalizedQueue = _normalizeQueuedSongs(
      queuedSongs ?? _state.queuedSongs,
    );
    if (normalizedQueue.isEmpty) {
      await _playbackSessionStore.clearSession();
      return;
    }
    await _playbackSessionStore.saveSession(
      PersistedPlaybackSession(
        queuedSongs: normalizedQueue,
        playbackProgress: playerController.hasMedia
            ? playerController.playbackProgress.clamp(0.0, 1.0).toDouble()
            : 0,
        wasPlaying: playerController.isPlaying,
        audioOutputMode: playerController.audioOutputMode,
      ),
    );
  }

  Future<void> _restorePlaybackSessionIfNeeded({bool force = false}) async {
    final PersistedPlaybackSession? session = await _playbackSessionStore
        .loadSession();
    if (session == null) {
      return;
    }
    if (_disposed) return;
    final List<Song> restoredQueue = _normalizeQueuedSongs(session.queuedSongs);
    if (restoredQueue.isEmpty) {
      await _playbackSessionStore.clearSession();
      return;
    }
    if (!force &&
        _sameQueue(restoredQueue, _state.queuedSongs) &&
        playerController.hasMedia) {
      return;
    }

    _setState(_state.copyWith(queuedSongs: restoredQueue));
    final Song currentSong = restoredQueue.first;
    if (!isSongPlayable(currentSong)) {
      return;
    }

    try {
      final PlayableMediaResolution media = await _downloadedFirstResolver
          .resolve(currentSong);
      if (_disposed) return;
      await playerController.openMedia(
        MediaSource(path: media.localPath, displayName: media.displayName),
      );
      if (_disposed) return;
      final double progress = session.playbackProgress.clamp(0.0, 1.0);
      if (progress > 0) {
        await playerController.seekToProgress(progress >= 1 ? 0.999 : progress);
      }
      if (playerController.audioOutputMode != session.audioOutputMode) {
        await playerController.applyAudioOutputMode(session.audioOutputMode);
      }
      if (playerController.isPlaying != session.wasPlaying) {
        await playerController.togglePlayback();
      }
    } catch (error) {
      debugPrint('Failed to restore playback session: $error');
      await _playbackSessionStore.clearSession();
    }
  }

  void _scheduleLibraryRefresh({required bool resetPage}) {
    _pendingSearchRefresh?.cancel();
    _pendingSearchRefresh = Timer(_searchRefreshDebounce, () {
      if (_state.route == KtvRoute.queueList) {
        return;
      }
      unawaited(
        _librarySession.reloadLibraryPage(pageIndex: resetPage ? 0 : null),
      );
    });
  }

  void _setState(KtvState nextState) {
    if (_disposed || identical(_state, nextState)) {
      return;
    }
    final KtvState previous = _state;
    _state = nextState;
    final String nextBreadcrumbLabel = _navigationHistory.breadcrumbLabel;
    final bool queueChanged =
        !identical(previous.queuedSongs, nextState.queuedSongs) &&
        !_sameQueue(previous.queuedSongs, nextState.queuedSongs);
    final bool shellLayoutChanged =
        previous.route != nextState.route ||
        previous.songBookMode != nextState.songBookMode ||
        previous.libraryScope != nextState.libraryScope ||
        previous.selectedArtist != nextState.selectedArtist ||
        previous.searchQuery != nextState.searchQuery ||
        queueChanged;
    final bool filterHeaderChanged =
        previous.route != nextState.route ||
        previous.songBookMode != nextState.songBookMode ||
        previous.selectedLanguage != nextState.selectedLanguage ||
        previous.selectedArtist != nextState.selectedArtist ||
        _lastBreadcrumbLabel != nextBreadcrumbLabel;
    _lastBreadcrumbLabel = nextBreadcrumbLabel;

    notifyListeners();
    if (shellLayoutChanged) {
      _shellLayoutNotifier.emit();
    }
    if (filterHeaderChanged) {
      _filterHeaderNotifier.emit();
    }
    _libraryContentNotifier.emit();
  }

  Future<void> _recordSongRequested(Song song) async {
    await _songProfileRepository.recordSongRequested(song: song);
  }

  Future<void> _recordSongStarted(Song song) async {
    await _songProfileRepository.recordSongStarted(song: song);
  }

  Future<void> _reloadSongProfileDrivenPageIfNeeded() async {
    if (_state.route != KtvRoute.songBook ||
        _state.songBookMode != SongBookMode.frequent) {
      return;
    }
    await _librarySession.refreshLoadedLibraryItems();
  }

  void _applyNavigationState(NavigationDestination target) {
    _setState(
      _state.copyWith(
        route: target.route,
        songBookMode: target.songBookMode,
        libraryScope: target.libraryScope,
        selectedArtist: target.selectedArtist,
        searchQuery: '',
        libraryPageIndex: 0,
        libraryFavoriteSongIds: const <String>{},
      ),
    );
  }

  String buildDownloadKeyForSong(Song song) =>
      _downloadSession.buildDownloadKeyForSong(song);

  bool supportsDownload(Song song) => _downloadSession.supportsDownload(song);

  bool isSongDownloaded(Song song) => _downloadSession.isSongDownloaded(song);

  bool isSongPlayable(Song song) =>
      !supportsDownload(song) || isSongDownloaded(song);

  DownloadingSongItem? findDownloadTaskForSong(Song song) =>
      _downloadSession.findDownloadTaskForSong(song);

  void _handleSongDownloaded(String downloadKey) {
    if (_disposed) return;
    if (_state.queuedSongs.any(
      (Song item) => buildDownloadKeyForSong(item) == downloadKey,
    )) {
      _hasReadyDownload = true;
      _scheduleReadyDownload();
    }
  }

  List<Song> _normalizeQueuedSongs(List<Song> queuedSongs) {
    final List<Song> playableSongs = <Song>[];
    final List<Song> pendingSongs = <Song>[];
    for (final Song queuedSong in queuedSongs) {
      if (isSongPlayable(queuedSong)) {
        playableSongs.add(queuedSong);
      } else {
        pendingSongs.add(queuedSong);
      }
    }
    return <Song>[...playableSongs, ...pendingSongs];
  }

  List<Song> _insertPlayableSong(List<Song> queuedSongs, Song song) {
    final List<Song> nextQueue = List<Song>.of(queuedSongs);
    if (nextQueue.contains(song)) {
      return nextQueue;
    }
    final int pendingIndex = nextQueue.indexWhere(
      (Song queuedSong) => !isSongPlayable(queuedSong),
    );
    if (pendingIndex < 0) {
      nextQueue.add(song);
    } else {
      nextQueue.insert(pendingIndex, song);
    }
    return nextQueue;
  }

  bool _sameQueue(List<Song> left, List<Song> right) {
    if (left.length != right.length) {
      return false;
    }
    for (int index = 0; index < left.length; index += 1) {
      if (left[index] != right[index]) {
        return false;
      }
    }
    return true;
  }

  void _handlePlayerControllerChanged() {
    final bool isPlaybackCompleted = playerController.isPlaybackCompleted;
    if (_lastPlaybackCompleted == isPlaybackCompleted) {
      return;
    }
    _lastPlaybackCompleted = isPlaybackCompleted;
    if (!isPlaybackCompleted || _isHandlingPlaybackCompletion) {
      return;
    }
    final completedPath = playerController.currentMediaPath;
    unawaited(
      _schedulePlayback(() async {
        if (playerController.currentMediaPath != completedPath ||
            !playerController.isPlaybackCompleted) {
          return;
        }
        await _handlePlaybackCompleted();
      }).catchError((Object error) {
        debugPrint('Failed to advance completed playback: $error');
      }),
    );
  }

  Future<void> _handlePlaybackCompleted() async {
    if (_isHandlingPlaybackCompletion) {
      return;
    }
    _isHandlingPlaybackCompletion = true;
    try {
      if (hasNextPlayableQueuedSong) {
        await _skipCurrentSong();
        return;
      }
      // Only the completed item leaves the queue. Pending downloads survive.
      final List<Song> pendingSongs = _state.queuedSongs.skip(1).toList();
      _setState(_state.copyWith(queuedSongs: pendingSongs));
      await playerController.clearMedia();
      await _persistPlaybackSession();
    } finally {
      _isHandlingPlaybackCompletion = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _downloadSession.dispose();
    _librarySession.dispose();
    _pendingSearchRefresh?.cancel();
    unawaited(_songProfileRepository.close());
    playerController.removeListener(_handlePlayerControllerChanged);
    playerController.dispose();
    _shellLayoutNotifier.dispose();
    _libraryContentNotifier.dispose();
    _filterHeaderNotifier.dispose();
    super.dispose();
  }
}

class _SignalNotifier extends ChangeNotifier {
  void emit() => notifyListeners();
}
