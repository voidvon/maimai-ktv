import 'package:flutter/material.dart';
import 'package:ktv2/ktv2.dart';

import '../../../core/localization/localization_extensions.dart';
import '../../../core/models/artist.dart';
import '../../../l10n/generated/app_localizations.dart';

class SongBookActionRow extends StatelessWidget {
  const SongBookActionRow({
    super.key,
    required this.controller,
    required this.queueCount,
    required this.compact,
    required this.onQueuePressed,
    required this.onSettingsPressed,
    required this.onToggleAudioMode,
    required this.onTogglePlayback,
    required this.onRestartPlayback,
    required this.onSkipSong,
  });

  final PlayerController controller;
  final int queueCount;
  final bool compact;
  final VoidCallback? onQueuePressed;
  final VoidCallback onSettingsPressed;
  final VoidCallback onToggleAudioMode;
  final VoidCallback onTogglePlayback;
  final VoidCallback onRestartPlayback;
  final VoidCallback onSkipSong;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (BuildContext context, Widget? child) {
        return Align(
          alignment: compact ? Alignment.centerLeft : Alignment.centerRight,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                ActionPill(
                  label: context.l10n.queuedCount(queueCount),
                  icon: Icons.queue_music_rounded,
                  onPressed: onQueuePressed,
                ),
                const SizedBox(width: 4),
                ActionPill(
                  label:
                      controller.audioOutputMode ==
                          AudioOutputMode.accompaniment
                      ? context.l10n.originalVocal
                      : context.l10n.accompaniment,
                  icon: Icons.mic_rounded,
                  onPressed: controller.hasMedia ? onToggleAudioMode : null,
                ),
                const SizedBox(width: 4),
                ActionPill(
                  label: context.l10n.pitchDown,
                  icon: Icons.remove_rounded,
                  onPressed:
                      controller.hasMedia &&
                          controller.pitchShiftSemitones >
                              PlayerController.minPitchShiftSemitones
                      ? () => controller.shiftPitchBy(-1)
                      : null,
                ),
                const SizedBox(width: 4),
                ActionPill(
                  label: context.pitchShiftLabel(
                    controller.pitchShiftSemitones,
                  ),
                  icon: Icons.music_note_rounded,
                  onPressed: controller.hasMedia
                      ? controller.resetPitchShift
                      : null,
                ),
                const SizedBox(width: 4),
                ActionPill(
                  label: context.l10n.pitchUp,
                  icon: Icons.add_rounded,
                  onPressed:
                      controller.hasMedia &&
                          controller.pitchShiftSemitones <
                              PlayerController.maxPitchShiftSemitones
                      ? () => controller.shiftPitchBy(1)
                      : null,
                ),
                const SizedBox(width: 4),
                ActionPill(
                  label: context.l10n.skip,
                  icon: Icons.skip_next_rounded,
                  onPressed: controller.hasMedia || queueCount > 0
                      ? onSkipSong
                      : null,
                ),
                const SizedBox(width: 4),
                ActionPill(
                  label: controller.isPlaying
                      ? context.l10n.pause
                      : context.l10n.play,
                  icon: controller.isPlaying
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  onPressed: controller.hasMedia ? onTogglePlayback : null,
                ),
                const SizedBox(width: 4),
                ActionPill(
                  label: context.l10n.replay,
                  icon: Icons.replay_rounded,
                  onPressed: controller.hasMedia ? onRestartPlayback : null,
                ),
                const SizedBox(width: 4),
                ActionPill(
                  label: context.l10n.settings,
                  icon: Icons.settings_rounded,
                  onPressed: onSettingsPressed,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class ActionPill extends StatelessWidget {
  const ActionPill({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.padding = const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final bool isEnabled = onPressed != null;
    return Material(
      color: isEnabled ? const Color(0x1AFFFFFF) : const Color(0x0DFFFFFF),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: isEnabled ? onPressed : null,
        child: Padding(
          padding: padding,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (icon != null) ...<Widget>[
                Icon(
                  icon,
                  size: 12,
                  color: isEnabled
                      ? const Color(0xCCFFF7FF)
                      : const Color(0x7AFFF7FF),
                ),
                const SizedBox(width: 4),
              ],
              Text(
                label,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  color: isEnabled
                      ? const Color(0xCCFFF7FF)
                      : const Color(0x7AFFF7FF),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class SongTile extends StatelessWidget {
  const SongTile({
    super.key,
    required this.title,
    required this.subtitle,
    this.l10n,
    this.highlighted = false,
    this.compact = false,
    this.downloadProgress,
    this.downloadProgressListenable,
    this.downloadProgressBuilder,
    this.progressKey,
    this.trailing,
    this.onTap,
  });

  static const BoxDecoration _tileDecoration = BoxDecoration(
    color: Color(0xFF211233),
    borderRadius: BorderRadius.all(Radius.circular(8)),
    border: Border.fromBorderSide(BorderSide(color: Color(0xFF36244A))),
  );
  static const BoxDecoration _highlightedTileDecoration = BoxDecoration(
    color: Color(0xFF33204A),
    borderRadius: BorderRadius.all(Radius.circular(8)),
    border: Border.fromBorderSide(BorderSide(color: Color(0xFF36244A))),
  );
  static const TextStyle _titleStyle = TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w600,
    height: 1.1,
    color: Color(0xEDFFF7FF),
  );
  static const TextStyle _compactTitleStyle = TextStyle(
    fontSize: 10,
    fontWeight: FontWeight.w600,
    height: 1.1,
    color: Color(0xEDFFF7FF),
  );
  static const TextStyle _subtitleStyle = TextStyle(
    fontSize: 9,
    fontWeight: FontWeight.w500,
    height: 1.1,
    color: Color(0xB8F3DAFF),
  );
  static const TextStyle _compactSubtitleStyle = TextStyle(
    fontSize: 8,
    fontWeight: FontWeight.w500,
    height: 1.1,
    color: Color(0xB8F3DAFF),
  );
  static const TextStyle _highlightedSubtitleStyle = TextStyle(
    fontSize: 9,
    fontWeight: FontWeight.w500,
    height: 1.1,
    color: Color(0xCCF3DAFF),
  );
  static const TextStyle _compactHighlightedSubtitleStyle = TextStyle(
    fontSize: 8,
    fontWeight: FontWeight.w500,
    height: 1.1,
    color: Color(0xCCF3DAFF),
  );

  final String title;
  final String subtitle;
  final AppLocalizations? l10n;
  final bool highlighted;
  final bool compact;
  final double? downloadProgress;
  final Listenable? downloadProgressListenable;
  final double? Function()? downloadProgressBuilder;
  final Key? progressKey;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final double? normalizedDownloadProgress = downloadProgress
        ?.clamp(0, 1)
        .toDouble();
    final double horizontalPadding = compact ? 10 : 12;
    final double verticalPadding = compact ? 4 : 5;
    final double textGap = compact ? 2 : 4;
    final double trailingGap = compact ? 6 : 8;
    final double progressGap = compact ? 3 : 4;
    final double progressHeight = compact ? 2 : 2.5;
    final TextStyle titleStyle = compact ? _compactTitleStyle : _titleStyle;
    final TextStyle subtitleStyle = compact
        ? (highlighted
              ? _compactHighlightedSubtitleStyle
              : _compactSubtitleStyle)
        : (highlighted ? _highlightedSubtitleStyle : _subtitleStyle);

    return Semantics(
      button: onTap != null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: DecoratedBox(
          decoration: highlighted
              ? _highlightedTileDecoration
              : _tileDecoration,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              horizontalPadding,
              verticalPadding,
              compact ? 8 : 10,
              verticalPadding,
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Expanded(
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: <Widget>[
                            Text(
                              _resolveSongTitle(context, title),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: titleStyle,
                            ),
                            SizedBox(height: textGap),
                            Text(
                              _resolveSongSubtitle(context, subtitle),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: subtitleStyle,
                            ),
                          ],
                        ),
                      ),
                      if (trailing != null) ...<Widget>[
                        SizedBox(width: trailingGap),
                        trailing!,
                      ],
                    ],
                  ),
                ),
                if (downloadProgressListenable != null &&
                    downloadProgressBuilder != null)
                  ListenableBuilder(
                    listenable: downloadProgressListenable!,
                    builder: (BuildContext context, _) {
                      final double? liveProgress = downloadProgressBuilder!()
                          ?.clamp(0, 1)
                          .toDouble();
                      if (liveProgress == null) {
                        return const SizedBox.shrink();
                      }
                      return _buildProgressBar(
                        progress: liveProgress,
                        progressGap: progressGap,
                        progressHeight: progressHeight,
                      );
                    },
                  )
                else if (normalizedDownloadProgress != null)
                  _buildProgressBar(
                    progress: normalizedDownloadProgress,
                    progressGap: progressGap,
                    progressHeight: progressHeight,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildProgressBar({
    required double progress,
    required double progressGap,
    required double progressHeight,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        SizedBox(height: progressGap),
        ClipRRect(
          borderRadius: BorderRadius.circular(progressHeight),
          child: LinearProgressIndicator(
            key: progressKey,
            value: progress,
            minHeight: progressHeight,
            backgroundColor: const Color(0x14FFFFFF),
            valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFFFFD85E)),
          ),
        ),
      ],
    );
  }

  String _resolveSongTitle(BuildContext context, String rawTitle) {
    final String normalized = rawTitle.trim();
    if (normalized.isEmpty || normalized == '未知歌曲') {
      return (l10n ?? context.l10n).unknownSong;
    }
    return rawTitle;
  }

  String _resolveSongSubtitle(BuildContext context, String rawSubtitle) {
    if (rawSubtitle.trim().isEmpty) {
      return rawSubtitle;
    }
    final int separatorIndex = rawSubtitle.indexOf(' · ');
    if (separatorIndex == -1) {
      return _resolveArtistName(context, rawSubtitle);
    }
    final String artistPart = rawSubtitle.substring(0, separatorIndex);
    final String localizedArtist = _resolveArtistName(context, artistPart);
    if (localizedArtist == artistPart) {
      return rawSubtitle;
    }
    return '$localizedArtist${rawSubtitle.substring(separatorIndex)}';
  }

  String _resolveArtistName(BuildContext context, String artist) {
    final String normalized = artist.trim();
    if (normalized.isEmpty || normalized == '未识别歌手' || normalized == '未知歌手') {
      return (l10n ?? context.l10n).unknownArtist;
    }
    return artist;
  }
}

class SongTileIconButton extends StatelessWidget {
  const SongTileIconButton({
    super.key,
    required this.icon,
    this.color,
    this.onPressed,
    this.size = 28,
    this.iconSize = 16,
    this.preserveColorWhenDisabled = false,
  });

  final IconData icon;
  final Color? color;
  final VoidCallback? onPressed;
  final double size;
  final double iconSize;
  final bool preserveColorWhenDisabled;

  @override
  Widget build(BuildContext context) {
    final bool isEnabled = onPressed != null;
    return Semantics(
      button: isEnabled,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onPressed,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: isEnabled ? const Color(0xFF2C1D3E) : Colors.transparent,
            shape: BoxShape.circle,
          ),
          child: SizedBox(
            width: size,
            height: size,
            child: Icon(
              icon,
              size: iconSize,
              color: isEnabled || preserveColorWhenDisabled
                  ? (color ?? const Color(0xB8F3DAFF))
                  : const Color(0x7AFFF7FF),
            ),
          ),
        ),
      ),
    );
  }
}

class ArtistTile extends StatelessWidget {
  const ArtistTile({
    super.key,
    required this.artist,
    this.onTap,
    this.compact = false,
    this.avatarSize,
  });

  final Artist artist;
  final VoidCallback? onTap;
  final bool compact;
  final double? avatarSize;

  @override
  Widget build(BuildContext context) {
    final String badgeLabel = artist.songCount.toString();
    final String displayName = context.localizedArtistName(artist.name);
    final String avatarLabel = displayName == artist.name
        ? artist.avatarLabel
        : String.fromCharCodes(displayName.runes.take(3));
    final double horizontalPadding = compact ? 2 : 6;
    final double verticalPadding = compact ? 1 : 4;
    final double nameFontSize = compact ? 12 : 13;
    final double nameGap = compact ? 6 : 10;
    final double effectiveAvatarSize = avatarSize ?? (compact ? 42.0 : 48.0);
    final double avatarLabelFontSize = (effectiveAvatarSize * 0.32).clamp(
      compact ? 8.5 : 10.5,
      compact ? 10.5 : 13,
    );
    final double badgeFontSize = (effectiveAvatarSize * 0.24).clamp(
      compact ? 7.5 : 8.5,
      compact ? 9.0 : 10.5,
    );
    final double badgeHorizontalPadding = (effectiveAvatarSize * 0.14).clamp(
      4.0,
      6.0,
    );
    final double badgeVerticalPadding = (effectiveAvatarSize * 0.05).clamp(
      1.5,
      2.5,
    );
    final Widget avatar = Stack(
      clipBehavior: Clip.none,
      children: <Widget>[
        Container(
          width: effectiveAvatarSize,
          height: effectiveAvatarSize,
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: <Color>[Color(0xFF8BC4FF), Color(0xFF7562FF)],
            ),
          ),
          alignment: Alignment.center,
          child: Text(
            avatarLabel,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: avatarLabelFontSize,
              fontWeight: FontWeight.w800,
              color: Colors.white,
            ),
          ),
        ),
        Positioned(
          right: compact ? -6 : -4,
          bottom: compact ? -4 : -2,
          child: Container(
            constraints: BoxConstraints(
              minWidth: badgeFontSize + (badgeHorizontalPadding * 2),
            ),
            padding: EdgeInsets.symmetric(
              horizontal: badgeHorizontalPadding,
              vertical: badgeVerticalPadding,
            ),
            decoration: BoxDecoration(
              color: const Color(0xFFFF8A63),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: const Color(0xCCFFF7FF), width: 0.8),
            ),
            child: Text(
              badgeLabel,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: badgeFontSize,
                fontWeight: FontWeight.w700,
                color: Colors.white,
                height: 1,
              ),
            ),
          ),
        ),
      ],
    );

    return Semantics(
      button: onTap != null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: horizontalPadding,
            vertical: verticalPadding,
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              avatar,
              SizedBox(height: nameGap),
              Text(
                displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: nameFontSize,
                  fontWeight: FontWeight.w700,
                  height: 1.05,
                  color: const Color(0xEDFFF7FF),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class EmptyContentCard extends StatelessWidget {
  const EmptyContentCard({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 18),
      decoration: BoxDecoration(
        color: const Color(0x14FFFFFF),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0x14FFFFFF)),
      ),
      child: Text(
        message,
        textAlign: TextAlign.center,
        style: const TextStyle(color: Color(0xCCF3DAFF), height: 1.5),
      ),
    );
  }
}

