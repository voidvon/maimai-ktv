import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:ktv2/ktv2.dart';

import 'cast_controller.dart';

class CastPlayerController extends PlayerController {
  CastPlayerController({
    required PlayerController localController,
    required CastController castController,
  }) : _localController = localController,
       _castController = castController,
       _wasCastConnected = castController.isConnected,
       _confirmedAudioOutputMode = localController.audioOutputMode,
       _confirmedPitchShiftSemitones = localController.pitchShiftSemitones {
    _localController.addListener(_handleLocalChanged);
    _castController.addListener(_handleCastChanged);
  }

  final PlayerController _localController;
  final CastController _castController;
  bool _wasCastConnected;
  bool _remoteOwnsPlayback = false;
  bool _resumedExistingSessionOnLastOpen = false;
  bool _disposed = false;
  int _openGeneration = 0;
  int? _localOpenGeneration;
  int _handoffGeneration = 0;
  int _audioModeGeneration = 0;
  int _pitchGeneration = 0;
  AudioOutputMode _confirmedAudioOutputMode;
  int _confirmedPitchShiftSemitones;
  Future<void>? _restoreOperation;
  Future<void>? _remoteClearOperation;
  MediaSource? _currentSource;
  int? _pausedHandoffGeneration;
  String? _pausedHandoffMediaPath;
  Duration _pausedHandoffPosition = Duration.zero;
  bool _pausedHandoffAutoplay = false;

  bool get remoteOwnsPlayback => _remoteOwnsPlayback;

  @override
  bool get resumedExistingSessionOnLastOpen =>
      _resumedExistingSessionOnLastOpen;

  @override
  PlayerState get state {
    final PlayerState local = _localController.state;
    if (!_remoteOwnsPlayback || !_castController.state.isConnected) {
      return local;
    }
    final remote = _castController.state;
    return PlayerState(
      audioOutputMode: local.audioOutputMode,
      isPreparingPlayback: remote.isPreparing || remote.isBuffering,
      isPlaying: remote.isPlaying,
      isPlaybackCompleted: remote.isPlaybackCompleted,
      hasVideoOutput: local.hasVideoOutput,
      playbackPosition: remote.playbackPosition,
      playbackDuration: remote.playbackDuration > Duration.zero
          ? remote.playbackDuration
          : local.playbackDuration,
      playbackError: remote.error ?? local.playbackError,
      playbackDiagnostics: remote.deviceName == null
          ? '正在通过投屏设备播放'
          : '正在通过 ${remote.deviceName} 播放',
      videoTrackCount: local.videoTrackCount,
      audioTrackCount: local.audioTrackCount,
      pitchShiftSemitones: local.pitchShiftSemitones,
      audioModeDescription: local.audioModeDescription,
      currentMediaPath: local.currentMediaPath,
    );
  }

  @override
  Listenable get videoViewListenable => _localController.videoViewListenable;

  @override
  Widget? buildVideoView() => _localController.buildVideoView();

  @override
  Future<void> openMedia(MediaSource source) async {
    final int openGeneration = ++_openGeneration;
    _resumedExistingSessionOnLastOpen = false;
    _handoffGeneration += 1;
    _audioModeGeneration += 1;
    _pitchGeneration += 1;
    _clearPausedHandoff();
    _localOpenGeneration = openGeneration;
    try {
      await _waitForLocalRecovery();
      await _waitForRemoteClear();
      if (!_isCurrentOpen(openGeneration)) {
        return;
      }
      if (_castController.isConnected &&
          _hasRemoteMediaToClear &&
          !_canAdoptPreparedRemote(source.path)) {
        await _clearRemoteMediaReliably();
      }
      if (!_isCurrentOpen(openGeneration)) {
        return;
      }
      if (!_castController.isConnected) {
        await _waitForLocalRecovery();
        if (!_isCurrentOpen(openGeneration)) {
          return;
        }
      }
      _remoteOwnsPlayback = false;
      _currentSource = source;
      await _localController.openMedia(source);
      if (!_isCurrentOpen(openGeneration)) {
        return;
      }
    } finally {
      if (_localOpenGeneration == openGeneration) {
        _localOpenGeneration = null;
      }
    }
    if (_isCurrentOpen(openGeneration) && _castController.isConnected) {
      if (_canAdoptPreparedRemote(source.path)) {
        await _adoptPreparedRemoteMedia(source.path);
      } else {
        await _handoffToCast();
      }
    }
  }

