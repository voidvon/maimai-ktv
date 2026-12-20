import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ktv2/ktv2.dart';
import 'package:ktv2/player/platform_channel_player_controller.dart';

class _TestPlatformChannelPlayerController
    extends PlatformChannelPlayerController {
  @override
  String get eventErrorPrefix => 'test event error';

  @override
  String get initializingDiagnostics => 'initializing';

  @override
  String get backendDisplayName => 'test backend';

  @override
  Widget buildPlatformVideoView() => const SizedBox.shrink();

  @override
  Future<void> validateMediaPath(String path) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel methodChannel = MethodChannel('ktv/native_player');
  const MethodChannel eventChannel = MethodChannel('ktv/native_player_events');
  final List<MethodCall> methodCalls = <MethodCall>[];
  var failPitchShift = false;

  setUp(() {
    methodCalls.clear();
    failPitchShift = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, (MethodCall call) async {
          methodCalls.add(call);
          if (call.method == 'setPitchShift' && failPitchShift) {
            throw PlatformException(code: 'pitch_failed');
          }
          if (call.method == 'open') {
            return <String, Object?>{
              'isPlaying': false,
              'isPlaybackCompleted': false,
              'hasVideoOutput': false,
              'playbackPositionMs': 0,
              'playbackDurationMs': 0,
              'videoTrackCount': 0,
              'audioTrackCount': 1,
              'selectedAudioChannelCount': 2,
            };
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

  test('openMedia keeps current audio mode before opening', () async {
    final controller = _TestPlatformChannelPlayerController();

    await controller.applyAudioOutputMode(AudioOutputMode.accompaniment);
    expect(controller.audioOutputMode, AudioOutputMode.accompaniment);

    await controller.openMedia(
      const MediaSource(path: '/tmp/demo.mp4', displayName: 'demo'),
    );

    expect(controller.audioOutputMode, AudioOutputMode.accompaniment);
    final MethodCall openCall = methodCalls.firstWhere(
      (MethodCall call) => call.method == 'open',
    );
    expect(
      openCall.arguments,
      containsPair('audioOutputMode', AudioOutputMode.accompaniment.name),
    );

    controller.dispose();
  });

  test('pitch shift is clamped and forwarded while playing', () async {
    final controller = _TestPlatformChannelPlayerController();

    await controller.openMedia(
      const MediaSource(path: '/tmp/demo.mp4', displayName: 'demo'),
    );
    await controller.setPitchShiftSemitones(20);

    expect(
      controller.pitchShiftSemitones,
      PlayerController.maxPitchShiftSemitones,
    );
    final MethodCall pitchCall = methodCalls.firstWhere(
      (MethodCall call) => call.method == 'setPitchShift',
    );
    expect(
      pitchCall.arguments,
      containsPair('semitones', PlayerController.maxPitchShiftSemitones),
    );

    controller.dispose();
  });

  test('pitch shift rolls back when the platform rejects it', () async {
    final controller = _TestPlatformChannelPlayerController();

    await controller.openMedia(
      const MediaSource(path: '/tmp/demo.mp4', displayName: 'demo'),
    );
    await controller.setPitchShiftSemitones(1);
    failPitchShift = true;

    await controller.setPitchShiftSemitones(2);

    expect(controller.pitchShiftSemitones, 1);
    expect(controller.playbackError, contains('变调失败'));

    controller.dispose();
  });

  test('openMedia resets pitch shift for the next song', () async {
    final controller = _TestPlatformChannelPlayerController();

    await controller.openMedia(
      const MediaSource(path: '/tmp/first.mp4', displayName: 'first'),
    );
    await controller.setPitchShiftSemitones(-3);
    expect(controller.pitchShiftSemitones, -3);

    await controller.openMedia(
      const MediaSource(path: '/tmp/second.mp4', displayName: 'second'),
    );

    expect(controller.pitchShiftSemitones, 0);
    final MethodCall openCall = methodCalls.lastWhere(
      (MethodCall call) => call.method == 'open',
    );
    expect(openCall.arguments, containsPair('pitchShiftSemitones', 0));

    controller.dispose();
  });

  test('clearMedia forwards channel call and resets hasMedia', () async {
    final controller = _TestPlatformChannelPlayerController();

    await controller.openMedia(
      const MediaSource(path: '/tmp/demo.mp4', displayName: 'demo'),
    );
    expect(controller.hasMedia, isTrue);

    await controller.clearMedia();

    expect(controller.hasMedia, isFalse);
    expect(
      methodCalls.any((MethodCall call) => call.method == 'clearMedia'),
      isTrue,
    );

    controller.dispose();
  });

  test(
    'progress events notify only playbackProgressListenable while discrete snapshots notify both',
    () async {
      final controller = _TestPlatformChannelPlayerController();
      var controllerNotifications = 0;
      var progressNotifications = 0;
      controller.addListener(() => controllerNotifications++);
      controller.playbackProgressListenable.addListener(
        () => progressNotifications++,
      );

      Future<void> emitEvent(Map<String, Object?> event) async {
        final ByteData envelope = const StandardMethodCodec()
            .encodeSuccessEnvelope(event);
        await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage('ktv/native_player_events', envelope, null);
        await Future<void>.delayed(Duration.zero);
      }

      await controller.openMedia(
        const MediaSource(path: '/tmp/demo.mp4', displayName: 'demo'),
      );
      expect(controllerNotifications, greaterThan(0));
      expect(progressNotifications, equals(controllerNotifications));

      controllerNotifications = 0;
      progressNotifications = 0;

      await emitEvent(<String, Object?>{
        'eventKind': 'progress',
        'playbackPositionMs': 300,
        'playbackDurationMs': 10000,
      });

      expect(controllerNotifications, 0);
      expect(progressNotifications, 1);
      expect(controller.playbackPosition, const Duration(milliseconds: 300));
      expect(controller.playbackDuration, const Duration(milliseconds: 10000));
      expect(controller.playbackProgress, closeTo(0.03, 1e-6));

      await emitEvent(<String, Object?>{
        'eventKind': 'progress',
        'playbackPositionMs': 300,
        'playbackDurationMs': 10000,
      });

      expect(controllerNotifications, 0);
      expect(progressNotifications, 1);

      await emitEvent(<String, Object?>{
        'isPlaying': true,
        'isPlaybackCompleted': false,
        'hasVideoOutput': true,
        'playbackPositionMs': 600,
        'playbackDurationMs': 10000,
        'videoTrackCount': 1,
        'audioTrackCount': 1,
        'selectedAudioChannelCount': 2,
      });

      expect(controllerNotifications, 1);
      expect(progressNotifications, 2);
      expect(controller.isPlaying, isTrue);
      expect(controller.playbackPosition, const Duration(milliseconds: 600));

      controllerNotifications = 0;
      progressNotifications = 0;

      await emitEvent(<String, Object?>{
        'isPlaying': false,
        'isPlaybackCompleted': true,
        'hasVideoOutput': true,
        'playbackPositionMs': 10000,
        'playbackDurationMs': 10000,
        'videoTrackCount': 1,
        'audioTrackCount': 1,
        'selectedAudioChannelCount': 2,
      });

      expect(controllerNotifications, 1);
      expect(progressNotifications, 1);
      expect(controller.isPlaybackCompleted, isTrue);

      controllerNotifications = 0;
      progressNotifications = 0;

      await controller.seekToProgress(0.5);
      expect(controllerNotifications, 1);
      expect(progressNotifications, 1);
      expect(controller.playbackPosition, const Duration(milliseconds: 5000));

      controllerNotifications = 0;
      progressNotifications = 0;

      await controller.clearMedia();
      expect(controllerNotifications, 1);
      expect(progressNotifications, 1);
      expect(controller.hasMedia, isFalse);

      controller.dispose();
    },
  );
}
