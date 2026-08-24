import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ktv2/ktv2.dart';
import 'package:maimai_ktv/features/cast/application/cast_controller.dart';
import 'package:maimai_ktv/features/cast/application/cast_player_controller.dart';
import 'package:maimai_ktv/features/cast/application/cast_state.dart';
import 'package:maimai_ktv/features/cast/data/cast_platform.dart';

void main() {
  test('initializes from the native snapshot', () async {
    final _FakeCastPlatform platform = _FakeCastPlatform(
      initialState: _remoteSnapshot(isConnected: false),
    );
    final CastController controller = CastController(platform: platform);
    addTearDown(controller.dispose);
    addTearDown(platform.close);

    await controller.initialize();

    expect(controller.state.isSupported, isTrue);
    expect(controller.state.isConnected, isFalse);
    expect(platform.calls.single.method, 'snapshot');
  });

  test('ignores snapshots older than the latest applied revision', () {
    final CastState current = const CastState().applySnapshot(
      _remoteSnapshot(
        revision: 4,
        isConnected: true,
        playbackPositionMs: 42000,
      ),
    );

    final CastState result = current.applySnapshot(
      _remoteSnapshot(revision: 3, isConnected: false, playbackPositionMs: 0),
    );

    expect(identical(result, current), isTrue);
    expect(result.isConnected, isTrue);
    expect(result.playbackPosition, const Duration(seconds: 42));
  });

  test(
    'rapid switches retry the latest mode after an older load fails',
    () async {
      final _FakeCastPlatform platform = _FakeCastPlatform(
        initialState: _remoteSnapshot(
          isConnected: true,
          hasRemoteMedia: true,
          isPlaying: true,
          playbackPositionMs: 42000,
          playbackDurationMs: 240000,
        ),
      );
      final List<Completer<Map<Object?, Object?>?>> pendingLoads =
          <Completer<Map<Object?, Object?>?>>[];
      platform.handlers['load'] = (Map<String, Object?>? arguments) {
        final Completer<Map<Object?, Object?>?> completer =
            Completer<Map<Object?, Object?>?>();
        pendingLoads.add(completer);
        return completer.future;
      };
      final CastController controller = CastController(platform: platform);
      addTearDown(controller.dispose);
      addTearDown(platform.close);
      await controller.initialize();

      final Future<void> first = controller.switchAudioOutputMode(
        AudioOutputMode.accompaniment,
      );
      await _waitFor(() => pendingLoads.length == 1);
      final Future<void> middle = controller.switchAudioOutputMode(
        AudioOutputMode.original,
      );
      final Future<void> latest = controller.switchAudioOutputMode(
        AudioOutputMode.accompaniment,
      );

      pendingLoads.first.completeError(
        PlatformException(code: 'load_failed', message: 'first failed'),
      );
      await _waitFor(() => pendingLoads.length == 2);
      pendingLoads[1].complete(
        platform.update(<Object?, Object?>{
          'audioOutputMode': AudioOutputMode.accompaniment.name,
          'hasRemoteMedia': true,
          'isPlaying': false,
          'isBuffering': true,
          'playbackPositionMs': 0,
          'error': null,
        }),
      );

      await Future.wait(<Future<void>>[first, middle, latest]);

      final List<_PlatformCall> loads = platform.calls
          .where((_PlatformCall call) => call.method == 'load')
          .toList();
      expect(loads, hasLength(2));
      expect(
        loads.map((_PlatformCall call) => call.arguments!['audioOutputMode']),
        everyElement(AudioOutputMode.accompaniment.name),
      );
      expect(
        loads.map((_PlatformCall call) => call.arguments!['positionMs'] as int),
        everyElement(greaterThanOrEqualTo(42000)),
      );
      expect(controller.state.audioOutputMode, AudioOutputMode.accompaniment);
      expect(
        controller.state.playbackPosition,
        greaterThanOrEqualTo(const Duration(seconds: 42)),
      );
      expect(controller.state.error, isNull);
    },
  );

  test('connected player prepares and loads the current local song', () async {
    final _PlayerHarness harness = await _PlayerHarness.create();
    addTearDown(harness.dispose);

    expect(harness.player.remoteOwnsPlayback, isTrue);
    expect(harness.player.resumedExistingSessionOnLastOpen, isFalse);
    expect(harness.local.isPlaying, isFalse);
    final _PlatformCall prepare = harness.platform.calls.firstWhere(
      (_PlatformCall call) => call.method == 'prepare',
    );
    final _PlatformCall load = harness.platform.calls.firstWhere(
      (_PlatformCall call) => call.method == 'load',
    );
    expect(prepare.arguments!['path'], '/music/song.mp4');
    expect(prepare.arguments!['pitchShiftSemitones'], 0);
    expect(load.arguments!['audioOutputMode'], 'original');
    expect(load.arguments!['positionMs'], 60000);
    expect(load.arguments!['autoplay'], isTrue);
  });

  test('new Flutter controller adopts process-scoped remote media', () async {
    final _FakeCastPlatform platform = _FakeCastPlatform(
      initialState: _remoteSnapshot(
        isConnected: true,
        hasRemoteMedia: true,
        activeSourcePath: '/music/song.mp4',
        isPlaying: true,
        playbackPositionMs: 90000,
        playbackDurationMs: 240000,
        audioOutputMode: AudioOutputMode.accompaniment.name,
      ),
    );
    final CastController cast = CastController(platform: platform);
    await cast.initialize();
    final _RecordingPlayerController local = _RecordingPlayerController();
    final CastPlayerController player = CastPlayerController(
      localController: local,
      castController: cast,
    );
    addTearDown(player.dispose);
    addTearDown(cast.dispose);
    addTearDown(platform.close);

    await player.openMedia(
      const MediaSource(path: '/music/song.mp4', displayName: 'Song'),
    );

    expect(player.remoteOwnsPlayback, isTrue);
    expect(player.resumedExistingSessionOnLastOpen, isTrue);
    expect(local.isPlaying, isFalse);
    expect(local.audioOutputMode, AudioOutputMode.accompaniment);
    expect(
      platform.calls.where(
        (_PlatformCall call) =>
            call.method == 'prepare' || call.method == 'load',
      ),
      isEmpty,
    );
    expect(player.playbackPosition, const Duration(seconds: 90));
  });

  test('new Flutter controller clears a different remote source', () async {
    final _FakeCastPlatform platform = _FakeCastPlatform(
      initialState: _remoteSnapshot(
        isConnected: true,
        hasRemoteMedia: true,
        activeSourcePath: '/music/old.mp4',
        isPlaying: true,
        playbackPositionMs: 90000,
        playbackDurationMs: 240000,
      ),
    );
    final Completer<Map<Object?, Object?>?> clearGate =
        Completer<Map<Object?, Object?>?>();
    platform.handlers['clearRemoteMedia'] = (Map<String, Object?>? arguments) =>
        clearGate.future;
    platform.handlers['prepare'] = (Map<String, Object?>? arguments) async {
      return platform.update(<Object?, Object?>{
        'isPrepared': true,
        'isPreparing': false,
        'preparationProgress': 100,
      });
    };
    platform.handlers['load'] = (Map<String, Object?>? arguments) async {
      return platform.update(<Object?, Object?>{
        'isPrepared': true,
        'hasRemoteMedia': true,
        'activeSourcePath': '/music/new.mp4',
        'isPlaying': arguments!['autoplay'] as bool,
        'playbackPositionMs': arguments['positionMs'] as int,
        'playbackDurationMs': 240000,
      });
    };
    final CastController cast = CastController(platform: platform);
    await cast.initialize();
    final _RecordingPlayerController local = _RecordingPlayerController();
    final CastPlayerController player = CastPlayerController(
      localController: local,
      castController: cast,
    );
    addTearDown(player.dispose);
    addTearDown(cast.dispose);
    addTearDown(platform.close);

    final Future<void> opening = player.openMedia(
      const MediaSource(path: '/music/new.mp4', displayName: 'New'),
    );
    await _waitFor(
      () => platform.calls.any(
        (_PlatformCall call) => call.method == 'clearRemoteMedia',
      ),
    );

    expect(local.openedPaths, isEmpty);
    clearGate.complete(
      platform.update(<Object?, Object?>{
        'isPreparing': false,
        'isPrepared': false,
        'hasRemoteMedia': false,
        'activeSourcePath': null,
        'isPlaying': false,
        'playbackPositionMs': 0,
        'playbackDurationMs': 0,
      }),
    );
    await opening;

    final List<String> castMethods = platform.calls
        .map((_PlatformCall call) => call.method)
        .where(
          (String method) =>
              method == 'clearRemoteMedia' ||
              method == 'prepare' ||
              method == 'load',
        )
        .toList();
    expect(castMethods, <String>['clearRemoteMedia', 'prepare', 'load']);
    expect(local.currentMediaPath, '/music/new.mp4');
    expect(player.remoteOwnsPlayback, isTrue);
  });

  test('handoff pauses locally and keeps its pre-processing anchor', () async {
    final _FakeCastPlatform platform = _FakeCastPlatform(
      initialState: _remoteSnapshot(isConnected: false),
    );
    final Completer<Map<Object?, Object?>?> prepareGate =
        Completer<Map<Object?, Object?>?>();
    platform.handlers['prepare'] = (Map<String, Object?>? arguments) =>
        prepareGate.future;
    platform.handlers['load'] = (Map<String, Object?>? arguments) async {
      final _PlatformCall latestPrepare = platform.calls.lastWhere(
        (_PlatformCall call) => call.method == 'prepare',
      );
      return platform.update(<Object?, Object?>{
        'isPrepared': true,
        'hasRemoteMedia': true,
        'activeSourcePath': latestPrepare.arguments!['path'] as String,
        'isPlaying': arguments!['autoplay'] as bool,
        'isBuffering': false,
        'playbackPositionMs': arguments['positionMs'] as int,
        'playbackDurationMs': 240000,
        'audioOutputMode': arguments['audioOutputMode'] as String,
        'error': null,
      });
    };
    final CastController cast = CastController(platform: platform);
    await cast.initialize();
    final _RecordingPlayerController local = _RecordingPlayerController();
    final CastPlayerController player = CastPlayerController(
      localController: local,
      castController: cast,
    );
    addTearDown(player.dispose);
    addTearDown(cast.dispose);
    addTearDown(platform.close);
    await player.openMedia(
      const MediaSource(path: '/music/song.mp4', displayName: 'Song'),
    );
    local.setPlaybackPosition(const Duration(seconds: 60));

    platform.emit(<Object?, Object?>{
      'isConnected': true,
      'deviceName': 'Living Room TV',
      'hasRemoteMedia': false,
    });
    await _waitFor(
      () =>
          platform.calls.any((_PlatformCall call) => call.method == 'prepare'),
    );

    expect(local.isPlaying, isFalse);
    local.setPlaybackPosition(const Duration(minutes: 4));
    prepareGate.complete(
      platform.update(<Object?, Object?>{
        'isPrepared': true,
        'isPreparing': false,
        'preparationProgress': 100,
      }),
    );
    await _waitFor(() => player.remoteOwnsPlayback);

    final _PlatformCall load = platform.calls.lastWhere(
      (_PlatformCall call) => call.method == 'load',
    );
    expect(load.arguments!['positionMs'], 60000);
    expect(load.arguments!['autoplay'], isTrue);
    expect(local.isPlaying, isFalse);
  });

  test('failed preparation resumes playback on the phone', () async {
    final _FakeCastPlatform platform = _FakeCastPlatform(
      initialState: _remoteSnapshot(isConnected: false),
    );
    final Completer<Map<Object?, Object?>?> prepareGate =
        Completer<Map<Object?, Object?>?>();
    platform.handlers['prepare'] = (Map<String, Object?>? arguments) =>
        prepareGate.future;
    final CastController cast = CastController(platform: platform);
    await cast.initialize();
    final _RecordingPlayerController local = _RecordingPlayerController();
    final CastPlayerController player = CastPlayerController(
      localController: local,
      castController: cast,
    );
    addTearDown(player.dispose);
    addTearDown(cast.dispose);
    addTearDown(platform.close);
    await player.openMedia(
      const MediaSource(path: '/music/song.mp4', displayName: 'Song'),
    );
    local.setPlaybackPosition(const Duration(seconds: 75));

    platform.emit(<Object?, Object?>{
      'isConnected': true,
      'deviceName': 'Living Room TV',
      'hasRemoteMedia': false,
    });
    await _waitFor(() => !local.isPlaying);
    prepareGate.completeError(
      PlatformException(code: 'prepare_failed', message: 'conversion failed'),
    );
    await _waitFor(() => local.isPlaying);

    expect(player.remoteOwnsPlayback, isFalse);
    expect(local.playbackPosition, const Duration(seconds: 75));
    expect(
      platform.calls.where((_PlatformCall call) => call.method == 'load'),
      isEmpty,
    );
  });

  test(
    'opening the next cast song stops old remote media before prepare',
    () async {
      final _PlayerHarness harness = await _PlayerHarness.create();
      addTearDown(harness.dispose);
      final Completer<Map<Object?, Object?>?> prepareGate =
          Completer<Map<Object?, Object?>?>();
      harness.platform.handlers['prepare'] =
          (Map<String, Object?>? arguments) => prepareGate.future;

      final Future<void> opening = harness.player.openMedia(
        const MediaSource(path: '/music/next.mp4', displayName: 'Next'),
      );
      await _waitFor(
        () =>
            harness.platform.calls
                .where((_PlatformCall call) => call.method == 'prepare')
                .length ==
            2,
      );

      final List<String> castMethods = harness.platform.calls
          .map((_PlatformCall call) => call.method)
          .where(
            (String method) =>
                method == 'clearRemoteMedia' || method == 'prepare',
          )
          .toList();
      expect(castMethods, <String>['prepare', 'clearRemoteMedia', 'prepare']);
      expect(harness.local.currentMediaPath, '/music/next.mp4');
      expect(harness.local.isPlaying, isFalse);

      prepareGate.complete(
        harness.platform.update(<Object?, Object?>{
          'isPrepared': true,
          'isPreparing': false,
          'preparationProgress': 100,
          'error': null,
        }),
      );
      await opening;

      final _PlatformCall load = harness.platform.calls.lastWhere(
        (_PlatformCall call) => call.method == 'load',
      );
      expect(load.arguments!['positionMs'], 0);
      expect(load.arguments!['autoplay'], isTrue);
      expect(harness.player.remoteOwnsPlayback, isTrue);
    },
  );

  test(
    'disconnect during remote clear does not cancel opening next song',
    () async {
      final _PlayerHarness harness = await _PlayerHarness.create();
      addTearDown(harness.dispose);
      final Completer<Map<Object?, Object?>?> clearGate =
          Completer<Map<Object?, Object?>?>();
      harness.platform.handlers['clearRemoteMedia'] =
          (Map<String, Object?>? arguments) => clearGate.future;

      final Future<void> opening = harness.player.openMedia(
        const MediaSource(path: '/music/next.mp4', displayName: 'Next'),
      );
      await _waitFor(
        () => harness.platform.calls.any(
          (_PlatformCall call) => call.method == 'clearRemoteMedia',
        ),
      );
      harness.platform.emit(<Object?, Object?>{
        'isConnected': false,
        'hasRemoteMedia': false,
        'isPlaying': false,
        'playbackPositionMs': 0,
        'playbackDurationMs': 0,
      });
      clearGate.completeError(
        PlatformException(code: 'cast_disconnected', message: 'disconnected'),
      );

      await opening;

      expect(harness.local.currentMediaPath, '/music/next.mp4');
      expect(harness.local.isPlaying, isTrue);
      expect(harness.player.remoteOwnsPlayback, isFalse);
    },
  );

  test('connection waits until local open has established autoplay', () async {
    final _FakeCastPlatform platform = _FakeCastPlatform(
      initialState: _remoteSnapshot(isConnected: false),
    );
    platform.handlers['prepare'] = (Map<String, Object?>? arguments) async {
      return platform.update(<Object?, Object?>{
        'isPrepared': true,
        'isPreparing': false,
        'preparationProgress': 100,
      });
    };
    platform.handlers['load'] = (Map<String, Object?>? arguments) async {
      final _PlatformCall latestPrepare = platform.calls.lastWhere(
        (_PlatformCall call) => call.method == 'prepare',
      );
      return platform.update(<Object?, Object?>{
        'isPrepared': true,
        'hasRemoteMedia': true,
        'activeSourcePath': latestPrepare.arguments!['path'] as String,
        'isPlaying': arguments!['autoplay'] as bool,
        'playbackPositionMs': arguments['positionMs'] as int,
        'playbackDurationMs': 240000,
        'audioOutputMode': arguments['audioOutputMode'] as String,
      });
    };
    final CastController cast = CastController(platform: platform);
    await cast.initialize();
    final _RecordingPlayerController local = _RecordingPlayerController();
    final Completer<void> openGate = Completer<void>();
    local.openGate = openGate;
    final CastPlayerController player = CastPlayerController(
      localController: local,
      castController: cast,
    );
    addTearDown(player.dispose);
    addTearDown(cast.dispose);
    addTearDown(platform.close);

    final Future<void> opening = player.openMedia(
      const MediaSource(path: '/music/song.mp4', displayName: 'Song'),
    );
    await _waitFor(() => local.currentMediaPath == '/music/song.mp4');
    expect(local.isPlaying, isFalse);
    platform.emit(<Object?, Object?>{
      'isConnected': true,
      'deviceName': 'Living Room TV',
      'hasRemoteMedia': false,
    });
    openGate.complete();
    await opening;

    final _PlatformCall load = platform.calls.lastWhere(
      (_PlatformCall call) => call.method == 'load',
    );
    expect(load.arguments!['autoplay'], isTrue);
    expect(player.remoteOwnsPlayback, isTrue);
    expect(local.isPlaying, isFalse);
  });

  test(
    'failed remote clear disconnects before starting the next song',
    () async {
      final _PlayerHarness harness = await _PlayerHarness.create();
      addTearDown(harness.dispose);
      harness.platform.handlers['clearRemoteMedia'] =
          (Map<String, Object?>? arguments) async {
            throw PlatformException(
              code: 'clear_failed',
              message: 'clear failed',
            );
          };
      harness.platform.handlers['disconnect'] =
          (Map<String, Object?>? arguments) async {
            return harness.platform.update(<Object?, Object?>{
              'isConnected': false,
              'deviceName': null,
              'hasRemoteMedia': false,
              'isPlaying': false,
              'playbackPositionMs': 0,
              'playbackDurationMs': 0,
            });
          };

      await harness.player.openMedia(
        const MediaSource(path: '/music/next.mp4', displayName: 'Next'),
      );

      expect(
        harness.platform.calls.any(
          (_PlatformCall call) => call.method == 'disconnect',
        ),
        isTrue,
      );
      expect(harness.local.currentMediaPath, '/music/next.mp4');
      expect(harness.local.isPlaying, isTrue);
      expect(harness.player.remoteOwnsPlayback, isFalse);
    },
  );

  test('failed clear and disconnect keep the old remote song', () async {
    final _PlayerHarness harness = await _PlayerHarness.create();
    addTearDown(harness.dispose);
    harness.platform.handlers['clearRemoteMedia'] =
        (Map<String, Object?>? arguments) async {
          throw PlatformException(
            code: 'clear_failed',
            message: 'clear failed',
          );
        };
    harness.platform.handlers['disconnect'] =
        (Map<String, Object?>? arguments) async {
          throw PlatformException(
            code: 'disconnect_failed',
            message: 'disconnect failed',
          );
        };

    await expectLater(
      harness.player.openMedia(
        const MediaSource(path: '/music/next.mp4', displayName: 'Next'),
      ),
      throwsA(isA<CastOperationException>()),
    );

    expect(harness.local.currentMediaPath, '/music/song.mp4');
    expect(harness.player.remoteOwnsPlayback, isTrue);
  });

  test(
    'reconnect during recovery preserves pending handoff autoplay',
    () async {
      final _FakeCastPlatform platform = _FakeCastPlatform(
        initialState: _remoteSnapshot(isConnected: false),
      );
      final List<Completer<Map<Object?, Object?>?>> pendingPrepares =
          <Completer<Map<Object?, Object?>?>>[];
      platform.handlers['prepare'] = (Map<String, Object?>? arguments) {
        platform.emit(<Object?, Object?>{
          'isPreparing': true,
          'preparationProgress': 0,
        });
        final Completer<Map<Object?, Object?>?> completer =
            Completer<Map<Object?, Object?>?>();
        pendingPrepares.add(completer);
        return completer.future;
      };
      platform.handlers['load'] = (Map<String, Object?>? arguments) async {
        return platform.update(<Object?, Object?>{
          'isPreparing': false,
          'isPrepared': true,
          'hasRemoteMedia': true,
          'isPlaying': arguments!['autoplay'] as bool,
          'playbackPositionMs': arguments['positionMs'] as int,
          'playbackDurationMs': 240000,
          'audioOutputMode': arguments['audioOutputMode'] as String,
        });
      };
      final CastController cast = CastController(platform: platform);
      await cast.initialize();
      final _RecordingPlayerController local = _RecordingPlayerController();
      final CastPlayerController player = CastPlayerController(
        localController: local,
        castController: cast,
      );
      addTearDown(player.dispose);
      addTearDown(cast.dispose);
      addTearDown(platform.close);
      await player.openMedia(
        const MediaSource(path: '/music/song.mp4', displayName: 'Song'),
      );
      local.setPlaybackPosition(const Duration(seconds: 60));

      platform.emit(<Object?, Object?>{
        'isConnected': true,
        'deviceName': 'Living Room TV',
      });
      await _waitFor(() => pendingPrepares.length == 1 && !local.isPlaying);
      final Completer<void> seekGate = Completer<void>();
      local.seekGate = seekGate;
      platform.emit(<Object?, Object?>{
        'isConnected': false,
        'hasRemoteMedia': false,
        'isPlaying': false,
        'playbackPositionMs': 0,
        'playbackDurationMs': 0,
      });
      await _waitFor(() => local.seekCalls == 1);
      pendingPrepares.first.completeError(
        PlatformException(code: 'cast_disconnected', message: 'disconnected'),
      );
      platform.emit(<Object?, Object?>{
        'isConnected': true,
        'deviceName': 'Living Room TV',
      });
      seekGate.complete();
      await _waitFor(() => pendingPrepares.length == 2);
      pendingPrepares[1].complete(
        platform.update(<Object?, Object?>{
          'isPreparing': false,
          'isPrepared': true,
          'preparationProgress': 100,
          'error': null,
        }),
      );
      await _waitFor(() => player.remoteOwnsPlayback);

      final _PlatformCall load = platform.calls.lastWhere(
        (_PlatformCall call) => call.method == 'load',
      );
      expect(load.arguments!['positionMs'], 60000);
      expect(load.arguments!['autoplay'], isTrue);
      expect(local.isPlaying, isFalse);
    },
  );

  test('pitch change during handoff restarts with latest pitch', () async {
    final _FakeCastPlatform platform = _FakeCastPlatform(
      initialState: _remoteSnapshot(isConnected: false),
    );
    final List<Completer<Map<Object?, Object?>?>> pendingPrepares =
        <Completer<Map<Object?, Object?>?>>[];
    platform.handlers['prepare'] = (Map<String, Object?>? arguments) {
      final Completer<Map<Object?, Object?>?> completer =
          Completer<Map<Object?, Object?>?>();
      pendingPrepares.add(completer);
      if (pendingPrepares.length == 2 && !pendingPrepares.first.isCompleted) {
        pendingPrepares.first.completeError(
          PlatformException(code: 'prepare_replaced', message: 'superseded'),
        );
      }
      return completer.future;
    };
    platform.handlers['load'] = (Map<String, Object?>? arguments) async {
      return platform.update(<Object?, Object?>{
        'isPreparing': false,
        'isPrepared': true,
        'hasRemoteMedia': true,
        'isPlaying': arguments!['autoplay'] as bool,
        'playbackPositionMs': arguments['positionMs'] as int,
        'playbackDurationMs': 240000,
        'audioOutputMode': arguments['audioOutputMode'] as String,
      });
    };
    final CastController cast = CastController(platform: platform);
    await cast.initialize();
    final _RecordingPlayerController local = _RecordingPlayerController();
    final CastPlayerController player = CastPlayerController(
      localController: local,
      castController: cast,
    );
    addTearDown(player.dispose);
    addTearDown(cast.dispose);
    addTearDown(platform.close);
    await player.openMedia(
      const MediaSource(path: '/music/song.mp4', displayName: 'Song'),
    );
    platform.emit(<Object?, Object?>{
      'isConnected': true,
      'deviceName': 'Living Room TV',
    });
    await _waitFor(() => pendingPrepares.length == 1 && !local.isPlaying);

    final Future<void> pitchChange = player.setPitchShiftSemitones(2);
    await _waitFor(() => pendingPrepares.length == 2);
    pendingPrepares[1].complete(
      platform.update(<Object?, Object?>{
        'isPreparing': false,
        'isPrepared': true,
        'preparationProgress': 100,
        'error': null,
      }),
    );
    await pitchChange;

    final List<_PlatformCall> prepares = platform.calls
        .where((_PlatformCall call) => call.method == 'prepare')
        .toList();
    expect(
      prepares.map(
        (_PlatformCall call) => call.arguments!['pitchShiftSemitones'],
      ),
      <int>[0, 2],
    );
    expect(player.remoteOwnsPlayback, isTrue);
    expect(player.pitchShiftSemitones, 2);
  });

  test('clearMedia cancels an in-flight native preparation', () async {
    final _FakeCastPlatform platform = _FakeCastPlatform(
      initialState: _remoteSnapshot(isConnected: false),
    );
    final Completer<Map<Object?, Object?>?> prepareGate =
        Completer<Map<Object?, Object?>?>();
    platform.handlers['prepare'] = (Map<String, Object?>? arguments) {
      platform.emit(<Object?, Object?>{
        'isPreparing': true,
        'preparationProgress': 0,
      });
      return prepareGate.future;
    };
    platform.handlers['clearRemoteMedia'] =
        (Map<String, Object?>? arguments) async {
          prepareGate.completeError(
            PlatformException(code: 'prepare_cancelled', message: 'cancelled'),
          );
          return platform.update(<Object?, Object?>{
            'isPreparing': false,
            'isPrepared': false,
            'preparationProgress': 0,
            'error': null,
          });
        };
    final CastController cast = CastController(platform: platform);
    await cast.initialize();
    final _RecordingPlayerController local = _RecordingPlayerController();
    final CastPlayerController player = CastPlayerController(
      localController: local,
      castController: cast,
    );
    addTearDown(player.dispose);
    addTearDown(cast.dispose);
    addTearDown(platform.close);
    await player.openMedia(
      const MediaSource(path: '/music/song.mp4', displayName: 'Song'),
    );
    platform.emit(<Object?, Object?>{
      'isConnected': true,
      'deviceName': 'Living Room TV',
    });
    await _waitFor(() => cast.state.isPreparing && !local.isPlaying);

    await player.clearMedia();

    expect(
      platform.calls.any(
        (_PlatformCall call) => call.method == 'clearRemoteMedia',
      ),
      isTrue,
    );
    expect(local.currentMediaPath, isNull);
    expect(
      platform.calls.where((_PlatformCall call) => call.method == 'load'),
      isEmpty,
    );
  });

  test('clearMedia cancels a pending remote load before it can win', () async {
    final _FakeCastPlatform platform = _FakeCastPlatform(
      initialState: _remoteSnapshot(isConnected: false),
    );
    final Completer<Map<Object?, Object?>?> loadGate =
        Completer<Map<Object?, Object?>?>();
    platform.handlers['prepare'] = (Map<String, Object?>? arguments) async {
      return platform.update(<Object?, Object?>{
        'isPreparing': false,
        'isPrepared': true,
        'preparationProgress': 100,
      });
    };
    platform.handlers['load'] = (Map<String, Object?>? arguments) =>
        loadGate.future;
    platform.handlers['clearRemoteMedia'] =
        (Map<String, Object?>? arguments) async {
          loadGate.completeError(
            PlatformException(code: 'remote_media_cleared', message: 'cleared'),
          );
          return platform.update(<Object?, Object?>{
            'isPreparing': false,
            'isPrepared': false,
            'hasRemoteMedia': false,
            'activeSourcePath': null,
            'isPlaying': false,
            'isBuffering': false,
            'playbackPositionMs': 0,
            'playbackDurationMs': 0,
            'error': null,
          });
        };
    final CastController cast = CastController(platform: platform);
    await cast.initialize();
    final _RecordingPlayerController local = _RecordingPlayerController();
    final CastPlayerController player = CastPlayerController(
      localController: local,
      castController: cast,
    );
    addTearDown(player.dispose);
    addTearDown(cast.dispose);
    addTearDown(platform.close);
    await player.openMedia(
      const MediaSource(path: '/music/song.mp4', displayName: 'Song'),
    );

    platform.emit(<Object?, Object?>{
      'isConnected': true,
      'deviceName': 'Living Room TV',
    });
    await _waitFor(
      () => platform.calls.any((_PlatformCall call) => call.method == 'load'),
    );
    expect(player.remoteOwnsPlayback, isFalse);

    await player.clearMedia();

    expect(
      platform.calls.any(
        (_PlatformCall call) => call.method == 'clearRemoteMedia',
      ),
      isTrue,
    );
    expect(local.currentMediaPath, isNull);
    expect(player.remoteOwnsPlayback, isFalse);
  });

  test(
    'audio mode switch loads the other file at the remote position',
    () async {
      final _PlayerHarness harness = await _PlayerHarness.create();
      addTearDown(harness.dispose);
      harness.platform.emit(<Object?, Object?>{
        'isConnected': true,
        'hasRemoteMedia': true,
        'isPlaying': true,
        'playbackPositionMs': 90000,
        'playbackDurationMs': 240000,
      });

      await harness.player.applyAudioOutputMode(AudioOutputMode.accompaniment);

      final _PlatformCall load = harness.platform.calls
          .where((_PlatformCall call) => call.method == 'load')
          .last;
      expect(load.arguments!['audioOutputMode'], 'accompaniment');
      expect(load.arguments!['positionMs'], greaterThanOrEqualTo(90000));
      expect(harness.player.audioOutputMode, AudioOutputMode.accompaniment);
    },
  );

  test('failed audio mode switch rolls local state back', () async {
    final _PlayerHarness harness = await _PlayerHarness.create();
    addTearDown(harness.dispose);
    harness.platform.handlers['load'] =
        (Map<String, Object?>? arguments) async {
          throw PlatformException(
            code: 'load_failed',
            message: 'receiver rejected media',
          );
        };

    await expectLater(
      harness.player.applyAudioOutputMode(AudioOutputMode.accompaniment),
      throwsA(isA<CastOperationException>()),
    );

    expect(harness.local.audioOutputMode, AudioOutputMode.original);
    expect(harness.cast.state.audioOutputMode, AudioOutputMode.original);
  });

  test('disconnect restores the remote position and playback intent', () async {
    final _PlayerHarness harness = await _PlayerHarness.create();
    addTearDown(harness.dispose);
    harness.platform.emit(<Object?, Object?>{
      'isConnected': true,
      'hasRemoteMedia': true,
      'isPlaying': true,
      'playbackPositionMs': 90000,
      'playbackDurationMs': 240000,
    });

    harness.platform.emit(<Object?, Object?>{
      'isConnected': false,
      'deviceName': null,
      'hasRemoteMedia': false,
      'isPlaying': false,
      'isBuffering': false,
      'playbackPositionMs': 0,
      'playbackDurationMs': 0,
    });
    await _waitFor(
      () =>
          harness.local.isPlaying &&
          harness.local.playbackPosition == const Duration(seconds: 90),
    );

    expect(harness.player.remoteOwnsPlayback, isFalse);
    expect(harness.player.playbackPosition, const Duration(seconds: 90));
  });

  test(
    'opening a new song waits for an in-flight disconnect restore',
    () async {
      final _PlayerHarness harness = await _PlayerHarness.create();
      addTearDown(harness.dispose);
      harness.platform.emit(<Object?, Object?>{
        'isConnected': true,
        'hasRemoteMedia': true,
        'isPlaying': true,
        'playbackPositionMs': 90000,
        'playbackDurationMs': 240000,
      });
      final Completer<void> seekGate = Completer<void>();
      harness.local.seekGate = seekGate;
      harness.platform.emit(<Object?, Object?>{
        'isConnected': false,
        'hasRemoteMedia': false,
        'isPlaying': false,
        'playbackPositionMs': 0,
        'playbackDurationMs': 0,
      });
      await _waitFor(() => harness.local.seekCalls == 1);

      final Future<void> opening = harness.player.openMedia(
        const MediaSource(path: '/music/next.mp4', displayName: 'Next'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(harness.local.openedPaths, <String>['/music/song.mp4']);

      seekGate.complete();
      await opening;

      expect(harness.local.currentMediaPath, '/music/next.mp4');
      expect(harness.local.playbackPosition, Duration.zero);
    },
  );

  test('rapid pitch changes keep the latest prepared result', () async {
    final _PlayerHarness harness = await _PlayerHarness.create();
    addTearDown(harness.dispose);
    final List<Completer<Map<Object?, Object?>?>> pendingPrepares =
        <Completer<Map<Object?, Object?>?>>[];
    harness.platform.handlers['prepare'] = (Map<String, Object?>? arguments) {
      final Completer<Map<Object?, Object?>?> completer =
          Completer<Map<Object?, Object?>?>();
      pendingPrepares.add(completer);
      return completer.future;
    };

    final Future<void> first = harness.player.setPitchShiftSemitones(1);
    await _waitFor(() => pendingPrepares.length == 1);
    final Future<void> latest = harness.player.setPitchShiftSemitones(2);
    await _waitFor(() => pendingPrepares.length == 2);
    pendingPrepares.first.completeError(
      PlatformException(code: 'prepare_replaced', message: 'superseded'),
    );
    pendingPrepares[1].complete(
      harness.platform.update(<Object?, Object?>{
        'isPrepared': true,
        'isPreparing': false,
        'preparationProgress': 100,
        'error': null,
      }),
    );

    await Future.wait(<Future<void>>[first, latest]);

    final List<_PlatformCall> prepares = harness.platform.calls
        .where((_PlatformCall call) => call.method == 'prepare')
        .toList();
    expect(
      prepares.map(
        (_PlatformCall call) => call.arguments!['pitchShiftSemitones'],
      ),
      <int>[0, 1, 2],
    );
    expect(harness.local.pitchShiftSemitones, 2);
    expect(harness.player.remoteOwnsPlayback, isTrue);
  });

  test(
    'clearMedia clears local state when remote clear and disconnect fail',
    () async {
      final _PlayerHarness harness = await _PlayerHarness.create();
      addTearDown(harness.dispose);
      harness.platform.handlers['clearRemoteMedia'] =
          (Map<String, Object?>? arguments) async {
            throw PlatformException(code: 'clear_failed', message: 'offline');
          };
      harness
          .platform
          .handlers['disconnect'] = (Map<String, Object?>? arguments) async {
        throw PlatformException(code: 'disconnect_failed', message: 'offline');
      };

      await expectLater(
        harness.player.clearMedia(),
        throwsA(isA<CastOperationException>()),
      );

      expect(harness.local.currentMediaPath, isNull);
      expect(harness.player.remoteOwnsPlayback, isFalse);
    },
  );
}

Future<void> _waitFor(bool Function() predicate) async {
  for (int attempt = 0; attempt < 20 && !predicate(); attempt += 1) {
    await Future<void>.delayed(Duration.zero);
  }
  expect(predicate(), isTrue);
}

Map<Object?, Object?> _remoteSnapshot({
  int revision = 0,
  bool isConnected = false,
  bool hasRemoteMedia = false,
  String? activeSourcePath,
  bool isPlaying = false,
  bool isBuffering = false,
  int playbackPositionMs = 0,
  int playbackDurationMs = 0,
  String audioOutputMode = 'original',
}) {
  return <Object?, Object?>{
    'snapshotRevision': revision,
    'isSupported': true,
    'isConnected': isConnected,
    'deviceName': isConnected ? 'Living Room TV' : null,
    'activeSourcePath': activeSourcePath,
    'isPreparing': false,
    'preparationProgress': 0,
    'isPrepared': hasRemoteMedia,
    'hasRemoteMedia': hasRemoteMedia,
    'isPlaying': isPlaying,
    'isBuffering': isBuffering,
    'isPlaybackCompleted': false,
    'playbackPositionMs': playbackPositionMs,
    'playbackDurationMs': playbackDurationMs,
    'audioOutputMode': audioOutputMode,
    'error': null,
  };
}

typedef _PlatformHandler =
    FutureOr<Map<Object?, Object?>?> Function(Map<String, Object?>? arguments);

class _PlatformCall {
  const _PlatformCall(this.method, this.arguments);

  final String method;
  final Map<String, Object?>? arguments;
}

class _FakeCastPlatform implements CastPlatform {
  _FakeCastPlatform({required Map<Object?, Object?> initialState})
    : _state = Map<Object?, Object?>.of(initialState),
      _revision = (initialState['snapshotRevision'] as num?)?.round() ?? 0;

  final StreamController<Map<Object?, Object?>> _snapshots =
      StreamController<Map<Object?, Object?>>.broadcast(sync: true);
  final List<_PlatformCall> calls = <_PlatformCall>[];
  final Map<String, _PlatformHandler> handlers = <String, _PlatformHandler>{};
  Map<Object?, Object?> _state;
  int _revision;

  @override
  Stream<Map<Object?, Object?>> get snapshots => _snapshots.stream;

  @override
  Future<Map<Object?, Object?>?> invoke(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    calls.add(_PlatformCall(method, arguments));
    final _PlatformHandler? handler = handlers[method];
    if (handler != null) {
      return handler(arguments);
    }
    return Map<Object?, Object?>.of(_state);
  }

  Map<Object?, Object?> update(Map<Object?, Object?> values) {
    _revision += 1;
    _state = <Object?, Object?>{
      ..._state,
      ...values,
      'snapshotRevision': _revision,
    };
    return Map<Object?, Object?>.of(_state);
  }

  void emit(Map<Object?, Object?> values) {
    _snapshots.add(update(values));
  }

  Future<void> close() => _snapshots.close();
}

class _PlayerHarness {
  _PlayerHarness({
    required this.platform,
    required this.cast,
    required this.local,
    required this.player,
  });

  final _FakeCastPlatform platform;
  final CastController cast;
  final _RecordingPlayerController local;
  final CastPlayerController player;

  static Future<_PlayerHarness> create() async {
    final _FakeCastPlatform platform = _FakeCastPlatform(
      initialState: _remoteSnapshot(isConnected: false),
    );
    platform.handlers['prepare'] = (Map<String, Object?>? arguments) async {
      return platform.update(<Object?, Object?>{
        'isPrepared': true,
        'isPreparing': false,
        'preparationProgress': 100,
        'error': null,
      });
    };
    platform.handlers['clearRemoteMedia'] =
        (Map<String, Object?>? arguments) async {
          return platform.update(<Object?, Object?>{
            'isPreparing': false,
            'isPrepared': false,
            'hasRemoteMedia': false,
            'activeSourcePath': null,
            'isPlaying': false,
            'isBuffering': false,
            'playbackPositionMs': 0,
            'playbackDurationMs': 0,
            'error': null,
          });
        };
    platform.handlers['load'] = (Map<String, Object?>? arguments) async {
      final _PlatformCall latestPrepare = platform.calls.lastWhere(
        (_PlatformCall call) => call.method == 'prepare',
      );
      return platform.update(<Object?, Object?>{
        'isPrepared': true,
        'hasRemoteMedia': true,
        'activeSourcePath': latestPrepare.arguments!['path'] as String,
        'isPlaying': arguments!['autoplay'] as bool,
        'isBuffering': false,
        'playbackPositionMs': arguments['positionMs'] as int,
        'playbackDurationMs': 240000,
        'audioOutputMode': arguments['audioOutputMode'] as String,
        'error': null,
      });
    };
    final CastController cast = CastController(platform: platform);
    await cast.initialize();
    final _RecordingPlayerController local = _RecordingPlayerController();
    final CastPlayerController player = CastPlayerController(
      localController: local,
      castController: cast,
    );
    await player.openMedia(
      const MediaSource(path: '/music/song.mp4', displayName: 'Song'),
    );
    local.setPlaybackPosition(const Duration(seconds: 60));
    platform.emit(<Object?, Object?>{
      'isConnected': true,
      'deviceName': 'Living Room TV',
      'hasRemoteMedia': false,
      'isPlaying': false,
      'playbackPositionMs': 0,
      'playbackDurationMs': 0,
    });
    await _waitFor(() => player.remoteOwnsPlayback);
    return _PlayerHarness(
      platform: platform,
      cast: cast,
      local: local,
      player: player,
    );
  }

  Future<void> dispose() async {
    player.dispose();
    cast.dispose();
    await platform.close();
  }
}

class _RecordingPlayerController extends PlayerController {
  PlayerState _state = const PlayerState();
  Completer<void>? openGate;
  Completer<void>? seekGate;
  int seekCalls = 0;
  final List<String> openedPaths = <String>[];

  @override
  PlayerState get state => _state;

  void setPlaybackPosition(Duration position) {
    _replace(playbackPosition: position);
  }

  @override
  Future<void> openMedia(MediaSource source) async {
    openedPaths.add(source.path);
    _state = PlayerState(
      currentMediaPath: source.path,
      isPlaying: false,
      playbackDuration: const Duration(minutes: 4),
      audioOutputMode: _state.audioOutputMode,
      pitchShiftSemitones: _state.pitchShiftSemitones,
    );
    notifyListeners();
    final Completer<void>? gate = openGate;
    if (gate != null) {
      await gate.future;
      openGate = null;
    }
    _replace(isPlaying: true);
  }

  @override
  Future<void> togglePlayback() async {
    _replace(isPlaying: !_state.isPlaying);
  }

  @override
  Future<void> seekToProgress(double progress) async {
    seekCalls += 1;
    final Completer<void>? gate = seekGate;
    if (gate != null) {
      await gate.future;
      seekGate = null;
    }
    _replace(
      playbackPosition: Duration(
        milliseconds:
            (_state.playbackDuration.inMilliseconds * progress.clamp(0.0, 1.0))
                .round(),
      ),
    );
  }

  @override
  Future<void> applyAudioOutputMode(AudioOutputMode mode) async {
    _replace(audioOutputMode: mode);
  }

  @override
  Future<void> setPitchShiftSemitones(int semitones) async {
    _replace(pitchShiftSemitones: semitones);
  }

  @override
  Future<void> clearMedia() async {
    _state = PlayerState(
      audioOutputMode: _state.audioOutputMode,
      pitchShiftSemitones: _state.pitchShiftSemitones,
    );
    notifyListeners();
  }

  @override
  Widget? buildVideoView() => null;

  void _replace({
    bool? isPlaying,
    Duration? playbackPosition,
    AudioOutputMode? audioOutputMode,
    int? pitchShiftSemitones,
  }) {
    _state = PlayerState(
      currentMediaPath: _state.currentMediaPath,
      isPlaying: isPlaying ?? _state.isPlaying,
      playbackDuration: _state.playbackDuration,
      playbackPosition: playbackPosition ?? _state.playbackPosition,
      audioOutputMode: audioOutputMode ?? _state.audioOutputMode,
      pitchShiftSemitones: pitchShiftSemitones ?? _state.pitchShiftSemitones,
    );
    notifyListeners();
  }
}