  @override
  Future<void> togglePlayback() {
    return _remoteOwnsPlayback && _castController.isConnected
        ? _castController.togglePlayback()
        : _localController.togglePlayback();
  }

  @override
  Future<void> seekToProgress(double progress) {
    return _remoteOwnsPlayback && _castController.isConnected
        ? _castController.seekToProgress(progress)
        : _localController.seekToProgress(progress);
  }

  @override
  Future<void> applyAudioOutputMode(AudioOutputMode mode) async {
    if (_localController.audioOutputMode == mode) {
      return;
    }
    final int generation = ++_audioModeGeneration;
    await _localController.applyAudioOutputMode(mode);
    if (_disposed || generation != _audioModeGeneration) {
      return;
    }
    if (!_remoteOwnsPlayback || !_castController.isConnected) {
      _confirmedAudioOutputMode = mode;
      return;
    }
    try {
      await _castController.switchAudioOutputMode(mode);
      if (_isCurrentAudioModeOperation(generation, mode)) {
        _confirmedAudioOutputMode = mode;
      }
    } catch (_) {
      if (!_isCurrentAudioModeOperation(generation, mode)) {
        return;
      }
      await _localController.applyAudioOutputMode(_confirmedAudioOutputMode);
      rethrow;
    }
  }

  @override
  Future<void> setPitchShiftSemitones(int semitones) async {
    final int normalized = semitones.clamp(
      PlayerController.minPitchShiftSemitones,
      PlayerController.maxPitchShiftSemitones,
    );
    if (_localController.pitchShiftSemitones == normalized) {
      return;
    }
    final int generation = ++_pitchGeneration;
    await _localController.setPitchShiftSemitones(normalized);
    if (_disposed || generation != _pitchGeneration) {
      return;
    }
    final bool isWaitingForHandoff =
        !_remoteOwnsPlayback &&
        _castController.isConnected &&
        _pausedHandoffMediaPath == _localController.currentMediaPath;
    if (isWaitingForHandoff) {
      await _handoffToCast();
      if (_disposed || generation != _pitchGeneration) {
        return;
      }
      if (!_remoteOwnsPlayback) {
        _confirmedPitchShiftSemitones = normalized;
      }
      return;
    }
    if (!_remoteOwnsPlayback || !_castController.isConnected) {
      _confirmedPitchShiftSemitones = normalized;
      return;
    }
    try {
      final bool applied = await _reprepareRemoteMedia(
        pitchShiftSemitones: normalized,
      );
      if (applied && _isCurrentPitchOperation(generation, normalized)) {
        _confirmedPitchShiftSemitones = normalized;
      }
    } catch (_) {
      if (!_isCurrentPitchOperation(generation, normalized)) {
        return;
      }
      await _localController.setPitchShiftSemitones(
        _confirmedPitchShiftSemitones,
      );
      rethrow;
    }
  }

  @override
  Future<void> clearMedia() {
    final int clearGeneration = ++_openGeneration;
    _resumedExistingSessionOnLastOpen = false;
    _handoffGeneration += 1;
    _audioModeGeneration += 1;
    _pitchGeneration += 1;
    _clearPausedHandoff();
    return _clearMedia(clearGeneration);
  }

  Future<void> _clearMedia(int clearGeneration) async {
    await _waitForLocalRecovery();
    if (_disposed) {
      return;
    }
    Object? remoteError;
    StackTrace? remoteStackTrace;
    try {
      try {
        await _clearRemoteMediaReliably();
      } catch (error, stackTrace) {
        remoteError = error;
        remoteStackTrace = stackTrace;
      }
    } finally {
      if (!_disposed && clearGeneration == _openGeneration) {
        _remoteOwnsPlayback = false;
        _currentSource = null;
        await _localController.clearMedia();
        if (!_disposed && clearGeneration == _openGeneration) {
          notifyListeners();
        }
      }
    }
    if (remoteError != null) {
      Error.throwWithStackTrace(remoteError, remoteStackTrace!);
    }
  }

