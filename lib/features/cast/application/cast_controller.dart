import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:ktv2/ktv2.dart';

import '../data/cast_platform.dart';
import 'cast_state.dart';

class CastController extends ChangeNotifier {
  CastController({CastPlatform platform = const MethodChannelCastPlatform()})
    : _platform = platform;

  final CastPlatform _platform;
  CastState _state = const CastState();
  StreamSubscription<Map<Object?, Object?>>? _subscription;
  Completer<void>? _switchCompleter;
  AudioOutputMode? _desiredAudioOutputMode;
  bool _initialized = false;
  bool _disposed = false;

  CastState get state => _state;
  bool get isConnected => _state.isConnected;
  bool get controlsRemotePlayback =>
      _state.isConnected && _state.hasRemoteMedia;

  Future<void> initialize() async {
    if (_initialized || _disposed) {
      return;
    }
    _initialized = true;
    _subscription = _platform.snapshots.listen(
      _applySnapshot,
      onError: (Object error) {
        if (error is MissingPluginException) {
          return;
        }
        _setLocalError('投屏状态监听失败：$error');
      },
    );
    try {
      _applySnapshot(await _platform.invoke('snapshot'));
    } on MissingPluginException {
      if (_disposed) {
        return;
      }
      _state = const CastState();
      notifyListeners();
    } catch (error) {
      _setLocalError('初始化投屏失败：${_describePlatformError(error)}');
    }
  }

  Future<void> showDevicePicker() async {
    await _invokeAndApply('showDevicePicker');
  }

  Future<void> prepareMedia({
    required MediaSource source,
    required int pitchShiftSemitones,
  }) async {
    await _invokeAndApply('prepare', <String, Object?>{
      'path': source.path,
      'title': source.displayName,
      'pitchShiftSemitones': pitchShiftSemitones,
    });
  }

  Future<void> loadPreparedMedia({
    required AudioOutputMode audioOutputMode,
    required Duration position,
    required bool autoplay,
  }) async {
    await _invokeAndApply('load', <String, Object?>{
      'audioOutputMode': audioOutputMode.name,
      'positionMs': position.inMilliseconds,
      'autoplay': autoplay,
    });
    if (!_disposed &&
        _state.isConnected &&
        position > Duration.zero &&
        _state.playbackPosition == Duration.zero) {
      _state = _state.copyWith(playbackPosition: position);
      notifyListeners();
    }
  }

  Future<void> switchAudioOutputMode(AudioOutputMode mode) {
    if (_disposed || !_state.isConnected || !_state.hasRemoteMedia) {
      return Future<void>.value();
    }
    _desiredAudioOutputMode = mode;
    final Completer<void>? activeCompleter = _switchCompleter;
    if (activeCompleter != null) {
      return activeCompleter.future;
    }
    final Completer<void> completer = Completer<void>();
    _switchCompleter = completer;
    unawaited(_runAudioModeSwitchWorker(completer));
    return completer.future;
  }

  Future<void> _runAudioModeSwitchWorker(Completer<void> completer) async {
    final Duration anchorPosition = _state.playbackPosition;
    final Duration anchorDuration = _state.playbackDuration;
    final bool autoplay = _state.isPlaying;
    final Stopwatch elapsed = Stopwatch()..start();
    Object? terminalError;
    StackTrace? terminalStackTrace;
    while (!_disposed) {
      final AudioOutputMode? desired = _desiredAudioOutputMode;
      if (desired == null) {
        break;
      }
      final AudioOutputMode target = desired;
      _desiredAudioOutputMode = null;
      if (!_state.isConnected || !_state.hasRemoteMedia) {
        break;
      }
      if (_state.audioOutputMode == target) {
        continue;
      }
      Duration position = anchorPosition;
      if (autoplay) {
        position += elapsed.elapsed;
      }
      if (anchorDuration > Duration.zero && position > anchorDuration) {
        position = anchorDuration;
      }
      try {
        await loadPreparedMedia(
          audioOutputMode: target,
          position: position,
          autoplay: autoplay,
        );
      } catch (error, stackTrace) {
        if (_desiredAudioOutputMode == null) {
          terminalError = error;
          terminalStackTrace = stackTrace;
          break;
        }
      }
    }
    elapsed.stop();
    if (identical(_switchCompleter, completer)) {
      _switchCompleter = null;
    }
    if (completer.isCompleted) {
      return;
    }
    if (terminalError != null) {
      completer.completeError(terminalError, terminalStackTrace);
    } else {
      completer.complete();
    }
  }

  Future<void> togglePlayback() {
    return _invokeAndApply(_state.isPlaying ? 'pause' : 'play');
  }

  Future<void> seekToProgress(double progress) {
    if (_state.playbackDuration <= Duration.zero) {
      return Future<void>.value();
    }
    final double normalized = progress.clamp(0.0, 1.0);
    final int positionMs = (_state.playbackDuration.inMilliseconds * normalized)
        .round();
    return _invokeAndApply('seek', <String, Object?>{'positionMs': positionMs});
  }

  Future<void> stop() => _invokeAndApply('stop');

  Future<void> cancelPreparation() => _invokeAndApply('cancelPrepare');

  Future<void> clearRemoteMedia() {
    if (_disposed || !_state.isConnected) {
      return Future<void>.value();
    }
    return _invokeAndApply('clearRemoteMedia');
  }

  Future<void> disconnect() => _invokeAndApply('disconnect');

  Future<void> _invokeAndApply(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    if (_disposed) {
      throw const CastOperationException('投屏控制器已关闭');
    }
    try {
      _applySnapshot(await _platform.invoke(method, arguments));
    } catch (error) {
      final String message = _describePlatformError(error);
      _setLocalError(message);
      throw CastOperationException(message);
    }
  }

  void _applySnapshot(Map<Object?, Object?>? snapshot) {
    if (snapshot == null || _disposed) {
      return;
    }
    final CastState nextState = _state.applySnapshot(snapshot);
    if (identical(nextState, _state)) {
      return;
    }
    _state = nextState;
    notifyListeners();
  }

  void _setLocalError(String error) {
    if (_disposed) {
      return;
    }
    _state = _state.copyWith(error: error);
    notifyListeners();
  }

  String _describePlatformError(Object error) {
    if (error is PlatformException) {
      return error.message?.trim().isNotEmpty == true
          ? error.message!.trim()
          : error.code;
    }
    return error.toString();
  }

  @override
  void dispose() {
    _disposed = true;
    _desiredAudioOutputMode = null;
    final Completer<void>? switchCompleter = _switchCompleter;
    _switchCompleter = null;
    if (switchCompleter != null && !switchCompleter.isCompleted) {
      switchCompleter.complete();
    }
    unawaited(_subscription?.cancel());
    super.dispose();
  }
}

class CastOperationException implements Exception {
  const CastOperationException(this.message);

  final String message;

  @override
  String toString() => message;
}
