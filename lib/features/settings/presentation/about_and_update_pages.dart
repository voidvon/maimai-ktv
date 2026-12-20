import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/localization/localization_extensions.dart';
import '../../update/application/update_controller.dart';
import '../../update/domain/update_check_result.dart';
import 'settings_shared_widgets.dart';

class AboutPage extends StatelessWidget {
  const AboutPage({super.key, required this.updateController});

  static const String _opensourceUrl = 'https://github.com/voidvon/maimai-ktv';

  final UpdateController updateController;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0A0014),
      appBar: AppBar(
        title: Text(context.l10n.aboutUs),
        backgroundColor: Colors.transparent,
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.all(24),
              children: <Widget>[
                AnimatedBuilder(
                  animation: updateController,
                  builder: (BuildContext context, _) {
                    return SettingsInfoCard(
                      title: context.l10n.versionInformation,
                      content: _buildAboutVersionText(
                        context,
                        updateController,
                      ),
                    );
                  },
                ),
                const SizedBox(height: 14),
                SettingsInfoCard(
                  title: context.l10n.appIntroduction,
                  content: context.l10n.appDescription,
                ),
                const SizedBox(height: 14),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: const Color(0x14FFFFFF),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: const Color(0x26FFFFFF)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        context.l10n.sourceCodeAddress,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      const SelectableText(
                        _opensourceUrl,
                        style: TextStyle(color: Color(0xFFD8E5FF), height: 1.5),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () async {
                                await updateController.openReleasePage();
                                if (!context.mounted) {
                                  return;
                                }
                                final String? errorMessage =
                                    updateController.actionErrorMessage;
                                if (errorMessage == null) {
                                  return;
                                }
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      context.localizedUpdateActionError(
                                        errorMessage,
                                      ),
                                    ),
                                  ),
                                );
                              },
                              icon: const Icon(Icons.open_in_browser_rounded),
                              label: Text(context.l10n.viewReleasePage),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.white,
                                side: const BorderSide(
                                  color: Color(0x33FFFFFF),
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 12,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () async {
                                await Clipboard.setData(
                                  const ClipboardData(text: _opensourceUrl),
                                );
                                if (!context.mounted) {
                                  return;
                                }
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      context.l10n.sourceCodeCopied,
                                    ),
                                  ),
                                );
                              },
                              icon: const Icon(Icons.copy_rounded),
                              label: Text(context.l10n.copyAddress),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.white,
                                side: const BorderSide(
                                  color: Color(0x33FFFFFF),
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 12,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _buildAboutVersionText(
    BuildContext context,
    UpdateController controller,
  ) {
    final String currentVersion =
        controller.currentVersion?.fullValue ?? context.l10n.reading;
    final UpdateCheckResult? result = controller.lastResult;
    final String latestVersion =
        result?.updateInfo?.version.fullValue ?? context.l10n.notChecked;
    final String lastCheckedAt = controller.lastCheckedAt == null
        ? context.l10n.notChecked
        : formatSettingsDateTime(controller.lastCheckedAt!);
    return context.l10n.versionSummary(
      currentVersion,
      latestVersion,
      lastCheckedAt,
    );
  }
}

class UpdatePage extends StatelessWidget {
  const UpdatePage({super.key, required this.controller});

  final UpdateController controller;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (BuildContext context, _) {
        final UpdateCheckResult? result = controller.lastResult;
        final String currentVersion =
            controller.currentVersion?.fullValue ?? context.l10n.reading;
        final String latestVersion =
            result?.updateInfo?.version.fullValue ?? context.l10n.notChecked;
        final String publishedAt = result?.updateInfo?.publishedAt == null
            ? context.l10n.unknown
            : formatSettingsDateTime(result!.updateInfo!.publishedAt!);
        final List<String> notes =
            result?.updateInfo?.notes ?? const <String>[];
        return Scaffold(
          backgroundColor: const Color(0xFF0A0014),
          appBar: AppBar(
            title: Text(context.l10n.checkForUpdates),
            backgroundColor: Colors.transparent,
          ),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: ListView(
                  padding: const EdgeInsets.all(24),
                  children: <Widget>[
                    SettingsInfoCard(
                      title: context.l10n.currentStatus,
                      content: _buildUpdateSummary(
                        context: context,
                        controller: controller,
                        currentVersion: currentVersion,
                        latestVersion: latestVersion,
                        publishedAt: publishedAt,
                      ),
                    ),
                    const SizedBox(height: 14),
                    SettingsInfoCard(
                      title: context.l10n.releaseNotes,
                      content: notes.isEmpty
                          ? context.l10n.noReleaseNotes
                          : notes.join('\n'),
                    ),
                    if (controller.actionErrorMessage != null) ...<Widget>[
                      const SizedBox(height: 14),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFF1F1),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Text(
                          context.localizedUpdateActionError(
                            controller.actionErrorMessage!,
                          ),
                          style: const TextStyle(
                            color: Color(0xFF9C2F2F),
                            height: 1.5,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 18),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: controller.isBusy
                                ? null
                                : () async {
                                    await controller.checkForUpdates();
                                  },
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFFFF6E67),
                            ),
                            icon: const Icon(Icons.refresh_rounded),
                            label: Text(
                              controller.isChecking
                                  ? context.l10n.checking
                                  : context.l10n.checkForUpdates,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: controller.isBusy
                                ? null
                                : () async {
                                    if (result?.isUpdateAvailable ?? false) {
                                      await controller.openUpdate();
                                    } else {
                                      await controller.openReleasePage();
                                    }
                                  },
                            icon: Icon(
                              result?.isUpdateAvailable ?? false
                                  ? Icons.system_update_alt_rounded
                                  : Icons.open_in_browser_rounded,
                            ),
                            label: Text(
                              context.localizedUpdateActionLabel(controller),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  String _buildUpdateSummary({
    required BuildContext context,
    required UpdateController controller,
    required String currentVersion,
    required String latestVersion,
    required String publishedAt,
  }) {
    final UpdateCheckResult? result = controller.lastResult;
    final String statusLabel = switch (result?.state ?? UpdateCheckState.idle) {
      UpdateCheckState.idle => context.l10n.updateStatusIdle,
      UpdateCheckState.unavailable => context.l10n.updateStatusUnavailable,
      UpdateCheckState.upToDate => context.l10n.updateStatusCurrent,
      UpdateCheckState.updateAvailable => context.l10n.updateStatusAvailable,
      UpdateCheckState.failed => context.l10n.updateStatusFailed,
    };
    final String message = context.localizedUpdateDetails(result);
    final String lastCheckedAt = controller.lastCheckedAt == null
        ? context.l10n.notChecked
        : formatSettingsDateTime(controller.lastCheckedAt!);
    return context.l10n.updateSummary(
      statusLabel,
      currentVersion,
      latestVersion,
      publishedAt,
      lastCheckedAt,
      message,
    );
  }
}
