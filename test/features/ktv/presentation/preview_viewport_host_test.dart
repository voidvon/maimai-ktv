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
}
