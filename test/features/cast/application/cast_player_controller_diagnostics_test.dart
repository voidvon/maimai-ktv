import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ktv2/ktv2.dart';
import 'package:maimai_ktv/features/cast/application/cast_controller.dart';
import 'package:maimai_ktv/features/cast/application/cast_player_controller.dart';
import 'package:maimai_ktv/features/cast/data/cast_platform.dart';

void main() {
  test(
    'uses a protocol-neutral diagnostic when the device has no name',
    () async {
      final _SnapshotCastPlatform platform = _SnapshotCastPlatform();
      final CastController castController = CastController(platform: platform);
      await castController.initialize();
      final CastPlayerController player = CastPlayerController(
        localController: _LocalPlayerController(),
        castController: castController,
      );
      addTearDown(player.dispose);
      addTearDown(castController.dispose);

      await player.openMedia(
        const MediaSource(path: '/music/song.mp4', displayName: 'Song'),
      );

      expect(player.remoteOwnsPlayback, isTrue);
      expect(player.playbackDiagnostics, '正在通过投屏设备播放');
    },
  );
}

class _SnapshotCastPlatform implements CastPlatform {
  @override
  Stream<Map<Object?, Object?>> get snapshots =>
      const Stream<Map<Object?, Object?>>.empty();

  @override
  Future<Map<Object?, Object?>?> invoke(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    return <Object?, Object?>{
      'snapshotRevision': 1,
      'isSupported': true,
      'isConnected': true,
      'deviceName': null,
      'activeSourcePath': '/music/song.mp4',
      'isPreparing': false,
      'preparationProgress': 100,
      'isPrepared': true,
      'hasRemoteMedia': true,
      'isPlaying': true,
      'isBuffering': false,
      'isPlaybackCompleted': false,
      'playbackPositionMs': 1000,
      'playbackDurationMs': 60000,
      'audioOutputMode': AudioOutputMode.original.name,
      'error': null,
    };
  }
}

class _LocalPlayerController extends PlayerController {
  PlayerState _state = const PlayerState();

  @override
  PlayerState get state => _state;

  @override
  Future<void> openMedia(MediaSource source) async {
    _state = PlayerState(
      currentMediaPath: source.path,
      playbackDuration: const Duration(minutes: 1),
    );
    notifyListeners();
  }

  @override
  Future<void> togglePlayback() async {
    _replace(isPlaying: !_state.isPlaying);
  }

  @override
  Future<void> seekToProgress(double progress) async {}

  @override
  Future<void> applyAudioOutputMode(AudioOutputMode mode) async {
    _replace(audioOutputMode: mode);
  }

  @override
  Future<void> setPitchShiftSemitones(int semitones) async {
    _replace(pitchShiftSemitones: semitones);
  }

  @override
  Widget? buildVideoView() => null;

  void _replace({
    bool? isPlaying,
    AudioOutputMode? audioOutputMode,
    int? pitchShiftSemitones,
  }) {
    _state = PlayerState(
      currentMediaPath: _state.currentMediaPath,
      isPlaying: isPlaying ?? _state.isPlaying,
      playbackDuration: _state.playbackDuration,
      audioOutputMode: audioOutputMode ?? _state.audioOutputMode,
      pitchShiftSemitones: pitchShiftSemitones ?? _state.pitchShiftSemitones,
    );
    notifyListeners();
  }
}
