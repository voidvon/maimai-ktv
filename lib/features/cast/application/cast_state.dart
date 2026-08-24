import 'package:ktv2/ktv2.dart';

class CastState {
  const CastState({
    this.snapshotRevision = -1,
    this.isSupported = false,
    this.isConnected = false,
    this.deviceName,
    this.activeSourcePath,
    this.isPreparing = false,
    this.preparationProgress = 0,
    this.isPrepared = false,
    this.hasRemoteMedia = false,
    this.isPlaying = false,
    this.isBuffering = false,
    this.isPlaybackCompleted = false,
    this.playbackPosition = Duration.zero,
    this.playbackDuration = Duration.zero,
    this.audioOutputMode = AudioOutputMode.original,
    this.error,
  });

  final int snapshotRevision;
  final bool isSupported;
  final bool isConnected;
  final String? deviceName;
  final String? activeSourcePath;
  final bool isPreparing;
  final int preparationProgress;
  final bool isPrepared;
  final bool hasRemoteMedia;
  final bool isPlaying;
  final bool isBuffering;
  final bool isPlaybackCompleted;
  final Duration playbackPosition;
  final Duration playbackDuration;
  final AudioOutputMode audioOutputMode;
  final String? error;

  CastState applySnapshot(Map<Object?, Object?> snapshot) {
    final int? incomingRevision = (snapshot['snapshotRevision'] as num?)
        ?.round();
    if (incomingRevision != null && incomingRevision < snapshotRevision) {
      return this;
    }
    final bool nextConnected = snapshot['isConnected'] as bool? ?? isConnected;
    final bool nextBuffering = snapshot['isBuffering'] as bool? ?? isBuffering;
    final int nextPositionMs = snapshot.containsKey('playbackPositionMs')
        ? (snapshot['playbackPositionMs'] as num?)?.round() ?? 0
        : playbackPosition.inMilliseconds;
    final int nextDurationMs = snapshot.containsKey('playbackDurationMs')
        ? (snapshot['playbackDurationMs'] as num?)?.round() ?? 0
        : playbackDuration.inMilliseconds;
    final bool preserveLastRemoteState = isConnected && !nextConnected;
    final bool preservePositionWhileLoading =
        nextConnected && nextBuffering && nextPositionMs == 0;
    final Object? nextAudioOutputMode = snapshot['audioOutputMode'];
    return CastState(
      snapshotRevision: incomingRevision ?? snapshotRevision,
      isSupported: snapshot['isSupported'] as bool? ?? isSupported,
      isConnected: nextConnected,
      deviceName: snapshot.containsKey('deviceName')
          ? _normalizedText(snapshot['deviceName'])
          : deviceName,
      activeSourcePath: snapshot.containsKey('activeSourcePath')
          ? _normalizedText(snapshot['activeSourcePath'])
          : activeSourcePath,
      isPreparing: snapshot['isPreparing'] as bool? ?? isPreparing,
      preparationProgress:
          ((snapshot['preparationProgress'] as num?)?.round() ??
                  preparationProgress)
              .clamp(0, 100),
      isPrepared: snapshot['isPrepared'] as bool? ?? isPrepared,
      hasRemoteMedia: snapshot['hasRemoteMedia'] as bool? ?? hasRemoteMedia,
      isPlaying: preserveLastRemoteState
          ? isPlaying
          : snapshot['isPlaying'] as bool? ?? isPlaying,
      isBuffering: nextBuffering,
      isPlaybackCompleted:
          snapshot['isPlaybackCompleted'] as bool? ?? isPlaybackCompleted,
      playbackPosition: Duration(
        milliseconds:
            (preserveLastRemoteState || preservePositionWhileLoading) &&
                nextPositionMs == 0
            ? playbackPosition.inMilliseconds
            : nextPositionMs,
      ),
      playbackDuration: Duration(
        milliseconds:
            (preserveLastRemoteState || preservePositionWhileLoading) &&
                nextDurationMs == 0
            ? playbackDuration.inMilliseconds
            : nextDurationMs,
      ),
      audioOutputMode: switch (nextAudioOutputMode) {
        'accompaniment' => AudioOutputMode.accompaniment,
        'original' => AudioOutputMode.original,
        _ => audioOutputMode,
      },
      error: snapshot.containsKey('error')
          ? _normalizedText(snapshot['error'])
          : error,
    );
  }

  CastState copyWith({
    Duration? playbackPosition,
    String? error,
    bool clearError = false,
  }) {
    return CastState(
      snapshotRevision: snapshotRevision,
      isSupported: isSupported,
      isConnected: isConnected,
      deviceName: deviceName,
      activeSourcePath: activeSourcePath,
      isPreparing: isPreparing,
      preparationProgress: preparationProgress,
      isPrepared: isPrepared,
      hasRemoteMedia: hasRemoteMedia,
      isPlaying: isPlaying,
      isBuffering: isBuffering,
      isPlaybackCompleted: isPlaybackCompleted,
      playbackPosition: playbackPosition ?? this.playbackPosition,
      playbackDuration: playbackDuration,
      audioOutputMode: audioOutputMode,
      error: clearError ? null : error ?? this.error,
    );
  }

  static String? _normalizedText(Object? value) {
    final String normalized = value?.toString().trim() ?? '';
    return normalized.isEmpty ? null : normalized;
  }
}
