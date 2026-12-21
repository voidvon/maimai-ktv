import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:ktv2/ktv2.dart';

import '../../../core/localization/localization_extensions.dart';
import '../../../core/models/artist.dart';
import '../../../core/models/song.dart';
import '../../../core/search/song_search_matcher.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../application/download_manager_models.dart';
import '../application/ktv_controller.dart';
import 'queue_page.dart';
import 'songbook_contracts.dart';
import 'songbook_right_column_widgets.dart';

const List<String> _languageTabs = <String>[
  '全部',
  '国语',
  '粤语',
  '闽南语',
  '英语',
  '日语',
  '韩语',
  '其它',
];

class SongBookRightColumn extends StatefulWidget {
  const SongBookRightColumn({
    super.key,
    required this.controller,
    required this.viewModel,
    required this.callbacks,
    this.compact = false,
    this.searchController,
    this.contentListenable,
    this.viewModelBuilder,
  });

  final PlayerController controller;
  final SongBookViewModel viewModel;
  final SongBookCallbacks callbacks;
  final bool compact;
  final TextEditingController? searchController;
  final Listenable? contentListenable;
  final SongBookViewModel Function()? viewModelBuilder;

  @override
  State<SongBookRightColumn> createState() => _SongBookRightColumnState();
}

typedef _ActionRowSnapshot = ({int queueCount, bool isQueueRoute});
typedef _HeaderSnapshot = ({
  KtvRoute route,
  SongBookMode songBookMode,
  String selectedLanguage,
  String? selectedArtist,
  String breadcrumbLabel,
});

class _SignalNotifier extends ChangeNotifier {
  void emit() => notifyListeners();
}

class _SongBookRightColumnState extends State<SongBookRightColumn> {
  static const double _gridSpacing = 8;
  static const double _songTileHeight = 44;
  static const double _artistTileHeight = 104;
  static const double _artistTargetTileWidth = 64;
  static const double _queueTileHeight = _songTileHeight;
  static const double _loadMoreThreshold = 1200;
  static const double _loadMoreFooterHeight = 44;

  late final ScrollController _scrollController;
  final _SignalNotifier _actionRowNotifier = _SignalNotifier();
  final _SignalNotifier _headerNotifier = _SignalNotifier();
  final _SignalNotifier _listNotifier = _SignalNotifier();
  Listenable? _attachedContentListenable;
  late SongBookViewModel _currentViewModel;
  late _ActionRowSnapshot _actionRowSnapshot;
  late _HeaderSnapshot _headerSnapshot;
  bool _isLoadMoreRequestPending = false;
  bool _isFillViewportCheckScheduled = false;
  bool _isScrollResetScheduled = false;

  bool get _usesSlicedUpdates =>
      widget.contentListenable != null && widget.viewModelBuilder != null;
  SongBookViewModel get _viewModel => _currentViewModel;
  SongBookCallbacks get _callbacks => widget.callbacks;
  SongBookNavigationViewModel get _navigation => _viewModel.navigation;
  SongBookLibraryViewModel get _library => _viewModel.library;
  SongBookPlaybackViewModel get _playback => _viewModel.playback;
  SongBookNavigationCallbacks get _navigationCallbacks => _callbacks.navigation;
  SongBookLibraryCallbacks get _libraryCallbacks => _callbacks.library;
  SongBookPlaybackCallbacks get _playbackCallbacks => _callbacks.playback;

  SongBookViewModel _resolveCurrentViewModel() {
    return _usesSlicedUpdates ? widget.viewModelBuilder!() : widget.viewModel;
  }

  _ActionRowSnapshot _buildActionRowSnapshot(SongBookViewModel viewModel) {
    return (
      queueCount: viewModel.playback.queuedSongs.length,
      isQueueRoute: viewModel.navigation.route == KtvRoute.queueList,
    );
  }

  _HeaderSnapshot _buildHeaderSnapshot(SongBookViewModel viewModel) {
    return (
      route: viewModel.navigation.route,
      songBookMode: viewModel.navigation.songBookMode,
      selectedLanguage: viewModel.library.selectedLanguage,
      selectedArtist: viewModel.navigation.selectedArtist,
      breadcrumbLabel: viewModel.navigation.breadcrumbLabel,
    );
  }

  void _syncContentListener() {
    final Listenable? target = _usesSlicedUpdates
        ? widget.contentListenable
        : null;
    if (identical(_attachedContentListenable, target)) {
      return;
    }
    _attachedContentListenable?.removeListener(_handleContentListenableChanged);
    _attachedContentListenable = target;
    _attachedContentListenable?.addListener(_handleContentListenableChanged);
  }

