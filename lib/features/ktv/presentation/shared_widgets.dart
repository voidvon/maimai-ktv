import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:ktv2/ktv2.dart';

import '../../../core/localization/localization_extensions.dart';
import '../../cast/presentation/cast_scope.dart';
import '../application/ktv_controller.dart';
import 'home_page.dart';
import 'ktv_presentation_helpers.dart';
import 'songbook_page.dart';

class GradientShell extends StatelessWidget {
  const GradientShell({super.key, required this.child, required this.padding});

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return Padding(padding: padding, child: child);
  }
}

class PlayerProgressTrack extends StatefulWidget {
  const PlayerProgressTrack({
    super.key,
    required this.controller,
    required this.thickness,
    required this.barHeight,
    this.previewProgress,
    this.trackShape,
    this.activeTrackColor = const Color(0xFFFF4D8D),
    this.inactiveTrackColor = const Color(0x33FFFFFF),
    this.disabledInactiveTrackColor = const Color(0x33FFFFFF),
    this.overlayColor = const Color(0x29FF4D8D),
  });

  final PlayerController controller;
  final double thickness;
  final double barHeight;
  final double? previewProgress;
  final SliderTrackShape? trackShape;
  final Color activeTrackColor;
  final Color inactiveTrackColor;
  final Color disabledInactiveTrackColor;
  final Color overlayColor;

  @override
  State<PlayerProgressTrack> createState() => _PlayerProgressTrackState();
}

class _PlayerProgressTrackState extends State<PlayerProgressTrack> {
  double? _previewProgress;
  bool _isDragging = false;
  int _interactionId = 0;

  void _handlePreviewStart(double progress) {
    _interactionId += 1;
    setState(() {
      _isDragging = true;
      _previewProgress = progress;
    });
  }

  void _handlePreviewChanged(double progress) {
    setState(() {
      _previewProgress = progress;
    });
  }

  Future<void> _handlePreviewEnd(double progress) async {
    final int interactionId = _interactionId;
    setState(() {
      _isDragging = false;
      _previewProgress = progress;
    });
    await widget.controller.seekToProgress(progress);
    if (!mounted || _isDragging || interactionId != _interactionId) {
      return;
    }
    setState(() {
      _previewProgress = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (BuildContext context, Widget? child) {
        final bool hasMedia =
            widget.controller.hasMedia &&
            widget.controller.playbackDuration > Duration.zero;
        final double displayedProgress = hasMedia
            ? (widget.previewProgress ??
                  _previewProgress ??
                  widget.controller.playbackProgress)
            : 0;
        return SizedBox(
          height: widget.barHeight,
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              if (!constraints.hasBoundedWidth || constraints.maxWidth <= 0) {
                return const SizedBox.shrink();
              }
              return SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: widget.thickness,
                  trackShape: widget.trackShape,
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 0,
                  ),
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 12,
                  ),
                  activeTrackColor: widget.activeTrackColor,
                  inactiveTrackColor: widget.inactiveTrackColor,
                  disabledInactiveTrackColor: widget.disabledInactiveTrackColor,
                  overlayColor: widget.overlayColor,
                ),
                child: Slider(
                  value: displayedProgress,
                  onChangeStart: hasMedia ? _handlePreviewStart : null,
                  onChanged: hasMedia ? _handlePreviewChanged : null,
                  onChangeEnd: hasMedia ? _handlePreviewEnd : null,
                ),
              );
            },
          ),
        );
      },
    );
  }
}

class PersistentPreviewSurface extends StatelessWidget {
  const PersistentPreviewSurface({
    super.key,
    required this.controller,
    required this.routeResolver,
  });

  final PlayerController controller;
  final KtvRoute Function() routeResolver;

