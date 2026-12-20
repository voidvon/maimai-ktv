import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ktv2/ktv2.dart';
import 'package:ktv2/player/android_native_player_controller.dart';
import 'package:ktv2/player/platform_channel/native_player_snapshot.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel methodChannel = MethodChannel('ktv/native_player');
  const MethodChannel eventChannel = MethodChannel('ktv/native_player_events');

  Map<String, Object?>? openResponse;

  Future<void> emitEvent(
    Map<String, Object?> event, {
    bool waitTurn = true,
  }) async {
    final ByteData envelope = const StandardMethodCodec().encodeSuccessEnvelope(
      event,
    );
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage('ktv/native_player_events', envelope, null);
    if (waitTurn) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  setUp(() {
    openResponse = <String, Object?>{
      'isPlaying': true,
      'isPlaybackCompleted': false,
      'hasVideoOutput': false,
      'playbackPositionMs': 0,
      'playbackDurationMs': 60000,
      'videoTrackCount': 1,
      'audioTrackCount': 1,
      'pitchShiftSemitones': 0,
      'selectedAudioChannelCount': 2,
      'textureId': null,
      'videoWidth': 0,
      'videoHeight': 0,
    };
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, (MethodCall call) async {
          if (call.method == 'open') {
            return openResponse;
          }
          return null;
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          eventChannel,
          (MethodCall call) async => null,
        );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(eventChannel, null);
  });

  group('NativePlayerSnapshot', () {
    test('defaults texture fields when omitted for non-Android backends', () {
      final snapshot = NativePlayerSnapshot.fromMap(<Object?, Object?>{
        'isPlaying': true,
        'isPlaybackCompleted': false,
        'hasVideoOutput': true,
        'playbackPositionMs': 1200,
        'playbackDurationMs': 180000,
        'videoTrackCount': 1,
        'audioTrackCount': 2,
        'pitchShiftSemitones': -1,
        'selectedAudioTrackTitle': '原唱',
        'selectedAudioChannelCount': 2,
        'playbackError': null,
      });

      expect(snapshot.textureId, isNull);
      expect(snapshot.videoWidth, 0);
      expect(snapshot.videoHeight, 0);
    });

    test('parses textureId, videoWidth, and videoHeight', () {
      final snapshot = NativePlayerSnapshot.fromMap(<Object?, Object?>{
        'isPlaying': true,
        'isPlaybackCompleted': false,
        'hasVideoOutput': true,
        'playbackPositionMs': 0,
        'playbackDurationMs': 90000,
        'videoTrackCount': 1,
        'audioTrackCount': 1,
        'pitchShiftSemitones': 0,
        'textureId': 42,
        'videoWidth': 1920,
        'videoHeight': 1080,
      });

      expect(snapshot.textureId, 42);
      expect(snapshot.videoWidth, 1920);
      expect(snapshot.videoHeight, 1080);
    });
  });

  group('AndroidNativePlayerController texture output', () {
    test(
      'notifies videoViewListenable on texture and dimension changes but not progress ticks',
      () async {
        final controller = AndroidNativePlayerController();
        var videoViewNotifications = 0;
        var progressNotifications = 0;
        controller.videoViewListenable.addListener(
          () => videoViewNotifications++,
        );
        controller.playbackProgressListenable.addListener(
          () => progressNotifications++,
        );

        await controller.openMedia(
          const MediaSource(
            path: 'content://media/external/video/1',
            displayName: 'demo.mp4',
          ),
        );

        // openMedia sets currentMediaPath (no textureId yet).
        expect(videoViewNotifications, 1);
        expect(controller.textureId, isNull);
        expect(controller.videoWidth, 0);
        expect(controller.videoHeight, 0);

        videoViewNotifications = 0;
        progressNotifications = 0;

        // Progress ticks must not notify videoViewListenable.
        await emitEvent(<String, Object?>{
          'eventKind': 'progress',
          'playbackPositionMs': 900,
          'playbackDurationMs': 60000,
        });
        expect(progressNotifications, 1);
        expect(videoViewNotifications, 0);

        // Texture ID arriving notifies videoViewListenable.
        await emitEvent(<String, Object?>{
          'isPlaying': true,
          'hasVideoOutput': true,
          'playbackPositionMs': 900,
          'playbackDurationMs': 60000,
          'videoTrackCount': 1,
          'audioTrackCount': 1,
          'textureId': 7,
          'videoWidth': 0,
          'videoHeight': 0,
        });
        expect(videoViewNotifications, 1);
        expect(controller.textureId, 7);

        // Unrelated snapshot change with identical textureId/size does not notify videoViewListenable.
        await emitEvent(<String, Object?>{
          'isPlaying': false,
          'hasVideoOutput': true,
          'playbackPositionMs': 1200,
          'playbackDurationMs': 60000,
          'videoTrackCount': 1,
          'audioTrackCount': 1,
          'textureId': 7,
          'videoWidth': 0,
          'videoHeight': 0,
        });
        expect(videoViewNotifications, 1);

        // Dimension update notifies videoViewListenable.
        await emitEvent(<String, Object?>{
          'isPlaying': true,
          'hasVideoOutput': true,
          'playbackPositionMs': 1500,
          'playbackDurationMs': 60000,
          'videoTrackCount': 1,
          'audioTrackCount': 1,
          'textureId': 7,
          'videoWidth': 1080,
          'videoHeight': 1920,
        });
        expect(videoViewNotifications, 2);
        expect(controller.videoWidth, 1080);
        expect(controller.videoHeight, 1920);

        // Texture ID replacement notifies videoViewListenable.
        await emitEvent(<String, Object?>{
          'isPlaying': true,
          'hasVideoOutput': true,
          'playbackPositionMs': 1800,
          'playbackDurationMs': 60000,
          'videoTrackCount': 1,
          'audioTrackCount': 1,
          'textureId': 8,
          'videoWidth': 1080,
          'videoHeight': 1920,
        });
        expect(videoViewNotifications, 3);
        expect(controller.textureId, 8);

        // Clearing media notifies videoViewListenable and resets texture fields.
        await controller.clearMedia();
        expect(videoViewNotifications, 4);
        expect(controller.textureId, isNull);
        expect(controller.videoWidth, 0);
        expect(controller.videoHeight, 0);

        controller.dispose();
      },
    );

    testWidgets(
      'KtvPlayerView renders Texture with AspectRatio and never uses Android PlatformView',
      (WidgetTester tester) async {
        final controller = AndroidNativePlayerController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Center(
              child: SizedBox(
                width: 400,
                height: 400,
                child: KtvPlayerView(
                  controller: controller,
                  placeholder: const Text('empty'),
                ),
              ),
            ),
          ),
        );

        expect(find.text('empty'), findsOneWidget);
        expect(find.byType(Texture), findsNothing);
        expect(find.byType(AndroidViewSurface), findsNothing);
        expect(find.byType(PlatformViewLink), findsNothing);

        // Open media without a textureId yet -> black ColoredBox.
        await controller.openMedia(
          const MediaSource(
            path: 'content://media/external/video/2',
            displayName: 'demo2.mp4',
          ),
        );
        await tester.pump();

        expect(find.text('empty'), findsNothing);
        expect(find.byType(Texture), findsNothing);
        expect(find.byType(AndroidViewSurface), findsNothing);
        expect(find.byType(PlatformViewLink), findsNothing);
        expect(
          find.byWidgetPredicate(
            (Widget widget) =>
                widget is ColoredBox && widget.color == const Color(0xFF000000),
          ),
          findsWidgets,
        );

        // Snapshot with textureId and zero dimensions defaults to 16:9.
        await emitEvent(<String, Object?>{
          'isPlaying': true,
          'hasVideoOutput': true,
          'playbackPositionMs': 0,
          'playbackDurationMs': 60000,
          'videoTrackCount': 1,
          'audioTrackCount': 1,
          'textureId': 11,
          'videoWidth': 0,
          'videoHeight': 0,
        }, waitTurn: false);
        await tester.pump();

        final Texture initialTexture = tester.widget<Texture>(
          find.byType(Texture),
        );
        expect(initialTexture.textureId, 11);
        expect(initialTexture.filterQuality, FilterQuality.low);
        expect(find.byType(AndroidViewSurface), findsNothing);
        expect(find.byType(PlatformViewLink), findsNothing);

        final AspectRatio defaultAspect = tester.widget<AspectRatio>(
          find.byType(AspectRatio),
        );
        expect(defaultAspect.aspectRatio, closeTo(16 / 9, 1e-6));

        // Snapshot with portrait dimensions updates AspectRatio cleanly.
        await emitEvent(<String, Object?>{
          'isPlaying': true,
          'hasVideoOutput': true,
          'playbackPositionMs': 300,
          'playbackDurationMs': 60000,
          'videoTrackCount': 1,
          'audioTrackCount': 1,
          'textureId': 11,
          'videoWidth': 1080,
          'videoHeight': 1920,
        }, waitTurn: false);
        await tester.pump();

        final AspectRatio portraitAspect = tester.widget<AspectRatio>(
          find.byType(AspectRatio),
        );
        expect(portraitAspect.aspectRatio, closeTo(1080 / 1920, 1e-6));

        final Size renderedSize = tester.getSize(find.byType(Texture));
        expect(renderedSize.height, closeTo(400, 1e-4));
        expect(renderedSize.width, closeTo(400 * 1080 / 1920, 1e-4));

        // Snapshot with landscape dimensions updates AspectRatio cleanly.
        await emitEvent(<String, Object?>{
          'isPlaying': true,
          'hasVideoOutput': true,
          'playbackPositionMs': 600,
          'playbackDurationMs': 60000,
          'videoTrackCount': 1,
          'audioTrackCount': 1,
          'textureId': 12,
          'videoWidth': 1920,
          'videoHeight': 1080,
        }, waitTurn: false);
        await tester.pump();

        final Texture updatedTexture = tester.widget<Texture>(
          find.byType(Texture),
        );
        expect(updatedTexture.textureId, 12);
        final Size landscapeSize = tester.getSize(find.byType(Texture));
        expect(landscapeSize.width, closeTo(400, 1e-4));
        expect(landscapeSize.height, closeTo(400 * 1080 / 1920, 1e-4));

        // Clear media returns to placeholder.
        await controller.clearMedia();
        await tester.pump();
        expect(find.text('empty'), findsOneWidget);
        expect(find.byType(Texture), findsNothing);
      },
    );
  });
}
