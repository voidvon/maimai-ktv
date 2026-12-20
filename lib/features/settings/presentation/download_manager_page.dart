import 'package:flutter/material.dart';

import '../../../core/localization/localization_extensions.dart';
import '../../../core/presentation/center_overlay_toast.dart';
import '../../ktv/application/download_manager_models.dart';
import '../../ktv/application/ktv_controller.dart';
import '../../media_library/data/cloud/cloud_playback_cache.dart';

class DownloadManagerPage extends StatelessWidget {
  const DownloadManagerPage({super.key, required this.controller});

  final KtvController controller;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (BuildContext context, _) {
        final List<DownloadingSongItem> downloadingSongs =
            controller.downloadingSongs;
        final List<DownloadedSongItem> downloadedSongs =
            controller.downloadedSongs;
        return DefaultTabController(
          length: 2,
          child: Scaffold(
            backgroundColor: const Color(0xFF0A0014),
            appBar: AppBar(
              title: Text(context.l10n.downloadManager),
              backgroundColor: Colors.transparent,
              bottom: TabBar(
                tabs: <Widget>[
                  Tab(
                    text: context.l10n.pendingDownloadsTab(
                      downloadingSongs.length,
                    ),
                  ),
                  Tab(text: context.l10n.downloadedTab(downloadedSongs.length)),
                ],
              ),
            ),
            body: TabBarView(
              children: <Widget>[
                _DownloadListView(
                  emptyMessage: context.l10n.noPendingDownloads,
                  children: downloadingSongs
                      .map(
                        (DownloadingSongItem item) => _DownloadingSongListItem(
                          controller: controller,
                          initialItem: item,
                        ),
                      )
                      .toList(growable: false),
                ),
                _DownloadListView(
                  emptyMessage: context.l10n.noDownloadedSongs,
                  children: downloadedSongs
                      .map(
                        (DownloadedSongItem item) => _DownloadListItem(
                          title:
                              '${context.localizedArtistName(item.artist)}-${context.localizedSongTitle(item.displayTitle)}',
                          subtitle: '',
                          sourceLabel: context.localizedDownloadSourceLabel(
                            item.sourceId,
                          ),
                          trailing: IconButton(
                            onPressed: () async {
                              final bool confirmed =
                                  await _confirmDeleteDownloadedSong(
                                    context,
                                    item,
                                  ) ??
                                  false;
                              if (!confirmed || !context.mounted) {
                                return;
                              }
                              await controller.deleteDownloadedSong(
                                sourceId: item.sourceId,
                                sourceSongId: item.sourceSongId,
                              );
                              if (!context.mounted) {
                                return;
                              }
                              CenterOverlayToast.showSuccess(
                                context,
                                message: context.l10n.deleted,
                              );
                            },
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              color: Color(0xFFFF9B9B),
                            ),
                            tooltip: context.l10n.deleteSourceFile,
                          ),
                          footer: item.savedPath,
                        ),
                      )
                      .toList(growable: false),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<bool?> _confirmDeleteDownloadedSong(
    BuildContext context,
    DownloadedSongItem item,
  ) {
    return showDialog<bool>(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          backgroundColor: const Color(0xFF16081F),
          title: Text(
            context.l10n.deleteDownloadedFile,
            style: const TextStyle(color: Colors.white),
          ),
          content: Text(
            context.l10n.deleteDownloadedFileMessage(
              context.localizedSongTitle(item.displayTitle),
              context.localizedDownloadSourceLabel(item.sourceId),
            ),
            style: const TextStyle(color: Color(0xCCFFFFFF), height: 1.5),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(context.l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFFF6E67),
              ),
              child: Text(context.l10n.delete),
            ),
          ],
        );
      },
    );
  }
}

class _DownloadingSongListItem extends StatelessWidget {
  const _DownloadingSongListItem({
    required this.controller,
    required this.initialItem,
  });

  final KtvController controller;
  final DownloadingSongItem initialItem;

  String _buildDownloadTaskFooter(
    BuildContext context,
    DownloadingSongItem item,
  ) {
    final String statusLabel = switch (item.status) {
      DownloadTaskStatus.downloading => context.l10n.downloading,
      DownloadTaskStatus.paused => context.l10n.downloadPaused,
      DownloadTaskStatus.failed => context.l10n.downloadError,
    };
    final String errorSuffix = item.errorMessage?.trim().isNotEmpty ?? false
        ? ' · ${context.localizedDownloadErrorSummary(item.errorMessage)}'
        : '';
    return '$statusLabel · ${context.localizedDownloadPhaseLabel(item.phaseLabel)} · ${item.progressPercent}%$errorSuffix';
  }