  @override
  Widget build(BuildContext context) {
    final bool isHome = routeResolver() == KtvRoute.home;
    return KtvPlayerView(
      controller: controller,
      backgroundColor: isHome
          ? const Color(0xFF0A0018)
          : const Color(0xFF090013),
      placeholder: isHome
          ? const HomePreviewPlaceholder()
          : const SongPreviewPlaceholder(),
    );
  }
}

class PreviewViewportHost extends StatefulWidget {
  const PreviewViewportHost({
    super.key,
    required this.controller,
    required this.previewSurface,
    required this.rect,
    required this.isFullscreen,
    required this.onEnterFullscreen,
    required this.onBackToSongBook,
    required this.onToggleAudioMode,
    required this.onTogglePlayback,
    required this.onRestartPlayback,
    required this.onSkipSong,
  });

  final PlayerController controller;
  final Widget previewSurface;
  final Rect rect;
  final bool isFullscreen;
  final VoidCallback onEnterFullscreen;
  final VoidCallback onBackToSongBook;
  final VoidCallback onToggleAudioMode;
  final VoidCallback onTogglePlayback;
  final VoidCallback onRestartPlayback;
  final VoidCallback onSkipSong;

  @override
  State<PreviewViewportHost> createState() => _PreviewViewportHostState();
}

class _PreviewViewportHostState extends State<PreviewViewportHost> {
  static const double _nonFullscreenProgressControlHeight = 28;

