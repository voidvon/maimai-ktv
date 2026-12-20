import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../core/localization/localization_extensions.dart';
import '../../../core/presentation/center_overlay_toast.dart';
import '../../media_library/data/baidu_pan/baidu_pan_models.dart';
import '../application/baidu_pan_settings_controller.dart';
import '../data/qr_image_save_data_source.dart';
import 'settings_shared_widgets.dart';

class BaiduPanSettingsPage extends StatefulWidget {
  const BaiduPanSettingsPage({super.key, required this.controller});

  final BaiduPanSettingsController controller;

  @override
  State<BaiduPanSettingsPage> createState() => _BaiduPanSettingsPageState();
}

class _BaiduPanSettingsPageState extends State<BaiduPanSettingsPage> {
  late final TextEditingController _rootPathController = TextEditingController(
    text: widget.controller.rootPath ?? '',
  );
  final QrImageSaveDataSource _qrImageSaveDataSource =
      const QrImageSaveDataSource();
  bool _isSavingQrImage = false;

  @override
  void initState() {
    super.initState();
    if (!widget.controller.isAuthorized && widget.controller.supportsQrLogin) {
      Future<void>.microtask(() {
        return widget.controller.ensureDeviceLoginSession();
      });
    }
  }

  @override
  void dispose() {
    _rootPathController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (BuildContext context, _) {
        final bool supportsQrLogin = widget.controller.supportsQrLogin;
        final bool canSaveQrImage = _qrImageSaveDataSource.isSupported;
        final bool canRefreshRemoteFolder =
            widget.controller.canRefreshRemoteFolder;
        final String? rootPath = widget.controller.rootPath;
        return Scaffold(
          backgroundColor: const Color(0xFF0A0014),
          appBar: AppBar(
            title: Text(context.l10n.baiduNetdisk),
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
                      context.l10n.baiduDescription,
                      style: const TextStyle(height: 1.5),
                    ),
                    const SizedBox(height: 18),
                    SettingsInfoCard(
                      title: context.l10n.currentStatus,
                      content: widget.controller.isLoading
                          ? context.l10n.loading
                          : canRefreshRemoteFolder
                          ? context.l10n.configuredSongRoot(rootPath!)
                          : (rootPath?.trim().isNotEmpty ?? false)
                          ? context.l10n.savedRootNotSignedIn(rootPath!)
                          : context.l10n.baiduNotConfigured,
                    ),
                    const SizedBox(height: 16),
                    SettingsInfoCard(
                      title: context.l10n.appAuthorizationConfiguration,
                      content:
                          'AppID: ${widget.controller.appId}\n'
                          'Redirect URI: ${widget.controller.redirectUri}\n'
                          'Scope: ${widget.controller.scope}\n'
                          '${widget.controller.isAppConfigured ? context.l10n.authorizationEmbedded : context.l10n.authorizationMissing}',
                    ),
                    const SizedBox(height: 16),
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
                            widget.controller.isAuthorized
                                ? context.l10n.loginComplete
                                : context.l10n.scanToLogin,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            widget.controller.isAuthorized
                                ? context.l10n.baiduAuthorizedDescription
                                : context.l10n.baiduQrDescription,
                            style: const TextStyle(
                              color: Color(0xCCFFFFFF),
                              height: 1.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    SettingsInfoCard(
                      title: context.l10n.loginStatus,
                      content: widget.controller.isAuthorized
                          ? context.l10n.signedInDetails(
                              widget.controller.accountDisplayName ??
                                  context.l10n.unknownAccount,
                              widget.controller.quotaSummary ??
                                  context.l10n.unknown,
                              widget.controller.tokenExpiresAt.toString(),
                            )
                          : context.l10n.notSignedIn,
                    ),
                    const SizedBox(height: 16),
                    if (!widget.controller.isAuthorized &&
                        supportsQrLogin) ...<Widget>[
                      _BaiduPanQrCard(controller: widget.controller),
                      if (canSaveQrImage &&
                          widget.controller.deviceCodeSession !=
                              null) ...<Widget>[
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          onPressed: _isSavingQrImage
                              ? null
                              : () async {
                                  await _saveCurrentQrCode();
                                },
                          icon: Icon(
                            _isSavingQrImage
                                ? Icons.downloading_rounded
                                : Icons.download_rounded,
                          ),
                          label: Text(
                            _isSavingQrImage
                                ? context.l10n.saving
                                : context.l10n.saveQrToPhone,
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed:
                            widget.controller.isPreparingDeviceLogin ||
                                widget.controller.isLoading
                            ? null
                            : () async {
                                await widget.controller
                                    .ensureDeviceLoginSession(
                                      forceRefresh: true,
                                    );
                              },
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF4D88FF),
                        ),
                        icon: const Icon(Icons.refresh_rounded),
                        label: Text(
                          widget.controller.isPreparingDeviceLogin
                              ? context.l10n.generating
                              : context.l10n.refreshQrCode,
                        ),
                      ),
                    ] else if (widget.controller.isAuthorized) ...<Widget>[
                      OutlinedButton.icon(
                        onPressed: widget.controller.isLoggingIn
                            ? null
                            : () async {
                                await widget.controller.logout();
                                if (!context.mounted) {
                                  return;
                                }
                                CenterOverlayToast.showSuccess(
                                  context,
                                  message: context.l10n.signedOut,
                                );
                              },
                        icon: const Icon(Icons.logout_rounded),
                        label: Text(context.l10n.signOut),
                      ),
                    ],
                    const SizedBox(height: 16),
                    SettingsTextField(
                      controller: _rootPathController,
                      label: context.l10n.songRootDirectory,
                      hintText: context.l10n.rootPathExample,
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: widget.controller.isSaving
                                ? null
                                : () async {
                                    final bool saved = await widget.controller
                                        .saveSettings(
                                          rootPath: _rootPathController.text,
                                        );
                                    if (!context.mounted || !saved) {
                                      return;
                                    }
                                    if (widget
                                        .controller
                                        .canRefreshRemoteFolder) {
                                      Navigator.of(context).pop(
                                        const SettingsPageResult(
                                          refreshAggregatedSources: true,
                                        ),
                                      );
                                      return;
                                    }
                                    CenterOverlayToast.showSuccess(
                                      context,
                                      message: context.l10n.directorySaved,
                                    );
                                  },
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFFFF6E67),
                            ),
                            icon: const Icon(Icons.save_rounded),
                            label: Text(
                              widget.controller.isSaving
                                  ? context.l10n.saving
                                  : widget.controller.canRefreshRemoteFolder
                                  ? context.l10n.saveAndScanFolder
                                  : context.l10n.saveDirectory,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        OutlinedButton.icon(
                          onPressed: widget.controller.isSaving
                              ? null
                              : () async {
                                  await widget.controller.clearSettings();
                                  if (!context.mounted) {
                                    return;
                                  }
                                  _rootPathController.clear();
                                  Navigator.of(context).pop(
                                    const SettingsPageResult(
                                      refreshAggregatedSources: true,
                                    ),
                                  );
                                },
                          icon: const Icon(Icons.delete_outline_rounded),
                          label: Text(context.l10n.clear),
                        ),
                      ],
                    ),
                    if (widget.controller.errorMessage != null) ...<Widget>[
                      const SizedBox(height: 16),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFF1F1),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Text(
                          widget.controller.errorMessage!,
                          style: const TextStyle(
                            color: Color(0xFF9C2F2F),
                            height: 1.5,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _saveCurrentQrCode() async {
    if (_isSavingQrImage) {
      return;
    }
    setState(() {
      _isSavingQrImage = true;
    });
    try {
      final String fileName =
          'baidu_pan_qr_${DateTime.now().millisecondsSinceEpoch}.png';
      final BaiduPanDeviceCodeSession? session =
          widget.controller.deviceCodeSession;
      if (session == null) {
        throw StateError(context.l10n.qrSessionMissing);
      }
      final Uint8List bytes = await _readCurrentQrCodeBytes(session.qrcodeUrl);
      await _qrImageSaveDataSource.saveQrImageBytes(
        bytes: bytes,
        fileName: fileName,
      );
      if (!mounted) {
        return;
      }
      CenterOverlayToast.showSuccess(context, message: context.l10n.saved);
    } catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.l10n.saveQrFailed(error))));
    } finally {
      if (mounted) {
        setState(() {
          _isSavingQrImage = false;
        });
      }
    }
  }

  Future<Uint8List> _readCurrentQrCodeBytes(String imageUrl) async {
    final String exportFailedMessage = context.l10n.qrExportFailed;
    final ImageConfiguration configuration = createLocalImageConfiguration(
      context,
    );
    final ImageStream stream = NetworkImage(imageUrl).resolve(configuration);
    final ui.Image image = await _waitForImage(stream);
    final ByteData? byteData = await image.toByteData(
      format: ui.ImageByteFormat.png,
    );
    if (byteData == null) {
      throw StateError(exportFailedMessage);
    }
    return byteData.buffer.asUint8List();
  }

  Future<ui.Image> _waitForImage(ImageStream stream) {
    final Completer<ui.Image> completer = Completer<ui.Image>();
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (ImageInfo info, bool synchronousCall) {
        stream.removeListener(listener);
        completer.complete(info.image);
      },
      onError: (Object error, StackTrace? stackTrace) {
        stream.removeListener(listener);
        completer.completeError(error, stackTrace);
      },
    );
    stream.addListener(listener);
    return completer.future;
  }
}