  void _handleContentListenableChanged() {
    if (!mounted || !_usesSlicedUpdates) {
      return;
    }
    final SongBookViewModel previous = _currentViewModel;
    final SongBookViewModel next = widget.viewModelBuilder!();
    _currentViewModel = next;
    _handleViewModelChanged(previous, next);
    final _ActionRowSnapshot nextActionRowSnapshot = _buildActionRowSnapshot(
      next,
    );
    if (nextActionRowSnapshot != _actionRowSnapshot) {
      _actionRowSnapshot = nextActionRowSnapshot;
      _actionRowNotifier.emit();
    }
    final _HeaderSnapshot nextHeaderSnapshot = _buildHeaderSnapshot(next);
    if (nextHeaderSnapshot != _headerSnapshot) {
      _headerSnapshot = nextHeaderSnapshot;
      _headerNotifier.emit();
    }
    _listNotifier.emit();
  }

  void _handleViewModelChanged(
    SongBookViewModel previous,
    SongBookViewModel next,
  ) {
    final SongBookLibraryViewModel oldLibrary = previous.library;
    final SongBookLibraryViewModel nextLibrary = next.library;
    final bool contentChanged =
        _contentIdentity(previous) != _contentIdentity(next);
    final bool accumulatedItemsWereReset =
        oldLibrary.pageIndex > 0 && nextLibrary.pageIndex == 0;
    if (contentChanged || accumulatedItemsWereReset) {
      _scheduleScrollReset();
    }
    if (oldLibrary.isLoadingPage != nextLibrary.isLoadingPage ||
        oldLibrary.pageIndex != nextLibrary.pageIndex ||
        oldLibrary.loadMoreErrorMessage != nextLibrary.loadMoreErrorMessage) {
      _isLoadMoreRequestPending = false;
    }
    final bool paginationStateChanged =
        oldLibrary.songs.length != nextLibrary.songs.length ||
        oldLibrary.artists.length != nextLibrary.artists.length ||
        oldLibrary.hasMore != nextLibrary.hasMore ||
        oldLibrary.isLoadingPage != nextLibrary.isLoadingPage ||
        oldLibrary.isScanning != nextLibrary.isScanning ||
        oldLibrary.loadMoreErrorMessage != nextLibrary.loadMoreErrorMessage;
    if (contentChanged || paginationStateChanged) {
      _scheduleFillViewportCheck();
    }
  }

  @override
  void initState() {
    super.initState();
    _currentViewModel = _resolveCurrentViewModel();
    _actionRowSnapshot = _buildActionRowSnapshot(_currentViewModel);
    _headerSnapshot = _buildHeaderSnapshot(_currentViewModel);
    _syncContentListener();
    _scrollController = ScrollController(keepScrollOffset: false)
      ..addListener(_handleScroll);
    _scheduleFillViewportCheck();
  }

  @override
  void didUpdateWidget(covariant SongBookRightColumn oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncContentListener();
    final SongBookViewModel previous = _currentViewModel;
    final SongBookViewModel next = _resolveCurrentViewModel();
    _currentViewModel = next;
    _actionRowSnapshot = _buildActionRowSnapshot(next);
    _headerSnapshot = _buildHeaderSnapshot(next);
    _handleViewModelChanged(previous, next);
  }

  @override
  void dispose() {
    _attachedContentListenable?.removeListener(_handleContentListenableChanged);
    _actionRowNotifier.dispose();
    _headerNotifier.dispose();
    _listNotifier.dispose();
    _scrollController
      ..removeListener(_handleScroll)
      ..dispose();
    super.dispose();
  }

  Object _contentIdentity(SongBookViewModel viewModel) {
    return (
      viewModel.navigation.route,
      viewModel.navigation.songBookMode,
      viewModel.navigation.libraryScope,
      viewModel.navigation.selectedArtist,
      viewModel.library.selectedLanguage,
      viewModel.library.searchQuery,
    );
  }