  Future<void> _handoffToCast() async {
    await _waitForLocalRecovery();
    if (_disposed) {
      return;
    }
    final String? mediaPath = _localController.currentMediaPath;
    if (!_castController.isConnected || mediaPath == null) {
      return;
    }
    final int generation = ++_handoffGeneration;
    final MediaSource source =
        _currentSource ?? MediaSource(path: mediaPath, displayName: '麦麦KTV');
    final bool inheritsPausedHandoff =
        _pausedHandoffMediaPath == mediaPath &&
        _pausedHandoffGeneration != null;
    final Duration position = inheritsPausedHandoff
        ? _pausedHandoffPosition
        : _localController.playbackPosition;
    final bool autoplay = inheritsPausedHandoff
        ? _pausedHandoffAutoplay
        : _localController.isPlaying;
    if (inheritsPausedHandoff) {
      _pausedHandoffGeneration = generation;
    } else {
      if (autoplay) {
        await _localController.togglePlayback();
        if (!_isCurrentHandoff(generation, mediaPath)) {
          return;
        }
        if (_localController.isPlaying) {
          return;
        }
      }
      _pausedHandoffGeneration = generation;
      _pausedHandoffMediaPath = mediaPath;
      _pausedHandoffPosition = position;
      _pausedHandoffAutoplay = autoplay;
    }
    try {
      await _castController.prepareMedia(
        source: source,
        pitchShiftSemitones: _localController.pitchShiftSemitones,
      );
      if (!_isCurrentHandoff(generation, mediaPath)) {
        return;
      }
      if (_localController.isPlaying) {
        await _localController.togglePlayback();
        if (_localController.isPlaying) {
          throw const CastOperationException('无法暂停手机端播放');
        }
      }
      await _castController.loadPreparedMedia(
        audioOutputMode: _localController.audioOutputMode,
        position: position,
        autoplay: autoplay,
      );
      if (!_isCurrentHandoff(generation, mediaPath)) {
        return;
      }
      _remoteOwnsPlayback = true;
      _clearPausedHandoff();
      _confirmedAudioOutputMode = _localController.audioOutputMode;
      _confirmedPitchShiftSemitones = _localController.pitchShiftSemitones;
      notifyListeners();
    } catch (_) {
      if (_isCurrentHandoff(generation, mediaPath)) {
        _remoteOwnsPlayback = false;
        await _resumePausedHandoff(generation, mediaPath);
        notifyListeners();
      }
    }
  }

  Future<bool> _reprepareRemoteMedia({required int pitchShiftSemitones}) async {
    final MediaSource? source = _currentSource;
    if (source == null) {
      return false;
    }
    final int generation = ++_handoffGeneration;
    await _castController.prepareMedia(
      source: source,
      pitchShiftSemitones: pitchShiftSemitones,
    );
    if (!_isCurrentHandoff(generation, source.path)) {
      return false;
    }
    await _castController.loadPreparedMedia(
      audioOutputMode: _localController.audioOutputMode,
      position: _castController.state.playbackPosition,
      autoplay: _castController.state.isPlaying,
    );
    return _isCurrentHandoff(generation, source.path);
  }

  bool _isCurrentHandoff(int generation, String mediaPath) {
    return !_disposed &&
        generation == _handoffGeneration &&
        _castController.isConnected &&
        _localController.currentMediaPath == mediaPath;
  }