  bool _showControls = false;
  bool _canToggleControls = false;
  double? _previewProgress;
  bool _isScrubbing = false;
  int _scrubInteractionId = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _canToggleControls = true;
    });
  }

  @override
  void didUpdateWidget(covariant PreviewViewportHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.isFullscreen && _showControls) {
      setState(() => _showControls = false);
    }
  }

  void _toggleControlsVisibility() {
    if (!_canToggleControls) {
      return;
    }
    setState(() => _showControls = !_showControls);
  }

  void _handleBackToSongBook() {
    widget.onBackToSongBook();
  }

  bool get _hasSeekableMedia =>
      widget.controller.hasMedia &&
      widget.controller.playbackDuration > Duration.zero;

  double get _displayedProgress =>
      (_previewProgress ?? widget.controller.playbackProgress)
          .clamp(0.0, 1.0)
          .toDouble();

  Duration get _displayedPosition => _hasSeekableMedia
      ? _positionForProgress(
          widget.controller.playbackDuration,
          _displayedProgress,
        )
      : widget.controller.playbackPosition;

  void _handlePreviewTap() {
    widget.onEnterFullscreen();
  }

  void _handleFullscreenTap() {
    _toggleControlsVisibility();
  }

  void _handleScrubStart(DragStartDetails details) {
    if (!_hasSeekableMedia) {
      return;
    }
    _scrubInteractionId += 1;
    setState(() {
      _isScrubbing = true;
      _previewProgress = widget.controller.playbackProgress;
      if (widget.isFullscreen) {
        _showControls = true;
      }
    });
  }

  void _handleScrubUpdate(DragUpdateDetails details) {
    if (!_isScrubbing || widget.rect.width <= 0) {
      return;
    }
    final double delta = details.primaryDelta ?? details.delta.dx;
    setState(() {
      _previewProgress =
          ((_previewProgress ?? widget.controller.playbackProgress) +
                  (delta / widget.rect.width))
              .clamp(0.0, 1.0)
              .toDouble();
    });
  }

  Future<void> _handleScrubComplete() async {
    if (!_isScrubbing) {
      return;
    }
    final double progress =
        (_previewProgress ?? widget.controller.playbackProgress)
            .clamp(0.0, 1.0)
            .toDouble();
    final int interactionId = _scrubInteractionId;
    setState(() {
      _isScrubbing = false;
    });
    await widget.controller.seekToProgress(progress);
    if (!mounted || _isScrubbing || interactionId != _scrubInteractionId) {
      return;
    }
    setState(() {
      _previewProgress = null;
    });
  }

  void _handleScrubCancel() {
    if (!_isScrubbing) {
      return;
    }
    setState(() {
      _isScrubbing = false;
      _previewProgress = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final BorderRadius borderRadius = widget.isFullscreen
        ? BorderRadius.zero
        : const BorderRadius.all(Radius.circular(14));

    return Positioned(
      left: widget.rect.left,
      top: widget.rect.top,
      width: widget.rect.width,
      height: widget.rect.height,
      child: ClipRRect(
        borderRadius: borderRadius,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            widget.previewSurface,
            if (!widget.isFullscreen) ...<Widget>[
              Positioned.fill(
                child: Material(
                  color: Colors.transparent,
                  child: GestureDetector(
                    key: const ValueKey<String>('preview-tap-target'),
                    behavior: HitTestBehavior.opaque,
                    onTap: _handlePreviewTap,
                    onHorizontalDragStart: _handleScrubStart,
                    onHorizontalDragUpdate: _handleScrubUpdate,
                    onHorizontalDragEnd: (_) => _handleScrubComplete(),
                    onHorizontalDragCancel: _handleScrubCancel,
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: PlayerProgressTrack(
                  controller: widget.controller,
                  previewProgress: _previewProgress,
                  thickness: 2,
                  barHeight: _nonFullscreenProgressControlHeight,
                  trackShape: const _BottomAlignedSliderTrackShape(),
                  activeTrackColor: const Color(0x73FF9DBD),
                  inactiveTrackColor: Colors.transparent,
                  disabledInactiveTrackColor: Colors.transparent,
                  overlayColor: const Color(0x0DFF9DBD),
                ),
              ),
            ] else ...<Widget>[
              Positioned.fill(
                child: GestureDetector(
                  key: const ValueKey<String>(
                    'fullscreen-preview-gesture-target',
                  ),
                  behavior: HitTestBehavior.opaque,
                  onTap: _handleFullscreenTap,
                  onHorizontalDragStart: _handleScrubStart,
                  onHorizontalDragUpdate: _handleScrubUpdate,
                  onHorizontalDragEnd: (_) => _handleScrubComplete(),
                  onHorizontalDragCancel: _handleScrubCancel,
                ),
              ),
              Positioned.fill(
                child: IgnorePointer(
                  ignoring: !_showControls,
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 160),
                    transitionBuilder:
                        (Widget child, Animation<double> animation) =>
                            FadeTransition(opacity: animation, child: child),
                    child: _showControls
                        ? SafeArea(
                            child: AnimatedBuilder(
                              key: const ValueKey<String>(
                                'fullscreen-preview-controls',
                              ),
                              animation: widget.controller,
                              builder: (BuildContext context, Widget? child) {
                                final CastScope? castScope = CastScope.maybeOf(
                                  context,
                                );
                                final bool hasMedia =
                                    widget.controller.hasMedia &&
                                    widget.controller.playbackDuration >
                                        Duration.zero;
                                return Column(
                                  children: <Widget>[
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        14,
                                        10,
                                        14,
                                        0,
                                      ),
                                      child: SingleChildScrollView(
                                        scrollDirection: Axis.horizontal,
                                        child: Row(
                                          children: <Widget>[
                                            FullscreenToolbarButton(
                                              label:
                                                  context.l10n.backToSongbook,
                                              icon: Icons.arrow_back_rounded,
                                              onPressed: _handleBackToSongBook,
                                            ),
                                            if (castScope != null &&
                                                (castScope
                                                        .controller
                                                        .state
                                                        .isSupported ||
                                                    castScope
                                                        .controller
                                                        .state
                                                        .isConnected)) ...<
                                              Widget
                                            >[
                                              const SizedBox(width: 8),
                                              FullscreenToolbarButton(
                                                label: castScope.actionLabel(
                                                  context,
                                                ),
                                                icon:
                                                    castScope
                                                        .controller
                                                        .state
                                                        .isConnected
                                                    ? Icons.cast_connected
                                                    : Icons.cast,
                                                onPressed:
                                                    castScope.onCastPressed,
                                              ),
                                            ],
                                            const SizedBox(width: 8),
                                            FullscreenToolbarButton(
                                              label:
                                                  widget
                                                          .controller
                                                          .audioOutputMode ==
                                                      AudioOutputMode
                                                          .accompaniment
                                                  ? context.l10n.originalVocal
                                                  : context.l10n.accompaniment,
                                              icon: Icons.mic_rounded,
                                              onPressed:
                                                  widget.controller.hasMedia
                                                  ? widget.onToggleAudioMode
                                                  : null,
                                            ),
                                            const SizedBox(width: 8),
                                            FullscreenToolbarButton(
                                              label: context.l10n.pitchDown,
                                              icon: Icons.remove_rounded,
                                              onPressed:
                                                  widget.controller.hasMedia &&
                                                      widget
                                                              .controller
                                                              .pitchShiftSemitones >
                                                          PlayerController
                                                              .minPitchShiftSemitones
                                                  ? () => widget.controller
                                                        .shiftPitchBy(-1)
                                                        .ignore()
                                                  : null,
                                            ),
                                            const SizedBox(width: 8),
                                            FullscreenToolbarButton(
                                              label: context.pitchShiftLabel(
                                                widget
                                                    .controller
                                                    .pitchShiftSemitones,
                                              ),
                                              icon: Icons.music_note_rounded,
                                              onPressed:
                                                  widget.controller.hasMedia
                                                  ? () => widget.controller
                                                        .resetPitchShift()
                                                        .ignore()
                                                  : null,
                                            ),
                                            const SizedBox(width: 8),
                                            FullscreenToolbarButton(
                                              label: context.l10n.pitchUp,
                                              icon: Icons.add_rounded,
                                              onPressed:
                                                  widget.controller.hasMedia &&
                                                      widget
                                                              .controller
                                                              .pitchShiftSemitones <
                                                          PlayerController
                                                              .maxPitchShiftSemitones
                                                  ? () => widget.controller
                                                        .shiftPitchBy(1)
                                                        .ignore()
                                                  : null,
                                            ),
                                            const SizedBox(width: 8),
                                            FullscreenToolbarButton(
                                              label: widget.controller.isPlaying
                                                  ? context.l10n.pause
                                                  : context.l10n.play,
                                              icon: widget.controller.isPlaying
                                                  ? Icons.pause_rounded
                                                  : Icons.play_arrow_rounded,
                                              onPressed: hasMedia
                                                  ? widget.onTogglePlayback
                                                  : null,
                                            ),
                                            const SizedBox(width: 8),
                                            FullscreenToolbarButton(
                                              label: context.l10n.replay,
                                              icon: Icons.replay_rounded,
                                              onPressed: hasMedia
                                                  ? widget.onRestartPlayback
                                                  : null,
                                            ),
                                            const SizedBox(width: 8),
                                            FullscreenToolbarButton(
                                              label: context.l10n.skip,
                                              icon: Icons.skip_next_rounded,
                                              onPressed: hasMedia
                                                  ? widget.onSkipSong
                                                  : null,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    const Spacer(),
                                    Container(
                                      margin: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                      ),
                                      padding: const EdgeInsets.fromLTRB(
                                        8,
                                        8,
                                        8,
                                        10,
                                      ),
                                      decoration: BoxDecoration(
                                        gradient: const LinearGradient(
                                          begin: Alignment.topCenter,
                                          end: Alignment.bottomCenter,
                                          colors: <Color>[
                                            Color(0x30000000),
                                            Color(0xA0000000),
                                          ],
                                        ),
                                        borderRadius: BorderRadius.circular(14),
                                      ),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: <Widget>[
                                          PlayerProgressTrack(
                                            controller: widget.controller,
                                            previewProgress: _previewProgress,
                                            thickness: 4,
                                            barHeight: 18,
                                          ),
                                          Padding(
                                            padding: const EdgeInsets.only(
                                              top: 2,
                                            ),
                                            child: Row(
                                              children: <Widget>[
                                                Text(
                                                  formatPlaybackDuration(
                                                    _displayedPosition,
                                                  ),
                                                  style: const TextStyle(
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w500,
                                                    color: Color(0xD6FFFFFF),
                                                  ),
                                                ),
                                                const Spacer(),
                                                Text(
                                                  formatPlaybackDuration(
                                                    widget
                                                        .controller
                                                        .playbackDuration,
                                                  ),
                                                  style: const TextStyle(
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w500,
                                                    color: Color(0xB8FFFFFF),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                );
                              },
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

Duration _positionForProgress(Duration duration, double progress) {
  final int durationMs = duration.inMilliseconds;
  if (durationMs <= 0) {
    return Duration.zero;
  }
  return Duration(
    milliseconds: (durationMs * progress.clamp(0.0, 1.0)).round(),
  );
}

class FullscreenToolbarButton extends StatelessWidget {
  const FullscreenToolbarButton({
    super.key,
    required this.label,
    required this.icon,
    this.onPressed,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final bool isEnabled = onPressed != null;
    final BorderRadius borderRadius = BorderRadius.circular(14);
    final Color foregroundColor = isEnabled
        ? const Color(0xFFF6F7FF)
        : const Color(0xA6FFFFFF);
    const List<Shadow> foregroundShadows = <Shadow>[
      Shadow(color: Color(0xCC000000), blurRadius: 10, offset: Offset(0, 1)),
    ];
    return DecoratedBox(
      decoration: BoxDecoration(
        color: isEnabled ? const Color(0xC21A0E2E) : const Color(0x991A0E2E),
        borderRadius: borderRadius,
        border: Border.all(
          color: isEnabled ? const Color(0x52FFFFFF) : const Color(0x2EFFFFFF),
        ),
        boxShadow: const <BoxShadow>[
          BoxShadow(
            color: Color(0x73000000),
            blurRadius: 18,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: borderRadius,
          onTap: onPressed,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  icon,
                  size: 16,
                  color: foregroundColor,
                  shadows: foregroundShadows,
                ),
                const SizedBox(width: 4),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: foregroundColor,
                    shadows: foregroundShadows,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class KtvAtmosphereBackground extends StatelessWidget {
  const KtvAtmosphereBackground({super.key});

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: const <Widget>[
          Positioned(
            left: -80,
            top: -120,
            child: _GlowOrb(size: 260, color: Color(0xFFAA4DFF)),
          ),
          Positioned(
            right: -60,
            top: 80,
            child: _GlowOrb(size: 220, color: Color(0xFFFF5A7A)),
          ),
          Positioned(
            left: 120,
            bottom: -100,
            child: _GlowOrb(size: 240, color: Color(0xFF3E7BFF)),
          ),
          Positioned(
            right: 80,
            bottom: 120,
            child: _GlowOrb(size: 180, color: Color(0xFFFFB245)),
          ),
        ],
      ),
    );
  }
}

class _GlowOrb extends StatelessWidget {
  const _GlowOrb({required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          colors: <Color>[
            color.withValues(alpha: 0.28),
            color.withValues(alpha: 0.12),
            color.withValues(alpha: 0),
          ],
        ),
      ),
    );
  }
}

class _BottomAlignedSliderTrackShape extends RoundedRectSliderTrackShape {
  const _BottomAlignedSliderTrackShape();

  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final double trackHeight = sliderTheme.trackHeight ?? 0;
    final double trackLeft = offset.dx;
    final double trackWidth = math.max(0, parentBox.size.width);
    final double trackTop = offset.dy + parentBox.size.height - trackHeight;
    return Rect.fromLTWH(trackLeft, trackTop, trackWidth, trackHeight);
  }
}