  void _scheduleScrollReset() {
    if (_isScrollResetScheduled) {
      return;
    }
    _isScrollResetScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _isScrollResetScheduled = false;
      if (!mounted || !_scrollController.hasClients) {
        return;
      }
      _scrollController.jumpTo(0);
    });
  }

  void _handleScroll() {
    if (!_scrollController.hasClients ||
        _scrollController.position.extentAfter > _loadMoreThreshold) {
      return;
    }
    _requestLoadMore();
  }

  void _scheduleFillViewportCheck() {
    if (_isFillViewportCheckScheduled ||
        _navigation.route == KtvRoute.queueList ||
        !_library.hasMore ||
        _library.isLoadingPage ||
        _library.loadMoreErrorMessage != null) {
      return;
    }
    _isFillViewportCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _isFillViewportCheckScheduled = false;
      if (!mounted || !_scrollController.hasClients) {
        return;
      }
      if (_scrollController.position.extentAfter <= _loadMoreThreshold) {
        _requestLoadMore();
      }
    });
  }

  void _requestLoadMore({bool retry = false}) {
    if (_isLoadMoreRequestPending ||
        _navigation.route == KtvRoute.queueList ||
        !_library.hasMore ||
        _library.isLoadingPage ||
        (!retry && _library.loadMoreErrorMessage != null)) {
      return;
    }
    _isLoadMoreRequestPending = true;
    _libraryCallbacks.onLoadMore();
  }

  int _resolveCrossAxisCountForWidth(double availableWidth) {
    if (availableWidth < 760) {
      return 2;
    }
    if (availableWidth < 1080) {
      return 3;
    }
    return 4;
  }

  int _resolveArtistCrossAxisCountForWidth(double availableWidth) {
    if (!availableWidth.isFinite || availableWidth <= 0) {
      return 3;
    }
    final int fittedColumns =
        ((availableWidth + _gridSpacing) /
                (_artistTargetTileWidth + _gridSpacing))
            .floor();
    return fittedColumns.clamp(3, 8);
  }

  double _resolveArtistAvatarSize({
    required double tileWidth,
    required double tileHeight,
    required bool compact,
  }) {
    final double horizontalPadding = compact ? 2 : 6;
    final double verticalPadding = compact ? 1 : 4;
    final double availableWidth = math.max(
      0,
      tileWidth - (horizontalPadding * 2),
    );
    final double nameFontSize = compact ? 12 : 13;
    final double nameGap = compact ? 6 : 10;
    final double nameHeight = nameFontSize * 1.12;
    final double availableAvatarHeight = math.max(
      0,
      tileHeight - (verticalPadding * 2) - nameGap - nameHeight,
    );
    return math.min(
      (availableWidth * 0.66).clamp(
        compact ? 24.0 : 30.0,
        compact ? 42.0 : 52.0,
      ),
      (availableAvatarHeight * 0.72).clamp(
        compact ? 24.0 : 30.0,
        compact ? 42.0 : 52.0,
      ),
    );
  }

  int _resolveCompactViewportRows({
    required bool isLandscape,
    required double viewportHeight,
    required bool isArtistOverview,
  }) {
    if (isLandscape) {
      if (isArtistOverview) {
        return 2;
      }
      return 4;
    }
    if (viewportHeight >= 760) {
      return 6;
    }
    if (viewportHeight >= 640) {
      return 5;
    }
    return 4;
  }

  double _computeGridHeight({
    required int rowsPerPage,
    required double tileHeight,
  }) {
    return (tileHeight * rowsPerPage) + (_gridSpacing * (rowsPerPage - 1));
  }

  @override
  Widget build(BuildContext context) {
    final bool isLandscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final double viewportHeight = MediaQuery.sizeOf(context).height;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        ListenableBuilder(
          listenable: _actionRowNotifier,
          builder: (BuildContext context, _) => _buildActionRow(),
        ),
        const SizedBox(height: 8),
        ListenableBuilder(
          listenable: _headerNotifier,
          builder: (BuildContext context, _) =>
              _buildHeader(context, isLandscape: isLandscape),
        ),
        if (widget.compact)
          ListenableBuilder(
            listenable: _listNotifier,
            builder: (BuildContext context, _) => _buildGridSection(
              context,
              isLandscape: isLandscape,
              viewportHeight: viewportHeight,
            ),
          )
        else
          Expanded(
            child: ListenableBuilder(
              listenable: _listNotifier,
              builder: (BuildContext context, _) => _buildGridSection(
                context,
                isLandscape: isLandscape,
                viewportHeight: viewportHeight,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildActionRow() {
    final bool isQueueRoute = _navigation.route == KtvRoute.queueList;
    return SongBookActionRow(
      controller: widget.controller,
      queueCount: _playback.queuedSongs.length,
      compact: widget.compact,
      onQueuePressed: isQueueRoute ? null : _navigationCallbacks.onQueuePressed,
      onSettingsPressed: _navigationCallbacks.onSettingsPressed,
      onToggleAudioMode: _playbackCallbacks.onToggleAudioMode,
      onTogglePlayback: _playbackCallbacks.onTogglePlayback,
      onRestartPlayback: _playbackCallbacks.onRestartPlayback,
      onSkipSong: _playbackCallbacks.onSkipSong,
    );
  }

  Widget _buildHeader(BuildContext context, {required bool isLandscape}) {
    final AppLocalizations l10n = context.l10n;
    final bool isQueueRoute = _navigation.route == KtvRoute.queueList;
    final String breadcrumbText = _resolveBreadcrumbLabel(
      l10n,
      currentPageOnly: !isLandscape,
    );
    final Widget backButton = ActionPill(
      label: l10n.back,
      icon: Icons.arrow_back_ios_new_rounded,
      onPressed: _navigationCallbacks.onBackPressed,
      padding: EdgeInsets.fromLTRB(8, 5, isLandscape ? 14 : 12, 5),
    );
    final Widget breadcrumbTextWidget = Text(
      breadcrumbText,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        color: Color(0xEBFFF7FF),
      ),
    );

    if (isLandscape) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              if (isQueueRoute) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    backButton,
                    const SizedBox(width: 10),
                    Expanded(child: breadcrumbTextWidget),
                  ],
                );
              }
              final double availableWidth = constraints.maxWidth;
              final double maxBreadcrumbWidth = availableWidth.isFinite
                  ? math.max(
                      48.0,
                      math.min(
                        (availableWidth * 0.36).clamp(72.0, 260.0).toDouble(),
                        availableWidth - 200.0,
                      ),
                    )
                  : 260.0;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  backButton,
                  const SizedBox(width: 10),
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: maxBreadcrumbWidth),
                    child: breadcrumbTextWidget,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: _buildLanguageTabs(l10n),
                    ),
                  ),
                ],
              );
            },
          ),
          SizedBox(height: isQueueRoute ? 8 : 12),
        ],
      );
    }

    final TextEditingController? inlineSearchController =
        widget.searchController;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            if (inlineSearchController == null) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  backButton,
                  const SizedBox(width: 10),
                  Expanded(child: breadcrumbTextWidget),
                ],
              );
            }
            final double availableWidth = constraints.maxWidth;
            final double maxBreadcrumbWidth = availableWidth.isFinite
                ? math.max(
                    40.0,
                    math.min(
                      (availableWidth * 0.28).clamp(48.0, 140.0).toDouble(),
                      availableWidth - 180.0,
                    ),
                  )
                : 120.0;
            return Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                backButton,
                const SizedBox(width: 8),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxBreadcrumbWidth),
                  child: breadcrumbTextWidget,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: SongBookSearchField(
                    controller: inlineSearchController,
                    placeholder: _resolveSearchPlaceholder(l10n),
                    enableSystemKeyboard: true,
                    onBackspacePressed:
                        _libraryCallbacks.onRemoveSearchCharacter,
                    onClearPressed: _libraryCallbacks.onClearSearch,
                  ),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 8),
        if (!isQueueRoute) ...<Widget>[
          _buildLanguageTabs(l10n),
          const SizedBox(height: 12),
        ],
      ],
    );
  }

  Widget _buildLanguageTabs(AppLocalizations l10n) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: _languageTabs
            .map((String language) {
              final bool selected = language == _library.selectedLanguage;
              return Padding(
                padding: EdgeInsets.only(
                  right: language == _languageTabs.last ? 0 : 4,
                ),
                child: Material(
                  color: selected
                      ? const Color(0x14FFFFFF)
                      : const Color(0x0AFFFFFF),
                  borderRadius: BorderRadius.circular(10),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => _libraryCallbacks.onLanguageSelected(language),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 3,
                      ),
                      child: Text(
                        _localizedLanguageLabel(l10n, language),
                        style: TextStyle(
                          fontSize: 9,
                          fontWeight: selected
                              ? FontWeight.w700
                              : FontWeight.w500,
                          color: selected
                              ? const Color(0xFFFF625E)
                              : const Color(0xB8FFF0FF),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            })
            .toList(growable: false),
      ),
    );
  }

  String _resolveSearchPlaceholder(AppLocalizations l10n) {
    if (_navigation.route == KtvRoute.queueList) {
      return l10n.searchQueueHint;
    }
    if (_navigation.songBookMode == SongBookMode.artists &&
        _navigation.selectedArtist == null) {
      return l10n.searchArtistHint;
    }
    return l10n.searchSongHint;
  }

  String _resolveBreadcrumbLabel(
    AppLocalizations l10n, {
    required bool currentPageOnly,
  }) {
    if (currentPageOnly &&
        _navigation.route == KtvRoute.songBook &&
        _navigation.selectedArtist != null &&
        _navigation.selectedArtist!.trim().isNotEmpty) {
      return _localizeBreadcrumbSegment(
        l10n,
        _navigation.selectedArtist!.trim(),
      );
    }
    return _localizedBreadcrumb(
      l10n,
      _navigation.breadcrumbLabel,
      currentPageOnly: currentPageOnly,
    );
  }

  Widget _buildGridSection(
    BuildContext context, {
    required bool isLandscape,
    required double viewportHeight,
  }) {
    final AppLocalizations l10n = context.l10n;
    final bool isQueueRoute = _navigation.route == KtvRoute.queueList;
    final bool isFavoritesMode =
        _navigation.songBookMode == SongBookMode.favorites;
    final bool isFrequentMode =
        _navigation.songBookMode == SongBookMode.frequent;
    final bool isArtistOverview =
        !isQueueRoute &&
        _navigation.songBookMode == SongBookMode.artists &&
        _navigation.selectedArtist == null;
    final Set<String> favoriteSongIds = _library.favoriteSongIds;
    final Song? currentSong =
        widget.controller.hasMedia && _playback.queuedSongs.isNotEmpty
        ? _playback.queuedSongs.first
        : null;
    final Set<Song> queuedSongSet = isQueueRoute
        ? const <Song>{}
        : _playback.queuedSongs.toSet();
    final double tileHeight = isQueueRoute
        ? _queueTileHeight
        : isArtistOverview
        ? _artistTileHeight
        : _songTileHeight;
    final List<QueuedSongEntry> filteredQueueEntries = isQueueRoute
        ? _resolveFilteredQueueEntries(l10n)
        : const <QueuedSongEntry>[];

    final Widget content = LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        return _buildScrollableContent(
          l10n,
          availableWidth: constraints.maxWidth,
          isQueueRoute: isQueueRoute,
          isArtistOverview: isArtistOverview,
          isFavoritesMode: isFavoritesMode,
          isFrequentMode: isFrequentMode,
          favoriteSongIds: favoriteSongIds,
          currentSong: currentSong,
          queuedSongSet: queuedSongSet,
          filteredQueueEntries: filteredQueueEntries,
          tileHeight: tileHeight,
        );
      },
    );

    if (!widget.compact) {
      return content;
    }

    final int compactViewportRows = _resolveCompactViewportRows(
      isLandscape: isLandscape,
      viewportHeight: viewportHeight,
      isArtistOverview: isArtistOverview,
    );
    return SizedBox(
      height: _computeGridHeight(
        rowsPerPage: compactViewportRows,
        tileHeight: tileHeight,
      ),
      child: content,
    );
  }

  Widget _buildScrollableContent(
    AppLocalizations l10n, {
    required double availableWidth,
    required bool isQueueRoute,
    required bool isArtistOverview,
    required bool isFavoritesMode,
    required bool isFrequentMode,
    required Set<String> favoriteSongIds,
    required Song? currentSong,
    required Set<Song> queuedSongSet,
    required List<QueuedSongEntry> filteredQueueEntries,
    required double tileHeight,
  }) {
    final int crossAxisCount = isArtistOverview
        ? _resolveArtistCrossAxisCountForWidth(availableWidth)
        : _resolveCrossAxisCountForWidth(availableWidth);
    final bool useCompactSongTile = tileHeight < 42;
    if (isQueueRoute) {
      if (_playback.queuedSongs.isEmpty) {
        return EmptyContentCard(message: l10n.emptyQueue);
      }
      if (filteredQueueEntries.isEmpty) {
        return EmptyContentCard(message: l10n.noQueueMatches);
      }
      return _buildLazyGrid(
        l10n,
        crossAxisCount: crossAxisCount,
        tileHeight: tileHeight,
        itemCount: filteredQueueEntries.length,
        itemBuilder: (BuildContext context, int index) {
          return _buildQueueTile(
            l10n,
            filteredQueueEntries[index],
            compact: useCompactSongTile,
          );
        },
      );
    }

    final bool needsAggregatedSourceConfiguration =
        _navigation.libraryScope == LibraryScope.aggregated &&
        !_library.hasConfiguredAggregatedSources &&
        _navigation.songBookMode != SongBookMode.favorites &&
        _navigation.songBookMode != SongBookMode.frequent;
    if (!_library.hasConfiguredDirectory &&
        _navigation.libraryScope == LibraryScope.localOnly) {
      return EmptyContentCard(message: l10n.noLocalDirectory);
    }
    if (needsAggregatedSourceConfiguration &&
        _library.songs.isEmpty &&
        _library.artists.isEmpty &&
        _library.scanErrorMessage == null) {
      return EmptyContentCard(message: l10n.noDataSource);
    }
    if (_library.isScanning &&
        _library.totalCount == 0 &&
        _library.songs.isEmpty &&
        _library.artists.isEmpty) {
      return EmptyContentCard(message: l10n.scanningLocalSongs);
    }
    if (_library.isLoadingPage &&
        _library.totalCount == 0 &&
        _library.songs.isEmpty &&
        _library.artists.isEmpty) {
      return EmptyContentCard(
        message: isArtistOverview ? l10n.loadingArtists : l10n.loadingSongs,
      );
    }
    if (_library.scanErrorMessage != null &&
        _library.songs.isEmpty &&
        _library.artists.isEmpty) {
      return EmptyContentCard(message: _library.scanErrorMessage!);
    }
    if (isArtistOverview) {
      if (_library.artists.isEmpty) {
        return EmptyContentCard(message: l10n.noMatchingArtists);
      }
      final double artistTileWidth = math.max(
        0,
        (availableWidth - (_gridSpacing * (crossAxisCount - 1))) /
            crossAxisCount,
      );
      final bool useCompactArtistLayout =
          tileHeight < 88 || artistTileWidth < 128;
      final double artistAvatarSize = _resolveArtistAvatarSize(
        tileWidth: artistTileWidth,
        tileHeight: tileHeight,
        compact: useCompactArtistLayout,
      );
      return _buildLazyGrid(
        l10n,
        crossAxisCount: crossAxisCount,
        tileHeight: tileHeight,
        itemCount: _library.artists.length,
        showLoadMoreFooter: true,
        itemBuilder: (BuildContext context, int index) {
          final Artist artist = _library.artists[index];
          return ArtistTile(
            key: ValueKey<String>('library-artist-${artist.name}'),
            artist: artist,
            compact: useCompactArtistLayout,
            avatarSize: artistAvatarSize,
            onTap: () => _navigationCallbacks.onSelectArtist(artist.name),
          );
        },
      );
    }
    if (_library.songs.isEmpty) {
      if (_library.hasMore) {
        return _buildLazyGrid(
          l10n,
          crossAxisCount: crossAxisCount,
          tileHeight: tileHeight,
          itemCount: 0,
          showLoadMoreFooter: true,
          itemBuilder: (BuildContext context, int index) =>
              const SizedBox.shrink(),
        );
      }
      return EmptyContentCard(
        message: isFavoritesMode
            ? l10n.noFavorites
            : isFrequentMode
            ? l10n.noFrequentSongs
            : _navigation.selectedArtist == null
            ? l10n.noPlayableVideos
            : l10n.noArtistSongs,
      );
    }
    return _buildLazyGrid(
      l10n,
      crossAxisCount: crossAxisCount,
      tileHeight: tileHeight,
      itemCount: _library.songs.length,
      showLoadMoreFooter: true,
      itemBuilder: (BuildContext context, int index) {
        return _buildLibrarySongTile(
          l10n,
          _library.songs[index],
          favoriteSongIds: favoriteSongIds,
          currentSong: currentSong,
          queuedSongSet: queuedSongSet,
          compact: useCompactSongTile,
        );
      },
    );
  }

  Widget _buildLazyGrid(
    AppLocalizations l10n, {
    required int crossAxisCount,
    required double tileHeight,
    required int itemCount,
    required Widget Function(BuildContext context, int index) itemBuilder,
    bool showLoadMoreFooter = false,
  }) {
    return RepaintBoundary(
      child: CustomScrollView(
        controller: _scrollController,
        scrollCacheExtent: ScrollCacheExtent.pixels(tileHeight * 8),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: <Widget>[
          SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: crossAxisCount,
              mainAxisSpacing: _gridSpacing,
              crossAxisSpacing: _gridSpacing,
              mainAxisExtent: tileHeight,
            ),
            delegate: SliverChildBuilderDelegate(
              itemBuilder,
              childCount: itemCount,
              addAutomaticKeepAlives: false,
              addRepaintBoundaries: false,
              addSemanticIndexes: false,
            ),
          ),
          SliverToBoxAdapter(
            child: showLoadMoreFooter
                ? _buildLoadMoreFooter(l10n)
                : const SizedBox(height: 12),
          ),
        ],
      ),
    );
  }

  Widget _buildLoadMoreFooter(AppLocalizations l10n) {
    if (_library.isLoadingPage) {
      return const SizedBox(
        height: _loadMoreFooterHeight,
        child: Center(
          child: SizedBox.square(
            dimension: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (_library.loadMoreErrorMessage != null) {
      return SizedBox(
        height: _loadMoreFooterHeight,
        child: Center(
          child: Material(
            type: MaterialType.transparency,
            child: IconButton(
              tooltip: l10n.retry,
              onPressed: () => _requestLoadMore(retry: true),
              icon: const Icon(Icons.refresh_rounded),
              color: const Color(0xFFFF8A8A),
            ),
          ),
        ),
      );
    }
    return const SizedBox(height: 12);
  }

  Widget _buildLibrarySongTile(
    AppLocalizations l10n,
    Song song, {
    required Set<String> favoriteSongIds,
    required Song? currentSong,
    required Set<Song> queuedSongSet,
    required bool compact,
  }) {
    final DownloadTaskStatus? downloadTaskStatus = _library
        .downloadTaskStatusForSong(song);
    final bool isCurrent = currentSong == song;
    final bool isQueued = queuedSongSet.contains(song);
    final bool isFavorite = favoriteSongIds.contains(song.songId);
    final bool isDownloaded = _library.isSongDownloaded(song);
    final bool showCloudStatus =
        _library.supportsDownload(song) && !isDownloaded;
    final bool hasDownloadTask =
        downloadTaskStatus == DownloadTaskStatus.downloading ||
        downloadTaskStatus == DownloadTaskStatus.paused ||
        downloadTaskStatus == DownloadTaskStatus.failed;
    final double? downloadProgress = _library.downloadProgressForSong(song);
    final bool listenToLiveProgress =
        hasDownloadTask &&
        _library.downloadProgressListenable != null &&
        _library.downloadProgressResolver != null;
    final String languageLabel = _localizedLanguageLabel(l10n, song.language);
    final double actionIconSize = compact ? 14 : 16;
    return SongTile(
      key: ValueKey<String>(
        'library-song-${song.sourceId}-${song.sourceSongId}-${song.songId}',
      ),
      title: song.title,
      subtitle: isCurrent
          ? '${song.artist} · $languageLabel · ${l10n.currentPlayback}'
          : isQueued
          ? '${song.artist} · $languageLabel · ${l10n.queued}'
          : '${song.artist} · $languageLabel',
      l10n: l10n,
      highlighted: isCurrent,
      compact: compact,
      downloadProgress: hasDownloadTask ? downloadProgress : null,
      downloadProgressListenable: listenToLiveProgress
          ? _library.downloadProgressListenable
          : null,
      downloadProgressBuilder: listenToLiveProgress
          ? () => _library.downloadProgressResolver!(song)
          : null,
      progressKey: ValueKey<String>('song-download-progress-${song.songId}'),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (showCloudStatus && !hasDownloadTask) ...<Widget>[
            compact
                ? const SongTileIconButton(
                    icon: Icons.cloud_rounded,
                    iconSize: 14,
                    preserveColorWhenDisabled: true,
                  )
                : const SongTileIconButton(
                    icon: Icons.cloud_rounded,
                    preserveColorWhenDisabled: true,
                  ),
            const SizedBox(width: 4),
          ],
          SongTileIconButton(
            icon: isFavorite
                ? Icons.favorite_rounded
                : Icons.favorite_border_rounded,
            iconSize: actionIconSize,
            color: isFavorite
                ? const Color(0xFFFF7AA2)
                : const Color(0xB8F3DAFF),
            onPressed: () => _libraryCallbacks.onToggleFavorite(song),
          ),
        ],
      ),
      onTap: !isQueued || showCloudStatus
          ? () => _libraryCallbacks.onRequestSong(song)
          : null,
    );
  }

  Widget _buildQueueTile(
    AppLocalizations l10n,
    QueuedSongEntry entry, {
    required bool compact,
  }) {
    final Song song = entry.song;
    final double? downloadProgress = _library.downloadProgressForSong(song);
    final bool listenToLiveProgress =
        downloadProgress != null &&
        _library.downloadProgressListenable != null &&
        _library.downloadProgressResolver != null;
    final double actionIconSize = compact ? 14 : 16;
    final Widget? trailing = entry.isCurrent
        ? null
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (entry.showPinAction) ...<Widget>[
                SongTileIconButton(
                  icon: Icons.vertical_align_top_rounded,
                  iconSize: actionIconSize,
                  onPressed: entry.canPinToTop
                      ? () => _playbackCallbacks.onPrioritizeQueuedSong(song)
                      : null,
                ),
                const SizedBox(width: 4),
              ],
              SongTileIconButton(
                icon: Icons.delete_outline_rounded,
                iconSize: actionIconSize,
                onPressed: () => _playbackCallbacks.onRemoveQueuedSong(song),
              ),
            ],
          );
    final String languageLabel = _localizedLanguageLabel(l10n, song.language);
    return SongTile(
      key: ValueKey<String>(
        'queue-song-${entry.queueIndex}-${song.sourceId}-${song.sourceSongId}',
      ),
      title: song.title,
      subtitle: '${song.artist} · $languageLabel · ${entry.subtitle}',
      l10n: l10n,
      highlighted: entry.isCurrent,
      compact: compact,
      downloadProgress: downloadProgress,
      downloadProgressListenable: listenToLiveProgress
          ? _library.downloadProgressListenable
          : null,
      downloadProgressBuilder: listenToLiveProgress
          ? () => _library.downloadProgressResolver!(song)
          : null,
      progressKey: ValueKey<String>('song-download-progress-${song.songId}'),
      trailing: trailing,
      onTap: entry.isPendingDownload
          ? () => _libraryCallbacks.onRequestSong(song)
          : null,
    );
  }

  List<QueuedSongEntry> _resolveFilteredQueueEntries(AppLocalizations l10n) {
    final String normalizedQuery = _library.searchQuery.trim().toLowerCase();
    final bool hasCurrentPlayback =
        widget.controller.hasMedia && _playback.queuedSongs.isNotEmpty;
    final Iterable<QueuedSongEntry> allEntries = _playback.queuedSongs
        .asMap()
        .entries
        .map((MapEntry<int, Song> entry) {
          final Song song = entry.value;
          final DownloadTaskStatus? downloadTaskStatus = _library
              .downloadTaskStatusForSong(song);
          final bool isPendingDownload =
              _library.supportsDownload(song) &&
              !_library.isSongDownloaded(song);
          final bool isDownloading =
              downloadTaskStatus == DownloadTaskStatus.downloading;
          final bool isPausedDownload =
              downloadTaskStatus == DownloadTaskStatus.paused;
          final bool isFailedDownload =
              downloadTaskStatus == DownloadTaskStatus.failed;
          return QueuedSongEntry(
            song: song,
            queueIndex: entry.key,
            isCurrent: hasCurrentPlayback && entry.key == 0,
            isPendingDownload: isPendingDownload,
            canPinToTop:
                !isPendingDownload && entry.key > (hasCurrentPlayback ? 1 : 0),
            showPinAction: !isPendingDownload,
            subtitle: hasCurrentPlayback && entry.key == 0
                ? l10n.currentPlayback
                : isPendingDownload
                ? (isDownloading
                      ? l10n.downloading
                      : isPausedDownload
                      ? l10n.downloadPaused
                      : isFailedDownload
                      ? l10n.downloadError
                      : l10n.waitingForDownload)
                : l10n.queuePosition(entry.key + (hasCurrentPlayback ? 0 : 1)),
          );
        });
    if (normalizedQuery.isEmpty) {
      return allEntries.toList(growable: false);
    }
    return allEntries
        .where(
          (QueuedSongEntry entry) =>
              matchesSongSearch(entry.song, normalizedQuery),
        )
        .toList(growable: false);
  }
}