  void _handleLocalChanged() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  void _handleCastChanged() {
    if (_disposed) {
      return;
    }
    final bool isConnected = _castController.isConnected;
    if (_remoteOwnsPlayback && isConnected) {
      _confirmedAudioOutputMode = _castController.state.audioOutputMode;
    }
    if (isConnected && !_wasCastConnected) {
      _handoffGeneration += 1;
      _audioModeGeneration += 1;
      _pitchGeneration += 1;
      final String? mediaPath = _localController.currentMediaPath;
      if (_localOpenGeneration == null && mediaPath != null) {
        if (_canAdoptPreparedRemote(mediaPath)) {
          unawaited(_adoptPreparedRemoteMedia(mediaPath));
        } else {
          unawaited(_replaceRemoteMediaAndHandoff(mediaPath));
        }
      }
    } else if (!isConnected && _wasCastConnected) {
      final int generation = ++_handoffGeneration;
      _audioModeGeneration += 1;
      _pitchGeneration += 1;
      final String? mediaPath = _localController.currentMediaPath;
      final bool wasWaitingForHandoff =
          mediaPath != null && _pausedHandoffMediaPath == mediaPath;
      final bool shouldResume = wasWaitingForHandoff
          ? _pausedHandoffAutoplay
          : _castController.state.isPlaying;
      final Duration remoteDuration = wasWaitingForHandoff
          ? _localController.playbackDuration
          : _castController.state.playbackDuration;
      final Duration remotePosition = wasWaitingForHandoff
          ? _pausedHandoffPosition
          : _castController.state.playbackPosition;
      if (wasWaitingForHandoff) {
        _pausedHandoffGeneration = generation;
      } else {
        _clearPausedHandoff();
      }
      _remoteOwnsPlayback = false;
      _confirmedAudioOutputMode = _localController.audioOutputMode;
      _confirmedPitchShiftSemitones = _localController.pitchShiftSemitones;
      final Future<void> operation = _restoreLocalPlayback(
        generation: generation,
        mediaPath: mediaPath,
        shouldResume: shouldResume,
        remoteDuration: remoteDuration,
        remotePosition: remotePosition,
      );
      _restoreOperation = operation;
      operation.whenComplete(() {
        if (identical(_restoreOperation, operation)) {
          _restoreOperation = null;
        }
      }).ignore();
    }
    _wasCastConnected = isConnected;
    notifyListeners();
  }

  Future<void> _restoreLocalPlayback({
    required int generation,
    required String? mediaPath,
    required bool shouldResume,
    required Duration remoteDuration,
    required Duration remotePosition,
  }) async {
    try {
      if (_isCurrentRecovery(generation, mediaPath) &&
          remoteDuration > Duration.zero) {
        await _localController.seekToProgress(
          remotePosition.inMilliseconds / remoteDuration.inMilliseconds,
        );
      }
      if (_isCurrentRecovery(generation, mediaPath) &&
          shouldResume &&
          !_localController.isPlaying) {
        await _localController.togglePlayback();
      }
      if (_isCurrentRecovery(generation, mediaPath)) {
        notifyListeners();
      }
    } catch (_) {
      // The local player exposes recovery failures through its PlayerState.
    } finally {
      if (_isCurrentRecovery(generation, mediaPath) &&
          _pausedHandoffMediaPath == mediaPath) {
        _clearPausedHandoff();
      }
    }
  }

  Future<void> _waitForLocalRecovery() async {
    final Future<void>? operation = _restoreOperation;
    if (operation != null) {
      await operation;
    }
  }

  Future<void> _waitForRemoteClear() async {
    final Future<void>? operation = _remoteClearOperation;
    if (operation != null) {
      await operation;
    }
  }

  bool _isCurrentAudioModeOperation(int generation, AudioOutputMode mode) {
    return !_disposed &&
        generation == _audioModeGeneration &&
        _localController.audioOutputMode == mode &&
        _remoteOwnsPlayback &&
        _castController.isConnected;
  }

  bool _isCurrentPitchOperation(int generation, int semitones) {
    return !_disposed &&
        generation == _pitchGeneration &&
        _localController.pitchShiftSemitones == semitones &&
        _remoteOwnsPlayback &&
        _castController.isConnected;
  }

  bool _isCurrentRecovery(int generation, String? mediaPath) {
    return !_disposed &&
        generation == _handoffGeneration &&
        !_castController.isConnected &&
        mediaPath != null &&
        _localController.currentMediaPath == mediaPath;
  }

  bool _isCurrentOpen(int generation) {
    return !_disposed && generation == _openGeneration;
  }

  bool get _hasRemoteMediaToClear {
    final remote = _castController.state;
    return _remoteOwnsPlayback ||
        remote.isPreparing ||
        remote.isPrepared ||
        remote.hasRemoteMedia ||
        remote.activeSourcePath != null;
  }

