import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maimai_ktv/core/localization/locale_controller.dart';
import 'package:maimai_ktv/core/localization/locale_preference_store.dart';
import 'package:maimai_ktv/core/models/song.dart';
import 'package:maimai_ktv/features/ktv/application/ktv_controller.dart';
import 'package:maimai_ktv/features/ktv/presentation/home_page.dart';
import 'package:maimai_ktv/features/ktv/presentation/ktv_shell.dart';
import 'package:maimai_ktv/features/ktv/presentation/shared_widgets.dart';
import 'package:maimai_ktv/features/ktv/presentation/songbook_contracts.dart';
import 'package:maimai_ktv/features/ktv/presentation/songbook_page.dart';
import 'package:maimai_ktv/features/ktv/presentation/songbook_right_column_widgets.dart';
import 'package:maimai_ktv/features/song_profile/data/song_profile_repository.dart';
import 'package:maimai_ktv/features/update/application/app_version_source.dart';
import 'package:maimai_ktv/features/update/application/update_controller.dart';
import 'package:maimai_ktv/features/update/application/update_platform_adapter.dart';
import 'package:maimai_ktv/features/update/application/update_service.dart';
import 'package:maimai_ktv/features/update/data/update_manifest_client.dart';
import 'package:maimai_ktv/features/update/domain/app_update_info.dart';
import 'package:maimai_ktv/features/update/domain/app_version.dart';
import 'package:maimai_ktv/l10n/generated/app_localizations.dart';

import '../../../test_support/ktv_test_doubles.dart';

