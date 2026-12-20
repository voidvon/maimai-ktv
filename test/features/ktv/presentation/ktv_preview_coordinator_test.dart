import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ktv2/ktv2.dart';
import 'package:maimai_ktv/features/ktv/application/ktv_controller.dart';
import 'package:maimai_ktv/features/ktv/application/preview_fullscreen_delegate.dart';
import 'package:maimai_ktv/features/ktv/presentation/ktv_preview_coordinator.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('preview coordinator exposes preview surface and inert sync', (
    WidgetTester tester,
  ) async {
    final KtvPreviewCoordinator coordinator = KtvPreviewCoordinator(
      controller: _TestPlayerController(),
      routeResolver: () => KtvRoute.home,
    );
    addTearDown(() async {
      await coordinator.disposeCoordinator();
      coordinator.dispose();
    });

    expect(coordinator.isPreviewFullscreen, isFalse);
    expect(coordinator.previewViewportRect, isNull);
    expect(coordinator.sharedPreviewSurface, isA<Widget>());

    coordinator.schedulePreviewViewportSync();
    await tester.pump();
    expect(coordinator.isPreviewFullscreen, isFalse);
    expect(coordinator.previewViewportRect, isNull);
  });

  testWidgets('preview coordinator delegates fullscreen platform changes', (
    WidgetTester tester,
  ) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          SystemChannels.platform,
          (MethodCall methodCall) => SynchronousFuture<Object?>(null),
        );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    final FakePreviewFullscreenDelegate fullscreenDelegate =
        FakePreviewFullscreenDelegate();
    final KtvPreviewCoordinator coordinator = KtvPreviewCoordinator(
      controller: _TestPlayerController(),
      routeResolver: () => KtvRoute.home,
      fullscreenDelegate: fullscreenDelegate,
    );
    addTearDown(() async {
      await coordinator.disposeCoordinator();
      coordinator.dispose();
    });

    await coordinator.enterPreviewFullscreen();
    await tester.pump();
    await coordinator.exitPreviewFullscreen();

    expect(fullscreenDelegate.values, <bool>[true, false]);
  });

  testWidgets(
    'preview coordinator restores portrait orientation after fullscreen exit',
    (WidgetTester tester) async {
      final List<List<String>> orientationCalls = <List<String>>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (
            MethodCall methodCall,
          ) {
            if (methodCall.method == 'SystemChrome.setPreferredOrientations') {
              final List<dynamic> arguments =
                  methodCall.arguments as List<dynamic>;
              orientationCalls.add(arguments.cast<String>());
            }
            return SynchronousFuture<Object?>(null);
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      final KtvPreviewCoordinator coordinator = KtvPreviewCoordinator(
        controller: _TestPlayerController(),
        routeResolver: () => KtvRoute.home,
        fullscreenDelegate: FakePreviewFullscreenDelegate(),
      );
      addTearDown(() async {
        await coordinator.disposeCoordinator();
        coordinator.dispose();
      });

      await coordinator.enterPreviewFullscreen(
        entryOrientation: Orientation.portrait,
      );
      await coordinator.exitPreviewFullscreen();

      expect(orientationCalls.length, greaterThanOrEqualTo(3));
      expect(orientationCalls[orientationCalls.length - 2], <String>[
        'DeviceOrientation.portraitUp',
        'DeviceOrientation.portraitDown',
      ]);
      expect(orientationCalls.last, isEmpty);
    },
  );

  testWidgets(
    'dispose before scheduled post-frame viewport sync does not throw or notify',
    (WidgetTester tester) async {
      final KtvPreviewCoordinator coordinator = KtvPreviewCoordinator(
        controller: _TestPlayerController(),
        routeResolver: () => KtvRoute.home,
      );
      int notifications = 0;
      coordinator.addListener(() => notifications += 1);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 800,
            height: 600,
            child: Stack(
              key: coordinator.shellStackKey,
              children: <Widget>[
                Positioned(
                  left: 16,
                  top: 24,
                  width: 320,
                  height: 180,
                  child: SizedBox(key: coordinator.previewAnchorKey),
                ),
              ],
            ),
          ),
        ),
      );

      coordinator.schedulePreviewViewportSync();
      coordinator.dispose();

      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(notifications, 0);
      expect(coordinator.previewViewportRect, isNull);
    },
  );

  testWidgets(
    'dispose during in-flight enterPreviewFullscreen does not throw or apply platform state',
    (WidgetTester tester) async {
      final List<String> platformMethods = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (
            MethodCall methodCall,
          ) {
            platformMethods.add(methodCall.method);
            return SynchronousFuture<Object?>(null);
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      final Completer<void> enterCompleter = Completer<void>();
      final KtvPreviewCoordinator coordinator = KtvPreviewCoordinator(
        controller: _TestPlayerController(),
        routeResolver: () => KtvRoute.home,
        fullscreenDelegate: _CompleterPreviewFullscreenDelegate(
          onSetFullscreen: (_) => enterCompleter.future,
        ),
      );

      final Future<void> enterFuture = coordinator.enterPreviewFullscreen();
      coordinator.dispose();
      enterCompleter.complete();

      await enterFuture;
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(platformMethods, isEmpty);
    },
  );

  testWidgets(
    'dispose during in-flight exitPreviewFullscreen does not throw or restore orientation',
    (WidgetTester tester) async {
      final List<String> platformMethods = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (
            MethodCall methodCall,
          ) {
            platformMethods.add(methodCall.method);
            return SynchronousFuture<Object?>(null);
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      final Completer<void> exitCompleter = Completer<void>();
      final KtvPreviewCoordinator coordinator = KtvPreviewCoordinator(
        controller: _TestPlayerController(),
        routeResolver: () => KtvRoute.home,
        fullscreenDelegate: _CompleterPreviewFullscreenDelegate(
          onSetFullscreen: (bool enabled) =>
              enabled ? Future<void>.value() : exitCompleter.future,
        ),
      );

      await coordinator.enterPreviewFullscreen(
        entryOrientation: Orientation.portrait,
      );
      await tester.pump();
      platformMethods.clear();

      final Future<void> exitFuture = coordinator.exitPreviewFullscreen();
      coordinator.dispose();
      exitCompleter.complete();

      await exitFuture;
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(platformMethods, isEmpty);
    },
  );
}

class _TestPlayerController extends PlayerController {
  @override
  PlayerState get state => const PlayerState();

  @override
  Widget? buildVideoView() => const SizedBox.shrink();

  @override
  Future<void> openMedia(MediaSource source) async {}

  @override
  Future<void> seekToProgress(double progress) async {}

  @override
  Future<void> setPitchShiftSemitones(int semitones) async {}

  @override
  Future<void> togglePlayback() async {}

  @override
  Future<void> applyAudioOutputMode(AudioOutputMode mode) async {}
}

class FakePreviewFullscreenDelegate extends PreviewFullscreenDelegate {
  final List<bool> values = <bool>[];

  @override
  Future<void> setVideoFullscreen({required bool enabled}) async {
    values.add(enabled);
  }
}

class _CompleterPreviewFullscreenDelegate extends PreviewFullscreenDelegate {
  _CompleterPreviewFullscreenDelegate({required this.onSetFullscreen});

  final Future<void> Function(bool enabled) onSetFullscreen;

  @override
  Future<void> setVideoFullscreen({required bool enabled}) {
    return onSetFullscreen(enabled);
  }
}