  bool _canAdoptPreparedRemote(String mediaPath) {
    final remote = _castController.state;
    return remote.isConnected &&
        remote.isPrepared &&
        remote.hasRemoteMedia &&
        remote.activeSourcePath == mediaPath;
  }

  Future<void> _replaceRemoteMediaAndHandoff(String mediaPath) async {
    await _waitForLocalRecovery();
    await _waitForRemoteClear();
    if (_disposed ||
        !_castController.isConnected ||
        _localController.currentMediaPath != mediaPath) {
      return;
    }
    if (_hasRemoteMediaToClear) {
      try {
        await _clearRemoteMediaReliably();
      } catch (_) {
        return;
      }
    }
    if (_disposed ||
        !_castController.isConnected ||
        _localController.currentMediaPath != mediaPath) {
      return;
    }
    await _handoffToCast();
  }

  Future<void> _adoptPreparedRemoteMedia(String expectedMediaPath) async {
    await _waitForLocalRecovery();
    await _waitForRemoteClear();
    final String? mediaPath = _localController.currentMediaPath;
    if (_disposed ||
        mediaPath != expectedMediaPath ||
        !_canAdoptPreparedRemote(expectedMediaPath)) {
      return;
    }
    final int generation = ++_handoffGeneration;
    if (_localController.isPlaying) {
      await _localController.togglePlayback();
    }
    if (!_isCurrentHandoff(generation, expectedMediaPath) ||
        !_canAdoptPreparedRemote(expectedMediaPath) ||
        _localController.isPlaying) {
      return;
    }
    final AudioOutputMode remoteMode = _castController.state.audioOutputMode;
    if (_localController.audioOutputMode != remoteMode) {
      await _localController.applyAudioOutputMode(remoteMode);
    }
    if (!_isCurrentHandoff(generation, expectedMediaPath) ||
        !_canAdoptPreparedRemote(expectedMediaPath)) {
      return;
    }
    _remoteOwnsPlayback = true;
    _resumedExistingSessionOnLastOpen = true;
    _clearPausedHandoff();
    _confirmedAudioOutputMode = remoteMode;
    _confirmedPitchShiftSemitones = _localController.pitchShiftSemitones;
    notifyListeners();
  }

  Future<void> _clearRemoteMediaReliably() {
    final Future<void>? activeOperation = _remoteClearOperation;
    if (activeOperation != null) {
      return activeOperation;
    }
    final Future<void> operation = _performRemoteMediaClear();
    _remoteClearOperation = operation;
    operation.whenComplete(() {
      if (identical(_remoteClearOperation, operation)) {
        _remoteClearOperation = null;
      }
    }).ignore();
    return operation;
  }

  Future<void> _performRemoteMediaClear() async {
    try {
      await _castController.clearRemoteMedia();
    } catch (clearError, clearStackTrace) {
      if (_castController.isConnected) {
        try {
          await _castController.disconnect();
        } catch (_) {
          Error.throwWithStackTrace(clearError, clearStackTrace);
        }
      }
      await _waitForLocalRecovery();
    }
    _remoteOwnsPlayback = false;
  }

  Future<void> _resumePausedHandoff(int generation, String mediaPath) async {
    if (_pausedHandoffGeneration != generation ||
        _pausedHandoffMediaPath != mediaPath) {
      return;
    }
    final bool shouldResume = _pausedHandoffAutoplay;
    _clearPausedHandoff();
    if (shouldResume &&
        !_disposed &&
        _localController.currentMediaPath == mediaPath &&
        !_localController.isPlaying) {
      await _localController.togglePlayback();
    }
  }

  void _clearPausedHandoff() {
    _pausedHandoffGeneration = null;
    _pausedHandoffMediaPath = null;
    _pausedHandoffPosition = Duration.zero;
    _pausedHandoffAutoplay = false;
  }

  @override
  void dispose() {
    _disposed = true;
    _openGeneration += 1;
    _handoffGeneration += 1;
    _audioModeGeneration += 1;
    _pitchGeneration += 1;
    _clearPausedHandoff();
    _localController.removeListener(_handleLocalChanged);
    _castController.removeListener(_handleCastChanged);
    _localController.dispose();
    super.dispose();
  }
}
