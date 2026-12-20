import 'package:flutter/material.dart';

import '../../../core/localization/locale_controller.dart';
import '../../../core/localization/localization_extensions.dart';
import '../../ktv/application/ktv_controller.dart';
import '../../update/application/update_controller.dart';
import '../application/baidu_pan_settings_controller.dart';
import '../application/settings_controller.dart';
import '../application/smb_settings_controller.dart';
import '../application/webdav_settings_controller.dart';
import 'about_and_update_pages.dart';
import 'baidu_pan_settings_page.dart';
import 'download_manager_page.dart';
import 'language_settings_page.dart';
import 'local_directory_settings_page.dart';
import 'settings_shared_widgets.dart';
import 'smb_settings_page.dart';
import 'webdav_settings_page.dart';

export 'settings_shared_widgets.dart' show SettingsPageResult;

class SettingsPage extends StatelessWidget {
  const SettingsPage({
    super.key,
    required this.controller,
    required this.baiduPanController,
    required this.webDavController,
    required this.smbController,
    required this.ktvController,
    required this.updateController,
    required this.localeController,
  });

  final SettingsController controller;
  final BaiduPanSettingsController baiduPanController;
  final WebDavSettingsController webDavController;
  final SmbSettingsController smbController;
  final KtvController ktvController;
  final UpdateController updateController;
  final LocaleController localeController;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0A0014),
      appBar: AppBar(
        title: Text(context.l10n.settings),
        backgroundColor: Colors.transparent,
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.all(24),
              children: <Widget>[
                Text(
                  context.l10n.settingsDescription,
                  style: const TextStyle(height: 1.5),
                ),
                const SizedBox(height: 18),
                Text(
                  context.l10n.interfaceSection,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 12),
                AnimatedBuilder(
                  animation: localeController,
                  builder: (BuildContext context, _) {
                    return SettingsEntryCard(
                      title: context.l10n.language,
                      subtitle: settingsLocaleLabel(
                        context,
                        localeController.locale,
                      ),
                      icon: Icons.language_rounded,
                      onTap: () async {
                        await Navigator.of(context).push<void>(
                          MaterialPageRoute<void>(
                            builder: (BuildContext context) =>
                                LanguageSettingsPage(
                                  controller: localeController,
                                ),
                          ),
                        );
                      },
                    );
                  },
                ),
                const SizedBox(height: 24),
                Text(
                  context.l10n.dataSources,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 12),
                AnimatedBuilder(
                  animation: Listenable.merge(<Listenable>[
                    controller,
                    baiduPanController,
                    webDavController,
                    smbController,
                    ktvController,
                    updateController,
                  ]),
                  builder: (BuildContext context, _) {
                    final bool baiduPanReady =
                        baiduPanController.canRefreshRemoteFolder;
                    final bool webDavReady = webDavController.isConfigured;
                    final bool smbReady = smbController.isConfigured;
                    final String? baiduPanRootPath =
                        baiduPanController.rootPath;
                    final int downloadingCount =
                        ktvController.downloadingSongs.length;
                    final int downloadedCount =
                        ktvController.downloadedSongs.length;
                    final UpdateController updateController =
                        this.updateController;
                    return Column(
                      children: <Widget>[
                        SettingsEntryCard(
                          title: context.l10n.downloadManager,
                          subtitle: downloadingCount > 0
                              ? context.l10n.downloadSummary(
                                  downloadingCount,
                                  downloadedCount,
                                )
                              : downloadedCount > 0
                              ? context.l10n.downloadedSongsCount(
                                  downloadedCount,
                                )
                              : context.l10n.downloadManagerSubtitle,
                          icon: Icons.download_rounded,
                          onTap: () async {
                            await Navigator.of(context).push<void>(
                              MaterialPageRoute<void>(
                                builder: (BuildContext context) {
                                  return DownloadManagerPage(
                                    controller: ktvController,
                                  );
                                },
                              ),
                            );
                          },
                        ),
                        const SizedBox(height: 14),
                        SettingsEntryCard(
                          title: 'WebDAV',
                          subtitle: webDavController.isLoading
                              ? context.l10n.loading
                              : webDavReady
                              ? context.l10n.configuredPath(
                                  webDavController.rootPath!,
                                )
                              : context.l10n.notConfigured,
                          icon: Icons.cloud_sync_rounded,
                          onTap: () async {
                            final SettingsPageResult? result =
                                await Navigator.of(
                                  context,
                                ).push<SettingsPageResult>(
                                  MaterialPageRoute<SettingsPageResult>(
                                    builder: (BuildContext context) {
                                      return WebDavSettingsPage(
                                        controller: webDavController,
                                      );
                                    },
                                  ),
                                );
                            if (!context.mounted || result == null) {
                              return;
                            }
                            Navigator.of(context).pop(result);
                          },
                        ),
                        const SizedBox(height: 14),
                        SettingsEntryCard(
                          title: 'SMB',
                          subtitle: smbController.isLoading
                              ? context.l10n.loading
                              : smbReady
                              ? context.l10n.configuredPath(
                                  '${smbController.share}${smbController.rootPath}',
                                )
                              : context.l10n.notConfigured,
                          icon: Icons.storage_rounded,
                          onTap: () async {
                            final SettingsPageResult? result =
                                await Navigator.of(
                                  context,
                                ).push<SettingsPageResult>(
                                  MaterialPageRoute<SettingsPageResult>(
                                    builder: (BuildContext context) {
                                      return SmbSettingsPage(
                                        controller: smbController,
                                      );
                                    },
                                  ),
                                );
                            if (!context.mounted || result == null) {
                              return;
                            }
                            Navigator.of(context).pop(result);
                          },
                        ),
                        const SizedBox(height: 14),
                        SettingsEntryCard(
                          title: context.l10n.localDirectory,
                          subtitle: controller.currentDirectoryPath == null
                              ? context.l10n.notConfigured
                              : context.l10n.configured,
                          icon: Icons.folder_open_rounded,
                          onTap: () async {
                            final SettingsPageResult? result =
                                await Navigator.of(
                                  context,
                                ).push<SettingsPageResult>(
                                  MaterialPageRoute<SettingsPageResult>(
                                    builder: (BuildContext context) {
                                      return LocalDirectorySettingsPage(
                                        controller: controller,
                                      );
                                    },
                                  ),
                                );
                            if (!context.mounted || result == null) {
                              return;
                            }
                            Navigator.of(context).pop(result);
                          },
                        ),
                        const SizedBox(height: 14),
                        SettingsEntryCard(
                          title: context.l10n.baiduNetdisk,
                          subtitle: baiduPanController.isLoading
                              ? context.l10n.loading
                              : baiduPanReady
                              ? context.l10n.configuredPath(baiduPanRootPath!)
                              : (baiduPanRootPath?.trim().isNotEmpty ?? false)
                              ? context.l10n.notSignedIn
                              : context.l10n.notConfigured,
                          icon: Icons.cloud_rounded,
                          onTap: () async {
                            final SettingsPageResult? result =
                                await Navigator.of(
                                  context,
                                ).push<SettingsPageResult>(
                                  MaterialPageRoute<SettingsPageResult>(
                                    builder: (BuildContext context) {
                                      return BaiduPanSettingsPage(
                                        controller: baiduPanController,
                                      );
                                    },
                                  ),
                                );
                            if (!context.mounted || result == null) {
                              return;
                            }
                            Navigator.of(context).pop(result);
                          },
                        ),
                        const SizedBox(height: 24),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            context.l10n.other,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        SettingsEntryCard(
                          title: context.l10n.checkForUpdates,
                          subtitle: context.localizedUpdateSummary(
                            updateController,
                          ),
                          icon: Icons.system_update_rounded,
                          onTap: () async {
                            await Navigator.of(context).push<void>(
                              MaterialPageRoute<void>(
                                builder: (BuildContext context) {
                                  return UpdatePage(
                                    controller: updateController,
                                  );
                                },
                              ),
                            );
                          },
                        ),
                        const SizedBox(height: 14),
                        SettingsEntryCard(
                          title: context.l10n.aboutUs,
                          subtitle: context.l10n.aboutUsSubtitle,
                          icon: Icons.info_outline_rounded,
                          onTap: () async {
                            await Navigator.of(context).push<void>(
                              MaterialPageRoute<void>(
                                builder: (BuildContext context) {
                                  return AboutPage(
                                    updateController: updateController,
                                  );
                                },
                              ),
                            );
                          },
                        ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