class SongBookSearchField extends StatelessWidget {
  const SongBookSearchField({
    super.key,
    required this.controller,
    required this.placeholder,
    required this.enableSystemKeyboard,
    required this.onBackspacePressed,
    required this.onClearPressed,
  });

  final TextEditingController controller;
  final String placeholder;
  final bool enableSystemKeyboard;
  final VoidCallback onBackspacePressed;
  final VoidCallback onClearPressed;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 32,
      decoration: BoxDecoration(
        color: const Color(0x24FFFFFF),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          const SizedBox(width: 8),
          const Icon(Icons.search_rounded, size: 14, color: Color(0xCCFFF2FF)),
          const SizedBox(width: 6),
          Expanded(
            child: TextField(
              controller: controller,
              readOnly: !enableSystemKeyboard,
              showCursor: enableSystemKeyboard,
              enableInteractiveSelection: enableSystemKeyboard,
              maxLines: 1,
              textAlignVertical: TextAlignVertical.center,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: Color(0xFFFFF7FF),
              ),
              decoration: InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                hintText: placeholder,
                hintMaxLines: 1,
                hintStyle: const TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  color: Color(0x99F2DFFF),
                ),
              ),
            ),
          ),
          IconButton(
            onPressed: onBackspacePressed,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 26, height: 26),
            style: IconButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: const Size(26, 26),
              fixedSize: const Size(26, 26),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            splashRadius: 14,
            iconSize: 14,
            color: const Color(0xCCFFF2FF),
            icon: const Icon(Icons.backspace_outlined),
          ),
          const SizedBox(width: 2),
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: Material(
              color: const Color(0x24FFFFFF),
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: onClearPressed,
                child: const SizedBox(
                  width: 16,
                  height: 16,
                  child: Icon(
                    Icons.close_rounded,
                    size: 10,
                    color: Color(0xCCFFF2FF),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