class _BaiduPanQrCard extends StatelessWidget {
  const _BaiduPanQrCard({required this.controller});

  final BaiduPanSettingsController controller;

  @override
  Widget build(BuildContext context) {
    final BaiduPanDeviceCodeSession? session = controller.deviceCodeSession;
    return Container(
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
            context.l10n.loginQrCode,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 12),
          if (controller.isPreparingDeviceLogin || session == null)
            const SizedBox(
              height: 280,
              child: Center(child: CircularProgressIndicator()),
            )
          else ...<Widget>[
            Center(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: Container(
                  color: Colors.white,
                  padding: const EdgeInsets.all(16),
                  child: Image.network(
                    session.qrcodeUrl,
                    width: 240,
                    height: 240,
                    fit: BoxFit.contain,
                    errorBuilder:
                        (
                          BuildContext context,
                          Object error,
                          StackTrace? stackTrace,
                        ) {
                          return SizedBox(
                            width: 240,
                            height: 240,
                            child: Center(
                              child: Text(
                                context.l10n.qrCodeLoadFailed,
                                style: const TextStyle(color: Colors.black54),
                              ),
                            ),
                          );
                        },
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            SelectableText(
              context.l10n.qrCodeDetails(
                session.userCode,
                session.verificationUrl,
              ),
              style: const TextStyle(color: Color(0xCCFFFFFF), height: 1.5),
            ),
          ],
        ],
      ),
    );
  }
}
