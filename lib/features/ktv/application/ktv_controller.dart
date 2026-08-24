import 'dart:async';
import 'dart:collection';
import 'package:flutter/foundation.dart';
import 'package:ktv2/ktv2.dart';

import '../../../core/models/artist.dart';
import '../../../core/models/song.dart';
import '../../media_library/data/aggregated_library_repository.dart';
import '../../media_library/data/baidu_pan/baidu_pan_song_download_service.dart';
import '../../media_library/data/cloud/cloud_playback_cache.dart';
import '../../media_library/data/cloud/cloud_song_download_service.dart';
import '../../media_library/data/local_song_source_adapter.dart';
import '../../media_library/data/media_library_repository.dart';
import '../../song_profile/data/song_profile_repository.dart';
import 'download_manager_models.dart';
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
  }) : _mediaLibraryRepository =
           mediaLibraryRepository ?? MediaLibraryRepository(),
       _songProfileRepository =
           songProfileRepository ?? SongProfileRepository(),
       playerController = playerController ?? createPlayerController(),
       _playableSongResolver =
           playableSongResolver ?? const DefaultPlayableSongResolver(),
       _songDownloadServices = _resolveSongDownloadServices(
         playableSongResolver: playableSongResolver,
         baiduPanSongDownloadService: baiduPanSongDownloadService,
         songDownloadServices: songDownloadServices,
       ),
       _downloadTaskStore = downloadTaskStore ?? DownloadTaskStore(),
       _playbackSessionStore = playbackSessionStore ?? PlaybackSessionStore() {
    _aggregatedLibraryRepository =
        aggregatedLibraryRepository ??
        DefaultAggregatedLibraryRepository(
          mediaLibraryRepository: _mediaLibraryRepository,
          localSource: LocalSongSourceAdapter(
            repository: _mediaLibraryRepository,
          ),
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
  final Map<String, CloudSongDownloadService> _songDownloadServices;
  final DownloadTaskStore _downloadTaskStore;
  final PlaybackSessionStore _playbackSessionStore;
  late final PlaybackQueueManager _playbackQueueManager = PlaybackQueueManager(
    playerController: playerController,
    playableSongResolver: _playableSongResolver,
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
  bool _didInitialize = false;
  Timer? _pendingSearchRefresh;
  final Set<String> _downloadedSongKeys = <String>{};
  final Map<String, DownloadingSongItem> _downloadTasksByKey =
      <String, DownloadingSongItem>{};
  final Map<String, DownloadedSongItem> _downloadedSongsByKey =
      <String, DownloadedSongItem>{};
  final Map<String, CloudDownloadCancellationToken>
  _downloadCancellationTokens = <String, CloudDownloadCancellationToken>{};
  bool _lastPlaybackCompleted = false;
  bool _isHandlingPlaybackCompletion = false;

  MediaLibraryRepository get mediaLibraryRepository => _mediaLibraryRepository;
  KtvState get state => _state;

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
  Set<String> get downloadingSongIds => Set<String>.unmodifiable(
    _downloadTasksByKey.values
        .map((DownloadingSongItem item) => item.songId)
        .toSet(),
  );
  Map<String, double> get downloadingSongProgressByKey =>
      Map<String, double>.unmodifiable(<String, double>{
        for (final DownloadingSongItem item in _downloadTasksByKey.values)
          if (item.isDownloading || item.isPaused || item.isFailed)
            _buildDownloadKey(
              sourceId: item.sourceId,
              sourceSongId: item.sourceSongId,
            ): item.progress
                .clamp(0, 1)
                .toDouble(),
      });
  Map<String, DownloadTaskStatus> get downloadTaskStatusByKey =>
      Map<String, DownloadTaskStatus>.unmodifiable(<String, DownloadTaskStatus>{
        for (final DownloadingSongItem item in _downloadTasksByKey.values)
          _buildDownloadKey(
            sourceId: item.sourceId,
            sourceSongId: item.sourceSongId,
          ): item.status,
      });
  Set<String> get downloadedSongKeys =>
      UnmodifiableSetView<String>(_downloadedSongKeys);
  Set<String> get downloadableSourceIds =>
      Set<String>.unmodifiable(_songDownloadServices.keys.toSet());
  List<DownloadingSongItem> get downloadingSongs {
    final List<DownloadingSongItem> items = _downloadTasksByKey.values.toList(
      growable: false,
    );
    items.sort(compareDownloadingSongItems);
    return items;
  }

  List<DownloadedSongItem> get downloadedSongs {
    final List<DownloadedSongItem> items = _downloadedSongsByKey.values.toList(
      growable: false,
    );
    items.sort(
      (DownloadedSongItem a, DownloadedSongItem b) =>
          b.savedAtMillis.compareTo(a.savedAtMillis),
    );
    return items;
  }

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
    if (_songDownloadServices.isNotEmpty) {
      _downloadedSongKeys.clear();
      _downloadedSongsByKey.clear();
      _downloadTasksByKey.clear();
      for (final CloudSongDownloadService service
          in _songDownloadServices.values) {
        final List<CloudDownloadedSongRecord> records = await service
            .loadDownloadedSongs();
        for (final CloudDownloadedSongRecord record in records) {
          final String key = _buildDownloadKey(
            sourceId: record.sourceId,
            sourceSongId: record.sourceSongId,
          );
          _downloadedSongKeys.add(key);
          _downloadedSongsByKey[key] = DownloadedSongItem.fromRecord(record);
        }
      }
      final List<DownloadingSongItem> storedTasks = await _downloadTaskStore
          .loadTasks();
      bool shouldPersistTasks = false;
      for (final DownloadingSongItem task in storedTasks) {
        final String key = _buildDownloadKey(
          sourceId: task.sourceId,
          sourceSongId: task.sourceSongId,
        );
        if (!_songDownloadServices.containsKey(task.sourceId) ||
            _downloadedSongKeys.contains(key)) {
          shouldPersistTasks = true;
          continue;
        }
        final DownloadingSongItem normalizedTask = task.copyWith(
          updatedAtMillis: DateTime.now().millisecondsSinceEpoch,
          status: DownloadTaskStatus.paused,
          phaseLabel: task.isDownloading ? '已暂停，等待继续' : task.phaseLabel,
          clearErrorMessage: task.isDownloading,
        );
        if (normalizedTask.status != task.status ||
            normalizedTask.phaseLabel != task.phaseLabel ||
            normalizedTask.errorMessage != task.errorMessage) {
          shouldPersistTasks = true;
        }
        _downloadTasksByKey[key] = normalizedTask;
      }
      if (shouldPersistTasks) {
        await _persistDownloadTasks();
      }
    }
    await restorePlaybackSessionIfNeeded(force: true);
    if (_songDownloadServices.isNotEmpty) {
      notifyListeners();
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

  Future<void> requestSong(Song song) async {
    if (!isSongPlayable(song)) {
      await enqueuePendingSong(song);
      return;
    }
    final bool startsPlaybackImmediately =
        !(_state.queuedSongs.isNotEmpty && playerController.hasMedia);
    await _recordSongRequested(song);
    final List<Song> normalizedQueue = _normalizeQueuedSongs(
      _state.queuedSongs,
    );
    final List<Song> nextQueue = startsPlaybackImmediately
        ? await _playbackQueueManager.requestSong(normalizedQueue, song)
        : _insertPlayableSong(normalizedQueue, song);
    if (startsPlaybackImmediately) {
      await _recordSongStarted(song);
    }
    _setState(_state.copyWith(queuedSongs: nextQueue));
    await persistPlaybackSession();
    await _reloadSongProfileDrivenPageIfNeeded();
  }

  Future<void> enqueuePendingSong(Song song) async {
    final List<Song> nextQueue = _normalizeQueuedSongs(_state.queuedSongs);
    if (nextQueue.contains(song)) {
      return;
    }
    await _recordSongRequested(song);
    nextQueue.add(song);
    _setState(_state.copyWith(queuedSongs: nextQueue));
    await persistPlaybackSession();
    await _reloadSongProfileDrivenPageIfNeeded();
  }

  Future<CloudSongDownloadResult> downloadSongToLocal(Song song) async {
    final String downloadKey = _buildDownloadKey(
      sourceId: song.sourceId,
      sourceSongId: song.sourceSongId,
    );
    final DownloadingSongItem? existingTask = _downloadTasksByKey[downloadKey];
    if (existingTask != null) {
      if (existingTask.isDownloading) {
        throw StateError('这首歌曲正在下载中');
      }
      return resumeDownload(
        sourceId: song.sourceId,
        sourceSongId: song.sourceSongId,
        song: song,
      );
    }

    final int now = DateTime.now().millisecondsSinceEpoch;
    final String? preferredDirectory = _state.scanDirectoryPath;
    final DownloadingSongItem task = DownloadingSongItem(
      songId: song.songId,
      sourceId: song.sourceId,
      sourceSongId: song.sourceSongId,
      title: song.title,
      artist: song.artist,
      startedAtMillis: now,
      updatedAtMillis: now,
      preferredDirectory: preferredDirectory,
    );
    _downloadTasksByKey[downloadKey] = task;
    await _persistDownloadTasks();
    notifyListeners();
    return _runDownload(task: task, song: song);
  }

  Future<CloudSongDownloadResult> resumeDownload({
    required String sourceId,
    required String sourceSongId,
    Song? song,
  }) async {
    final String downloadKey = _buildDownloadKey(
      sourceId: sourceId,
      sourceSongId: sourceSongId,
    );
    final DownloadingSongItem? existingTask = _downloadTasksByKey[downloadKey];
    if (existingTask == null) {
      throw StateError('未找到可恢复的下载任务');
    }
    if (existingTask.isDownloading) {
      throw StateError('这首歌曲正在下载中');
    }
    final int now = DateTime.now().millisecondsSinceEpoch;
    final DownloadingSongItem nextTask = existingTask.copyWith(
      updatedAtMillis: now,
      status: DownloadTaskStatus.downloading,
      phaseLabel: existingTask.progress >= 0.8 ? '继续保存到本地' : '继续下载',
      clearErrorMessage: true,
    );
    _downloadTasksByKey[downloadKey] = nextTask;
    await _persistDownloadTasks();
    notifyListeners();
    return _runDownload(task: nextTask, song: song ?? existingTask.toSong());
  }

  Future<CloudSongDownloadResult> _runDownload({
    required DownloadingSongItem task,
    required Song song,
  }) async {
    final CloudSongDownloadService? downloader =
        _songDownloadServices[song.sourceId];
    if (downloader == null) {
      throw StateError('${song.sourceId} 下载服务未启用');
    }
    final String downloadKey = _buildDownloadKey(
      sourceId: song.sourceId,
      sourceSongId: song.sourceSongId,
    );
    final CloudDownloadCancellationToken cancellationToken =
        CloudDownloadCancellationToken();
    _downloadCancellationTokens[downloadKey] = cancellationToken;
    try {
      final String? preferredDirectory =
          task.preferredDirectory ?? _state.scanDirectoryPath;
      final CloudSongDownloadResult result = await downloader.downloadSong(
        song: song,
        preferredDirectory: preferredDirectory,
        cancellationToken: cancellationToken,
        onProgress: (CloudDownloadProgress progress) {
          final DownloadingSongItem? current = _downloadTasksByKey[downloadKey];
          if (current == null) {
            return;
          }
          final DownloadingSongItem nextTask = current.copyWith(
            updatedAtMillis: DateTime.now().millisecondsSinceEpoch,
            status: DownloadTaskStatus.downloading,
            progress: progress.value,
            phaseLabel: progress.phaseLabel,
            clearErrorMessage: true,
          );
          _downloadTasksByKey[downloadKey] = nextTask;
          if (_shouldPersistProgressUpdate(previous: current, next: nextTask)) {
            unawaited(_persistDownloadTasks());
          }
          notifyListeners();
        },
      );
      if (result.usedPreferredDirectory &&
          preferredDirectory != null &&
          preferredDirectory.trim().isNotEmpty) {
        unawaited(
          _librarySession.refreshLibraryIndexInBackground(preferredDirectory),
        );
      }
      _downloadedSongKeys.add(downloadKey);
      _downloadedSongsByKey[downloadKey] = DownloadedSongItem(
        sourceId: song.sourceId,
        sourceSongId: song.sourceSongId,
        title: song.title,
        artist: song.artist,
        savedPath: result.savedPath,
        savedAtMillis: DateTime.now().millisecondsSinceEpoch,
      );
      _downloadTasksByKey.remove(downloadKey);
      await _persistDownloadTasks();
      notifyListeners();
      return result;
    } on CloudDownloadPausedException {
      final DownloadingSongItem? current = _downloadTasksByKey[downloadKey];
      if (current != null) {
        _downloadTasksByKey[downloadKey] = current.copyWith(
          updatedAtMillis: DateTime.now().millisecondsSinceEpoch,
          status: DownloadTaskStatus.paused,
          phaseLabel: current.progress >= 0.8 ? '已暂停，等待继续' : '缓存已暂停',
          clearErrorMessage: true,
        );
        await _persistDownloadTasks();
      }
      notifyListeners();
      rethrow;
    } on CloudDownloadCancelledException {
      _downloadTasksByKey.remove(downloadKey);
      await _persistDownloadTasks();
      notifyListeners();
      rethrow;
    } catch (error) {
      final DownloadingSongItem? current = _downloadTasksByKey[downloadKey];
      if (current != null) {
        _downloadTasksByKey[downloadKey] = current.copyWith(
          updatedAtMillis: DateTime.now().millisecondsSinceEpoch,
          status: DownloadTaskStatus.failed,
          phaseLabel: '下载失败，点击继续重试',
          errorMessage: error.toString(),
        );
        await _persistDownloadTasks();
      }
      notifyListeners();
      rethrow;
    } finally {
      _downloadCancellationTokens.remove(downloadKey);
    }
  }

  void pauseDownload({required String sourceId, required String sourceSongId}) {
    final String downloadKey = _buildDownloadKey(
      sourceId: sourceId,
      sourceSongId: sourceSongId,
    );
    _downloadCancellationTokens[downloadKey]?.pause();
  }

  void cancelDownload({
    required String sourceId,
    required String sourceSongId,
  }) {
    final String downloadKey = _buildDownloadKey(
      sourceId: sourceId,
      sourceSongId: sourceSongId,
    );
    final CloudDownloadCancellationToken? token =
        _downloadCancellationTokens[downloadKey];
    if (token != null) {
      token.cancel();
      return;
    }
    final DownloadingSongItem? task = _downloadTasksByKey.remove(downloadKey);
    if (task != null) {
      final CloudSongDownloadService? downloader =
          _songDownloadServices[task.sourceId];
      if (downloader != null) {
        unawaited(
          downloader.deletePartialDownload(
            song: task.toSong(),
            preferredDirectory: task.preferredDirectory,
          ),
        );
      }
      unawaited(_persistDownloadTasks());
      notifyListeners();
    }
  }

  Future<void> deleteDownloadedSong({
    required String sourceId,
    required String sourceSongId,
  }) async {
    final CloudSongDownloadService? downloader =
        _songDownloadServices[sourceId];
    if (downloader == null) {
      throw StateError('$sourceId 下载服务未启用');
    }
    await downloader.deleteDownloadedSong(sourceSongId: sourceSongId);
    final String downloadKey = _buildDownloadKey(
      sourceId: sourceId,
      sourceSongId: sourceSongId,
    );
    _downloadedSongKeys.remove(downloadKey);
    _downloadedSongsByKey.remove(downloadKey);
    notifyListeners();
  }

  void prioritizeQueuedSong(Song song) {
    final List<Song> nextQueue = _normalizeQueuedSongs(
      _playbackQueueManager.prioritizeQueuedSong(_state.queuedSongs, song),
    );
    _setState(_state.copyWith(queuedSongs: nextQueue));
    unawaited(persistPlaybackSession());
  }

  void removeQueuedSong(Song song) {
    final List<Song> nextQueue = _normalizeQueuedSongs(
      _playbackQueueManager.removeQueuedSong(_state.queuedSongs, song),
    );
    _setState(_state.copyWith(queuedSongs: nextQueue));
    unawaited(persistPlaybackSession());
  }

  void togglePlayback() {
    _playbackQueueManager.togglePlayback();
  }

  void toggleAudioMode() {
    _playbackQueueManager.toggleAudioMode();
  }

  void restartPlayback() {
    _playbackQueueManager.restartPlayback();
  }

  Future<void> skipCurrentSong() async {
    final List<Song> normalizedQueue = _normalizeQueuedSongs(
      _state.queuedSongs,
    );
    final List<Song> nextQueue = await _playbackQueueManager.skipCurrentSong(
      normalizedQueue,
      canPlaySong: isSongPlayable,
    );
    if (_sameQueue(nextQueue, normalizedQueue)) {
      return;
    }
    if (nextQueue.isNotEmpty) {
      await _recordSongStarted(nextQueue.first);
    }
    _setState(_state.copyWith(queuedSongs: nextQueue));
    await persistPlaybackSession();
    await _reloadSongProfileDrivenPageIfNeeded();
  }

  Future<void> toggleFavorite(Song song) async {
    final bool isFavorite = await _songProfileRepository.toggleFavorite(
      song: song,
    );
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

  Future<void> stopPlayback() {
    return _playbackQueueManager.stopPlayback();
  }

  Future<void> preparePlaybackForBackground({
    required bool shouldStopPlayback,
  }) async {
    await persistPlaybackSession();
    if (!shouldStopPlayback) {
      return;
    }
    await stopPlayback();
  }

  Future<void> clearQueueAndPlayback() async {
    _setState(_state.copyWith(queuedSongs: const <Song>[]));
    await _playbackSessionStore.clearSession();
    await playerController.clearMedia();
  }

  Future<void> persistPlaybackSession({List<Song>? queuedSongs}) async {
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

  Future<void> restorePlaybackSessionIfNeeded({bool force = false}) async {
    final PersistedPlaybackSession? session = await _playbackSessionStore
        .loadSession();
    if (session == null) {
      return;
    }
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
      final PlayableMediaResolution media = await _playableSongResolver.resolve(
        currentSong,
      );
      await playerController.openMedia(
        MediaSource(path: media.localPath, displayName: media.displayName),
      );
      if (playerController.resumedExistingSessionOnLastOpen) {
        return;
      }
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
    if (identical(_state, nextState)) {
      return;
    }
    _state = nextState;
    notifyListeners();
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

  String buildDownloadKeyForSong(Song song) {
    return _buildDownloadKey(
      sourceId: song.sourceId,
      sourceSongId: song.sourceSongId,
    );
  }

  bool supportsDownload(Song song) {
    return _songDownloadServices.containsKey(song.sourceId);
  }

  bool isSongDownloaded(Song song) {
    return _downloadedSongKeys.contains(buildDownloadKeyForSong(song));
  }

  bool isSongPlayable(Song song) {
    return !supportsDownload(song) || isSongDownloaded(song);
  }

  DownloadingSongItem? findDownloadTaskForSong(Song song) {
    return _downloadTasksByKey[buildDownloadKeyForSong(song)];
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

  String _buildDownloadKey({
    required String sourceId,
    required String sourceSongId,
  }) {
    return '$sourceId::${sourceSongId.trim()}';
  }

  bool _shouldPersistProgressUpdate({
    required DownloadingSongItem previous,
    required DownloadingSongItem next,
  }) {
    if (previous.phaseLabel != next.phaseLabel) {
      return true;
    }
    return (next.progress - previous.progress).abs() >= 0.05;
  }

  Future<void> _persistDownloadTasks() {
    return _downloadTaskStore.saveTasks(
      _downloadTasksByKey.values.toList(growable: false),
    );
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
    unawaited(_handlePlaybackCompleted());
  }

  Future<void> _handlePlaybackCompleted() async {
    if (_isHandlingPlaybackCompletion) {
      return;
    }
    _isHandlingPlaybackCompletion = true;
    try {
      if (hasNextPlayableQueuedSong) {
        await skipCurrentSong();
        return;
      }
      await clearQueueAndPlayback();
    } finally {
      _isHandlingPlaybackCompletion = false;
    }
  }

  @override
  void dispose() {
    _pendingSearchRefresh?.cancel();
    unawaited(_songProfileRepository.close());
    playerController.removeListener(_handlePlayerControllerChanged);
    playerController.dispose();
    super.dispose();
  }
}
