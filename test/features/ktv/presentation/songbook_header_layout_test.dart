import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maimai_ktv/core/localization/locale_controller.dart';
import 'package:maimai_ktv/core/localization/locale_preference_store.dart';
import 'package:maimai_ktv/core/models/song.dart';
import 'package:maimai_ktv/features/ktv/application/ktv_controller.dart';
import 'package:maimai_ktv/features/ktv/presentation/ktv_shell.dart';
import 'package:maimai_ktv/features/ktv/presentation/songbook_right_column_widgets.dart';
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
  KtvController buildController({List<Song>? songs}) {
    final List<Song> resolvedSongs =
        songs ??
        <Song>[
          buildLocalSong(
            title: '晴天',
            artist: '周杰伦',
            language: '国语',
            mediaPath: '/library/qingtian.mp4',
          ),
          buildLocalSong(
            title: '海阔天空',
            artist: 'Beyond',
            language: '粤语',
            mediaPath: '/library/haikuotiankong.mp4',
          ),
        ];
    return KtvController(
      mediaLibraryRepository: createTestMediaLibraryRepository(
        hasConfiguredAggregatedSources: true,
      ),
      aggregatedLibraryRepository: FakeAggregatedLibraryRepository(
        aggregatedSongs: resolvedSongs,
      ),
      playerController: FakePlayerController(),
      downloadTaskStore: MemoryDownloadTaskStore(),
      playbackSessionStore: MemoryPlaybackSessionStore(),
    );
  }

  UpdateController buildUpdateController() {
    return UpdateController(
      updateService: UpdateService(
        versionSource: _FakeVersionSource(
          AppVersion(displayVersion: '1.0.0-alpha.10', buildNumber: 10),
        ),
        manifestClient: UpdateManifestClient(manifestUri: null),
        platform: AppUpdatePlatform.android,
      ),
      platformAdapter: _FakeUpdatePlatformAdapter(),
    );
  }

  Widget buildTestApp({
    required KtvController controller,
    required UpdateController updateController,
    Locale locale = LocaleController.simplifiedChinese,
  }) {
    final LocaleController localeController = LocaleController(
      preferenceStore: _MemoryLocalePreferenceStore(),
    );
    unawaited(localeController.setLocale(locale));
    addTearDown(localeController.dispose);
    return AnimatedBuilder(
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
    );
  }

  void setViewport(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }

  testWidgets(
    'portrait shows only current page name and places breadcrumb and search field on the same row',
    (WidgetTester tester) async {
      setViewport(tester, const Size(390, 844));
      final KtvController controller = buildController();
      final UpdateController updateController = buildUpdateController();
      addTearDown(controller.dispose);
      addTearDown(updateController.dispose);

      await tester.pumpWidget(
        buildTestApp(
          controller: controller,
          updateController: updateController,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('歌名'));
      await tester.pumpAndSettle();

      expect(find.text('主页 / 歌名'), findsNothing);
      expect(find.text('歌名'), findsOneWidget);
      expect(find.byType(SongBookSearchField), findsOneWidget);

      final Rect backRect = tester.getRect(find.text('返回'));
      final Rect breadcrumbRect = tester.getRect(find.text('歌名'));
      final Rect searchRect = tester.getRect(find.byType(SongBookSearchField));
      final Rect languageTabRect = tester.getRect(find.text('全部'));

      expect(
        breadcrumbRect.center.dy,
        moreOrLessEquals(backRect.center.dy, epsilon: 4),
      );
      expect(
        searchRect.center.dy,
        moreOrLessEquals(breadcrumbRect.center.dy, epsilon: 4),
      );
      expect(breadcrumbRect.left, greaterThan(backRect.right));
      expect(searchRect.left, greaterThan(breadcrumbRect.right));
      expect(languageTabRect.top, greaterThanOrEqualTo(searchRect.bottom));

      await tester.enterText(find.byType(TextField), '晴天');
      await tester.pump(const Duration(milliseconds: 300));
      expect(controller.searchQuery, '晴天');
      expect(find.text('晴天'), findsWidgets);
    },
  );

  testWidgets(
    'portrait displays current artist and queue page names without overflow on narrow screens',
    (WidgetTester tester) async {
      setViewport(tester, const Size(360, 760));
      const String longArtist = '一个特别特别长的摇滚乐队和交响乐团名字';
      final KtvController controller = buildController(
        songs: <Song>[
          buildLocalSong(
            title: '测试歌曲',
            artist: longArtist,
            language: '国语',
            mediaPath: '/library/long-artist.mp4',
          ),
        ],
      );
      final UpdateController updateController = buildUpdateController();
      addTearDown(controller.dispose);
      addTearDown(updateController.dispose);

      await tester.pumpWidget(
        buildTestApp(
          controller: controller,
          updateController: updateController,
        ),
      );
      await tester.pumpAndSettle();

      controller.enterSongBook(mode: SongBookMode.artists);
      await tester.pumpAndSettle();
      expect(find.text('主页 / 歌星'), findsNothing);
      expect(find.text('歌星'), findsOneWidget);

      controller.selectArtist(longArtist);
      await tester.pumpAndSettle();
      expect(find.text('主页 / 歌星 / $longArtist'), findsNothing);
      expect(find.text(longArtist), findsWidgets);
      expect(tester.takeException(), isNull);

      final Rect searchRect = tester.getRect(find.byType(SongBookSearchField));
      expect(searchRect.width, greaterThan(120));

      controller.enterQueueList();
      await tester.pumpAndSettle();
      expect(find.text('主页 / 歌星 / $longArtist / 已点'), findsNothing);
      expect(find.text('已点'), findsOneWidget);
      expect(find.text('全部'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'portrait localizes current-page breadcrumb in English without duplicating search fields on wide portrait',
    (WidgetTester tester) async {
      setViewport(tester, const Size(900, 1280));
      final KtvController controller = buildController();
      final UpdateController updateController = buildUpdateController();
      addTearDown(controller.dispose);
      addTearDown(updateController.dispose);

      await tester.pumpWidget(
        buildTestApp(
          controller: controller,
          updateController: updateController,
          locale: LocaleController.english,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Songs'));
      await tester.pumpAndSettle();

      expect(find.text('Home / Songs'), findsNothing);
      expect(find.text('Songs'), findsOneWidget);
      expect(find.byType(SongBookSearchField), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'landscape keeps full breadcrumb and places it on the same row as song categories',
    (WidgetTester tester) async {
      setViewport(tester, const Size(1280, 720));
      final KtvController controller = buildController();
      final UpdateController updateController = buildUpdateController();
      addTearDown(controller.dispose);
      addTearDown(updateController.dispose);

      await tester.pumpWidget(
        buildTestApp(
          controller: controller,
          updateController: updateController,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('歌名'));
      await tester.pumpAndSettle();

      expect(find.text('主页 / 歌名'), findsOneWidget);
      expect(find.byType(SongBookSearchField), findsOneWidget);

      final Rect backRect = tester.getRect(find.text('返回'));
      final Rect breadcrumbRect = tester.getRect(find.text('主页 / 歌名'));
      final Rect firstCategoryRect = tester.getRect(find.text('全部'));
      final Rect lastCategoryRect = tester.getRect(find.text('其它'));

      expect(
        breadcrumbRect.center.dy,
        moreOrLessEquals(backRect.center.dy, epsilon: 4),
      );
      expect(
        firstCategoryRect.center.dy,
        moreOrLessEquals(breadcrumbRect.center.dy, epsilon: 4),
      );
      expect(
        lastCategoryRect.center.dy,
        moreOrLessEquals(breadcrumbRect.center.dy, epsilon: 4),
      );
      expect(firstCategoryRect.left, greaterThan(breadcrumbRect.right));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'narrow landscape handles long artist breadcrumb and category tabs on one row without overflow',
    (WidgetTester tester) async {
      setViewport(tester, const Size(640, 360));
      const String longArtist = '一个特别特别长的摇滚乐队和交响乐团名字';
      final KtvController controller = buildController(
        songs: <Song>[
          buildLocalSong(
            title: '测试歌曲',
            artist: longArtist,
            language: '国语',
            mediaPath: '/library/long-artist.mp4',
          ),
        ],
      );
      final UpdateController updateController = buildUpdateController();
      addTearDown(controller.dispose);
      addTearDown(updateController.dispose);

      controller.enterSongBook(mode: SongBookMode.artists);
      controller.selectArtist(longArtist);

      await tester.pumpWidget(
        buildTestApp(
          controller: controller,
          updateController: updateController,
        ),
      );
      await tester.pumpAndSettle();

      final Finder breadcrumbFinder = find.text('主页 / 歌星 / $longArtist');
      expect(breadcrumbFinder, findsOneWidget);
      final Rect breadcrumbRect = tester.getRect(breadcrumbFinder);
      final Rect categoryRect = tester.getRect(find.text('全部'));
      expect(
        categoryRect.center.dy,
        moreOrLessEquals(breadcrumbRect.center.dy, epsilon: 4),
      );
      expect(categoryRect.left, greaterThan(breadcrumbRect.right));
      expect(tester.takeException(), isNull);

      controller.enterQueueList();
      await tester.pumpAndSettle();
      expect(find.text('主页 / 歌星 / $longArtist / 已点'), findsOneWidget);
      expect(find.text('全部'), findsNothing);
      expect(tester.takeException(), isNull);
    },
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
  Future<void> writeLanguageTag(String? languageTag) async {
    this.languageTag = languageTag;
  }
}
