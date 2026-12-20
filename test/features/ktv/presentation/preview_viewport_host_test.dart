import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ktv2/ktv2.dart';
import 'package:maimai_ktv/features/ktv/presentation/shared_widgets.dart';
import 'package:maimai_ktv/l10n/generated/app_localizations.dart';

import '../../../test_support/ktv_test_doubles.dart';

void main() {
  testWidgets(
    'Windows preview keeps seek controls outside native video',
    (WidgetTester tester) async {
      final controller = FakePlayerController();
      addTearDown(controller.dispose);
      controller.setState(
        const PlayerState(
          currentMediaPath: 'demo.mp4',
          playbackDuration: Duration(minutes: 4),
          playbackPosition: Duration(minutes: 1),
        ),
      );
      const surfaceKey = ValueKey<String>('native-video-bounds');
      var fullscreen = false;
      var entryCount = 0;
      Widget buildHost() => MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Stack(
            children: <Widget>[
              PreviewViewportHost(
                controller: controller,
                previewSurface: const SizedBox.expand(key: surfaceKey),
                rect: const Rect.fromLTWH(0, 0, 600, 400),
                isFullscreen: fullscreen,
                onEnterFullscreen: () => entryCount++,
                onBackToSongBook: () {},
                onToggleAudioMode: () {},
                onTogglePlayback: () {},
                onRestartPlayback: () {},
                onSkipSong: () {},
              ),
            ],
          ),
        ),
      );

      await tester.pumpWidget(buildHost());
      await tester.pump();
      final videoRect = tester.getRect(find.byKey(surfaceKey));
      final sliderRect = tester.getRect(find.byType(Slider));
      expect(videoRect.bottom, lessThanOrEqualTo(sliderRect.top));
      await tester.tapAt(videoRect.center);
      expect(entryCount, 1);

      await tester.dragFrom(
        Offset(sliderRect.left + sliderRect.width * 0.25, sliderRect.center.dy),
        Offset(sliderRect.width * 0.5, 0),
      );
      await tester.pump();
      expect(controller.playbackProgress, greaterThan(0.65));
      expect(entryCount, 1);

      fullscreen = true;
      await tester.pumpWidget(buildHost());
      await tester.pump();
      final fullscreenVideoRect = tester.getRect(find.byKey(surfaceKey));
      await tester.tapAt(fullscreenVideoRect.center);
      await tester.pumpAndSettle();
      expect(
        tester.getRect(find.byType(FullscreenToolbarButton).first).bottom,
        lessThanOrEqualTo(fullscreenVideoRect.top),
      );
      expect(
        tester.getRect(find.byType(Slider)).top,
        greaterThanOrEqualTo(fullscreenVideoRect.bottom),
      );
      final beforeScrub = controller.playbackProgress;
      await tester.dragFrom(fullscreenVideoRect.center, const Offset(-120, 0));
      await tester.pumpAndSettle();
      expect(controller.playbackProgress, lessThan(beforeScrub - 0.1));
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'Android non-fullscreen preview clips with ClipRRect, skips Material wrapper, and uses RepaintBoundary',
    (WidgetTester tester) async {
      final controller = FakePlayerController();
      addTearDown(controller.dispose);
      controller.setState(
        const PlayerState(
          currentMediaPath: 'demo.mp4',
          playbackDuration: Duration(minutes: 4),
          playbackPosition: Duration(minutes: 1),
        ),
      );
      const surfaceKey = ValueKey<String>('android-video-bounds');

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Stack(
              children: <Widget>[
                const KtvAtmosphereBackground(),
                PreviewViewportHost(
                  controller: controller,
                  previewSurface: const SizedBox.expand(key: surfaceKey),
                  rect: const Rect.fromLTWH(0, 0, 320, 180),
                  isFullscreen: false,
                  onEnterFullscreen: () {},
                  onBackToSongBook: () {},
                  onToggleAudioMode: () {},
                  onTogglePlayback: () {},
                  onRestartPlayback: () {},
                  onSkipSong: () {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      expect(
        find.descendant(
          of: find.byType(PreviewViewportHost),
          matching: find.byType(ClipRRect),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(PreviewViewportHost),
          matching: find.byType(Material),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(PreviewViewportHost),
          matching: find.byType(RepaintBoundary),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(KtvAtmosphereBackground),
          matching: find.byType(RepaintBoundary),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'PreviewViewportHost and PlayerProgressTrack listen to playbackProgressListenable',
    (WidgetTester tester) async {
      final controller = _SplitProgressPlayerController();
      addTearDown(controller.dispose);
      controller.setState(
        const PlayerState(
          currentMediaPath: 'demo.mp4',
          playbackDuration: Duration(seconds: 100),
          playbackPosition: Duration(seconds: 10),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Stack(
              children: <Widget>[
                PreviewViewportHost(
                  controller: controller,
                  previewSurface: const SizedBox.expand(),
                  rect: const Rect.fromLTWH(0, 0, 600, 400),
                  isFullscreen: true,
                  onEnterFullscreen: () {},
                  onBackToSongBook: () {},
                  onToggleAudioMode: () {},
                  onTogglePlayback: () {},
                  onRestartPlayback: () {},
                  onSkipSong: () {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(
        find.byKey(const ValueKey<String>('fullscreen-preview-gesture-target')),
      );
      await tester.pumpAndSettle();

      expect(find.text('0:10'), findsOneWidget);
      expect(tester.widget<Slider>(find.byType(Slider)).value, 0.1);

      controller.updateProgressOnly(const Duration(seconds: 45));
      await tester.pump();

      expect(find.text('0:45'), findsOneWidget);
      expect(tester.widget<Slider>(find.byType(Slider)).value, 0.45);
    },
  );
}

class _SplitProgressPlayerController extends FakePlayerController {
  final ValueNotifier<int> _progressNotifier = ValueNotifier<int>(0);
  PlayerState _localState = const PlayerState();

  @override
  PlayerState get state => _localState;

  @override
  void setState(PlayerState nextState) {
    _localState = nextState;
    notifyListeners();
  }

  @override
  Listenable get playbackProgressListenable => _progressNotifier;

  void updateProgressOnly(Duration position) {
    final PlayerState current = _localState;
    _localState = PlayerState(
      currentMediaPath: current.currentMediaPath,
      isPlaying: current.isPlaying,
      playbackDuration: current.playbackDuration,
      playbackPosition: position,
      audioOutputMode: current.audioOutputMode,
      pitchShiftSemitones: current.pitchShiftSemitones,
    );
    _progressNotifier.value += 1;
  }

  @override
  void dispose() {
    _progressNotifier.dispose();
    super.dispose();
  }
}