  @override
  Widget build(BuildContext context) {
    final DownloadingSongItem item = initialItem;
    final Widget trailing = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (item.canResume)
          IconButton(
            onPressed: () async {
              try {
                await controller.resumeDownload(
                  sourceId: item.sourceId,
                  sourceSongId: item.sourceSongId,
                );
                if (!context.mounted) {
                  return;
                }
                CenterOverlayToast.showSuccess(
                  context,
                  message: context.l10n.downloadComplete,
                );
              } catch (error) {
                if (!context.mounted) {
                  return;
                }
                if (error is CloudDownloadPausedException ||
                    error is CloudDownloadCancelledException) {
                  return;
                }
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      context.localizedDownloadErrorSummary(error.toString()),
                    ),
                  ),
                );
              }
            },
            icon: const Icon(Icons.play_arrow_rounded, color: Colors.white),
            tooltip: context.l10n.resumeDownload,
          ),
        if (item.canPause)
          IconButton(
            onPressed: () {
              controller.pauseDownload(
                sourceId: item.sourceId,
                sourceSongId: item.sourceSongId,
              );
            },
            icon: const Icon(Icons.pause_rounded, color: Colors.white),
            tooltip: context.l10n.pauseDownload,
          ),
        IconButton(
          onPressed: () {
            controller.cancelDownload(
              sourceId: item.sourceId,
              sourceSongId: item.sourceSongId,
            );
          },
          icon: const Icon(Icons.close_rounded, color: Colors.white),
          tooltip: context.l10n.cancelDownload,
        ),
      ],
    );

    return ListenableBuilder(
      listenable: controller.downloadProgressListenable,
      builder: (BuildContext context, _) {
        final DownloadingSongItem liveItem =
            controller.findDownloadTaskForSong(item.toSong()) ?? item;
        return _DownloadListItem(
          title:
              '${context.localizedArtistName(liveItem.artist)}-${context.localizedSongTitle(liveItem.title)}',
          subtitle: '',
          sourceLabel: context.localizedDownloadSourceLabel(liveItem.sourceId),
          trailing: trailing,
          footer: _buildDownloadTaskFooter(context, liveItem),
          progress: liveItem.progress,
        );
      },
    );
  }
}

class _DownloadListView extends StatelessWidget {
  const _DownloadListView({required this.emptyMessage, required this.children});

  final String emptyMessage;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            emptyMessage,
            style: const TextStyle(color: Color(0xCCFFFFFF), height: 1.5),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(24),
      itemCount: children.length,
      separatorBuilder: (BuildContext context, int index) =>
          const SizedBox(height: 14),
      itemBuilder: (BuildContext context, int index) => children[index],
    );
  }
}

class _DownloadListItem extends StatelessWidget {
  const _DownloadListItem({
    required this.title,
    required this.subtitle,
    required this.sourceLabel,
    required this.footer,
    required this.trailing,
    this.progress,
  });

  final String title;
  final String subtitle;
  final String sourceLabel;
  final String footer;
  final Widget trailing;
  final double? progress;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: const Color(0x14FFFFFF),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0x26FFFFFF)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (subtitle.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 6),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      color: Color(0xCCFFFFFF),
                      height: 1.4,
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0x1A4D88FF),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: const Color(0x334D88FF)),
                  ),
                  child: Text(
                    context.l10n.sourceLabel(sourceLabel),
                    style: const TextStyle(
                      color: Color(0xFFD8E5FF),
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  footer,
                  style: const TextStyle(color: Color(0x99FFFFFF), height: 1.4),
                ),
                if (progress != null) ...<Widget>[
                  const SizedBox(height: 12),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: LinearProgressIndicator(
                      value: progress,
                      minHeight: 6,
                      backgroundColor: const Color(0x1AFFFFFF),
                      valueColor: const AlwaysStoppedAnimation<Color>(
                        Color(0xFF4D88FF),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          Padding(padding: const EdgeInsets.only(top: 4), child: trailing),
        ],
      ),
    );
  }
}
