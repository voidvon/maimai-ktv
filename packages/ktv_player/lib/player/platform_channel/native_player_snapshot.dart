class NativePlayerSnapshot {
  const NativePlayerSnapshot({
    required this.isPlaying,
    required this.isPlaybackCompleted,
    required this.hasVideoOutput,
    required this.playbackPosition,
    required this.playbackDuration,
    required this.videoTrackCount,
    required this.audioTrackCount,
    required this.pitchShiftSemitones,
    required this.selectedAudioTrackTitle,
    required this.selectedAudioChannelCount,
    required this.playbackError,
    this.textureId,
    this.videoWidth = 0,
    this.videoHeight = 0,
  });

  factory NativePlayerSnapshot.fromMap(Map<Object?, Object?> snapshot) {
    return NativePlayerSnapshot(
      isPlaying: snapshot['isPlaying'] == true,
      isPlaybackCompleted: snapshot['isPlaybackCompleted'] == true,
      hasVideoOutput: snapshot['hasVideoOutput'] == true,
      playbackPosition: Duration(
        milliseconds: (snapshot['playbackPositionMs'] as num?)?.round() ?? 0,
      ),
      playbackDuration: Duration(
        milliseconds: (snapshot['playbackDurationMs'] as num?)?.round() ?? 0,
      ),
      videoTrackCount: (snapshot['videoTrackCount'] as num?)?.round() ?? 0,
      audioTrackCount: (snapshot['audioTrackCount'] as num?)?.round() ?? 0,
      pitchShiftSemitones:
          (snapshot['pitchShiftSemitones'] as num?)?.round() ?? 0,
      selectedAudioTrackTitle: snapshot['selectedAudioTrackTitle'] as String?,
      selectedAudioChannelCount: (snapshot['selectedAudioChannelCount'] as num?)
          ?.round(),
      playbackError: snapshot['playbackError'] as String?,
      textureId: (snapshot['textureId'] as num?)?.toInt(),
      videoWidth: (snapshot['videoWidth'] as num?)?.round() ?? 0,
      videoHeight: (snapshot['videoHeight'] as num?)?.round() ?? 0,
    );
  }

  final bool isPlaying;
  final bool isPlaybackCompleted;
  final bool hasVideoOutput;
  final Duration playbackPosition;
  final Duration playbackDuration;
  final int videoTrackCount;
  final int audioTrackCount;
  final int pitchShiftSemitones;
  final String? selectedAudioTrackTitle;
  final int? selectedAudioChannelCount;
  final String? playbackError;
  final int? textureId;
  final int videoWidth;
  final int videoHeight;
}