String _localizedLanguageLabel(AppLocalizations l10n, String language) {
  return switch (language) {
    '全部' => l10n.allLanguages,
    '国语' => l10n.mandarin,
    '粤语' => l10n.cantonese,
    '闽南语' => l10n.minNan,
    '英语' => l10n.englishLanguage,
    '日语' => l10n.japanese,
    '韩语' => l10n.korean,
    '其它' => l10n.otherLanguage,
    _ => language,
  };
}

String _localizedBreadcrumb(
  AppLocalizations l10n,
  String breadcrumb, {
  bool currentPageOnly = false,
}) {
  final List<String> segments = breadcrumb
      .split(' / ')
      .map((String segment) => segment.trim())
      .where((String segment) => segment.isNotEmpty)
      .map((String segment) => _localizeBreadcrumbSegment(l10n, segment))
      .toList(growable: false);
  if (segments.isEmpty) {
    return '';
  }
  if (currentPageOnly) {
    return segments.last;
  }
  return segments.join(' / ');
}

String _localizeBreadcrumbSegment(AppLocalizations l10n, String segment) {
  return switch (segment) {
    '主页' => l10n.home,
    '歌名' => l10n.songTitle,
    '歌星' => l10n.artist,
    '本地' => l10n.local,
    '收藏' => l10n.favorites,
    '常唱' => l10n.frequent,
    '已点' => l10n.queued,
    '未识别歌手' || '未知歌手' => l10n.unknownArtist,
    _ => segment,
  };
}