void main() {
  testWidgets(
    'HomePreviewCard omits duplicate PlayerProgressTrack by default and wraps in RepaintBoundary',
    (WidgetTester tester) async {
      final FakePlayerController playerController = FakePlayerController();
      addTearDown(playerController.dispose);
      final GlobalKey anchorKey = GlobalKey();

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 320,
              child: HomePreviewCard(
                controller: playerController,
                previewSurface: const HomePreviewPlaceholder(),
                previewAnchorKey: anchorKey,
              ),
            ),
          ),
        ),
      );

      expect(
        find.descendant(
          of: find.byType(HomePreviewCard),
          matching: find.byType(PlayerProgressTrack),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(HomePreviewCard),
          matching: find.byType(RepaintBoundary),
        ),
        findsOneWidget,
      );

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 320,
              child: HomePreviewCard(
                controller: playerController,
                previewSurface: const HomePreviewPlaceholder(),
                previewAnchorKey: anchorKey,
                showProgressTrack: true,
              ),
            ),
          ),
        ),
      );

      expect(
        find.descendant(
          of: find.byType(HomePreviewCard),
          matching: find.byType(PlayerProgressTrack),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'KtvShell skips left column rebuilds on pagination append and language switch while resetting scroll',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final List<Song> songs = <Song>[
        ...List<Song>.generate(
          300,
          (int index) => buildLocalSong(
            title: '国语测试 ${index.toString().padLeft(3, '0')}',
            artist: '测试歌手',
            language: '国语',
            mediaPath: '/library/mandarin-$index.mp4',
          ),
        ),
        ...List<Song>.generate(
          8,
          (int index) => buildLocalSong(
            title: '粤语测试 ${index.toString().padLeft(3, '0')}',
            artist: '粤语歌手',
            language: '粤语',
            mediaPath: '/library/cantonese-$index.mp4',
          ),
        ),
      ];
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
      final UpdateController updateController = _buildUpdateController();
      final LocaleController localeController = LocaleController(
        preferenceStore: _MemoryLocalePreferenceStore(),
      );
      unawaited(localeController.setLocale(LocaleController.simplifiedChinese));
      addTearDown(controller.dispose);
      addTearDown(updateController.dispose);
      addTearDown(localeController.dispose);

      int shellLayoutNotifications = 0;
      int libraryContentNotifications = 0;
      int filterHeaderNotifications = 0;
      controller.shellLayoutListenable.addListener(
        () => shellLayoutNotifications += 1,
      );
      controller.libraryContentListenable.addListener(
        () => libraryContentNotifications += 1,
      );
      controller.filterHeaderListenable.addListener(
        () => filterHeaderNotifications += 1,
      );

      await tester.pumpWidget(
        AnimatedBuilder(
          animation: localeController,
          builder: (BuildContext context, _) => MaterialApp(
            locale: localeController.locale,
            supportedLocales: LocaleController.supportedLocales,
            localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
            ],
            home: KtvShell(
              controller: controller,
              updateController: updateController,
              localeController: localeController,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('歌名'));
      await tester.pumpAndSettle();

      final int loadedBeforeAppend = controller.librarySongs.length;
      final int pageIndexBeforeAppend = controller.libraryPageIndex;
      expect(loadedBeforeAppend, greaterThanOrEqualTo(32));
      expect(controller.hasMoreLibraryItems, isTrue);

      final SongBookLeftColumn leftColumnBefore = tester
          .widget<SongBookLeftColumn>(find.byType(SongBookLeftColumn));
      final SongBookActionRow actionRowBefore = tester
          .widget<SongBookActionRow>(find.byType(SongBookActionRow));
      expect(
        find.ancestor(
          of: find.byType(SongBookLeftColumn),
          matching: find.byType(RepaintBoundary),
        ),
        findsWidgets,
      );

      shellLayoutNotifications = 0;
      libraryContentNotifications = 0;
      filterHeaderNotifications = 0;

      // Append next page via controller and verify shell + left column stay untouched.
      await controller.loadMoreLibraryItems();
      await tester.pump();

      expect(controller.librarySongs.length, greaterThan(loadedBeforeAppend));
      expect(controller.libraryPageIndex, greaterThan(pageIndexBeforeAppend));
      expect(shellLayoutNotifications, 0);
      expect(filterHeaderNotifications, 0);
      expect(libraryContentNotifications, greaterThan(0));
      expect(
        tester.widget<SongBookLeftColumn>(find.byType(SongBookLeftColumn)),
        same(leftColumnBefore),
      );
      expect(
        tester.widget<SongBookActionRow>(find.byType(SongBookActionRow)),
        same(actionRowBefore),
      );

      // Scroll down so we can verify language tab switching resets scroll position.
      final Finder scrollable = find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.byType(Scrollable),
      );
      final ScrollPosition position = tester
          .state<ScrollableState>(scrollable)
          .position;
      position.jumpTo(400);
      await tester.pump();
      expect(position.pixels, 400);

      shellLayoutNotifications = 0;
      libraryContentNotifications = 0;
      filterHeaderNotifications = 0;

      // Switch language tab: updates tab highlight, song list, and resets scroll
      // without firing shellLayoutListenable or rebuilding SongBookLeftColumn.
      await tester.tap(find.text('粤语'));
      await tester.pumpAndSettle();

      expect(shellLayoutNotifications, 0);
      expect(filterHeaderNotifications, greaterThan(0));
      expect(libraryContentNotifications, greaterThan(0));
      expect(
        tester.widget<SongBookLeftColumn>(find.byType(SongBookLeftColumn)),
        same(leftColumnBefore),
      );
      expect(
        tester.widget<SongBookActionRow>(find.byType(SongBookActionRow)),
        same(actionRowBefore),
      );
      expect(
        tester.widget<Text>(find.text('粤语').first).style?.color,
        const Color(0xFFFF625E),
      );
      expect(find.text('粤语测试 000'), findsOneWidget);
      expect(
        tester.state<ScrollableState>(scrollable).position.pixels,
        equals(0),
      );
    },
  );

  testWidgets(
    'SongBookRightColumn resets scroll on page reset driven by contentListenable',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final FakePlayerController playerController = FakePlayerController();
      addTearDown(playerController.dispose);
      final ChangeNotifier contentNotifier = ChangeNotifier();
      addTearDown(contentNotifier.dispose);

      List<Song> songs = List<Song>.generate(
        80,
        (int index) => buildLocalSong(
          title: '歌曲 ${index.toString().padLeft(3, '0')}',
          artist: '歌手',
          mediaPath: '/library/song-$index.mp4',
        ),
      );
      int pageIndex = 1;

      SongBookViewModel buildViewModel() {
        return SongBookViewModel(
          navigation: const SongBookNavigationViewModel(
            route: KtvRoute.songBook,
            songBookMode: SongBookMode.songs,
            libraryScope: LibraryScope.aggregated,
            selectedArtist: null,
            breadcrumbLabel: '主页 / 歌名',
          ),
          library: SongBookLibraryViewModel(
            searchQuery: '',
            selectedLanguage: '全部',
            songs: songs,
            artists: const [],
            favoriteSongIds: const <String>{},
            downloadableSourceIds: const <String>{},
            downloadingSongIds: const <String>{},
            downloadedSongKeys: const <String>{},
            totalCount: songs.length,
            pageIndex: pageIndex,
            hasMore: false,
            hasConfiguredDirectory: true,
            hasConfiguredAggregatedSources: true,
            isScanning: false,
            isLoadingPage: false,
            scanErrorMessage: null,
            loadMoreErrorMessage: null,
          ),
          playback: const SongBookPlaybackViewModel(queuedSongs: <Song>[]),
        );
      }

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SongBookRightColumn(
              controller: playerController,
              viewModel: buildViewModel(),
              contentListenable: contentNotifier,
              viewModelBuilder: buildViewModel,
              callbacks: SongBookCallbacks(
                navigation: SongBookNavigationCallbacks(
                  onBackPressed: _noop,
                  onQueuePressed: _noop,
                  onSelectArtist: _noopString,
                  onSettingsPressed: _noop,
                ),
                library: SongBookLibraryCallbacks(
                  onLanguageSelected: _noopString,
                  onAppendSearchToken: _noopString,
                  onRemoveSearchCharacter: _noop,
                  onClearSearch: _noop,
                  onLoadMore: _noop,
                  onRequestSong: _noopSong,
                  onToggleFavorite: _noopSong,
                  onDownloadSong: _noopSong,
                ),
                playback: SongBookPlaybackCallbacks(
                  onPrioritizeQueuedSong: _noopSong,
                  onRemoveQueuedSong: _noopSong,
                  onToggleAudioMode: _noop,
                  onTogglePlayback: _noop,
                  onRestartPlayback: _noop,
                  onSkipSong: _noop,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final Finder scrollable = find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.byType(Scrollable),
      );
      final ScrollPosition position = tester
          .state<ScrollableState>(scrollable)
          .position;
      position.jumpTo(500);
      await tester.pump();
      expect(position.pixels, 500);

      // Simulate page reset delivered solely through contentListenable.
      pageIndex = 0;
      songs = songs.take(32).toList(growable: false);
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      contentNotifier.notifyListeners();
      await tester.pump();
      await tester.pump();

      expect(
        tester.state<ScrollableState>(scrollable).position.pixels,
        equals(0),
      );
    },
  );
}

UpdateController _buildUpdateController() {
  return UpdateController(
    updateService: UpdateService(
      versionSource: _FakeVersionSource(
        AppVersion(displayVersion: '1.0.0-alpha.7', buildNumber: 7),
      ),
      manifestClient: UpdateManifestClient(manifestUri: null),
      platform: AppUpdatePlatform.android,
    ),
    platformAdapter: _FakeUpdatePlatformAdapter(),
  );
}

class _FakeVersionSource implements AppVersionSource {
  const _FakeVersionSource(this.version);

  final AppVersion version;

  @override
  Future<AppVersion> readCurrentVersion() async => version;
}

class _FakeUpdatePlatformAdapter implements UpdatePlatformAdapter {
  @override
  Future<bool> openReleasePage() async => true;

  @override
  Future<bool> openUpdate(AppUpdateInfo updateInfo) async => true;
}

class _MemoryLocalePreferenceStore implements LocalePreferenceStore {
  String? languageTag;

  @override
  Future<String?> readLanguageTag() async => languageTag;

  @override
  Future<void> writeLanguageTag(String? tag) async {
    languageTag = tag;
  }
}

void _noop() {}

void _noopString(String _) {}

void _noopSong(Song _) {}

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
