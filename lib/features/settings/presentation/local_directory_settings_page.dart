import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../core/localization/localization_extensions.dart';
import '../application/settings_controller.dart';
import 'settings_shared_widgets.dart';

class LocalDirectorySettingsPage extends StatefulWidget {
  const LocalDirectorySettingsPage({super.key, required this.controller});

  final SettingsController controller;

  @override
  State<LocalDirectorySettingsPage> createState() =>
      _LocalDirectorySettingsPageState();
}

class _LocalDirectorySettingsPageState extends State<LocalDirectorySettingsPage>
    with WidgetsBindingObserver {
  Timer? _selectionRecoveryTimer;
  AppLifecycleState _appLifecycleState = AppLifecycleState.resumed;

  SettingsController get controller => widget.controller;

  bool get _usesImportedLocalLibrary =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    _selectionRecoveryTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final AppLifecycleState previousState = _appLifecycleState;
    _appLifecycleState = state;
    if (state != AppLifecycleState.resumed ||
        !_isBackgroundLifecycle(previousState) ||
        !_usesImportedLocalLibrary) {
      return;
    }
    _selectionRecoveryTimer?.cancel();
    _selectionRecoveryTimer = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) {
        return;
      }
      controller.recoverStuckDirectorySelection();
    });
  }

  bool _isBackgroundLifecycle(AppLifecycleState state) {
    return state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached;
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (BuildContext context, _) {
        final String pageTitle = _usesImportedLocalLibrary
            ? context.l10n.localFiles
            : context.l10n.localDirectory;
        final String introText = _usesImportedLocalLibrary
            ? context.l10n.iosLocalFilesDescription
            : context.l10n.localDirectoryDescription;
        final String currentPathTitle = _usesImportedLocalLibrary
            ? context.l10n.appLibraryDirectory
            : context.l10n.currentDirectory;
        final String emptyPathText = _usesImportedLocalLibrary
            ? context.l10n.noImportedVideos
            : context.l10n.noConfiguredDirectory;
        final IconData actionIcon = _usesImportedLocalLibrary
            ? Icons.file_upload_rounded
            : Icons.folder_open_rounded;
        final String actionLabel = controller.isImportingDirectory
            ? context.l10n.importing
            : controller.isSelectingDirectory
            ? context.l10n.selecting
            : (_usesImportedLocalLibrary
                  ? context.l10n.importFiles
                  : context.l10n.selectDirectory);
        return Scaffold(
          backgroundColor: const Color(0xFF0A0014),
          appBar: AppBar(
            title: Text(pageTitle),
            backgroundColor: Colors.transparent,
          ),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: ListView(
                  padding: const EdgeInsets.all(24),
                  children: <Widget>[
                    Text(introText, style: const TextStyle(height: 1.5)),
                    const SizedBox(height: 18),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF7F2FF),
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            currentPathTitle,
                            style: const TextStyle(
                              color: Color(0xFF1D1230),
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 8),
                          SelectableText(
                            controller.currentDirectoryPath ?? emptyPathText,
                            style: const TextStyle(
                              color: Color(0xFF6B5D7C),
                              height: 1.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: controller.isPickingDirectory
                          ? null
                          : () async {
                              final String? directory = await controller
                                  .pickDirectory();
                              if (!context.mounted || directory == null) {
                                return;
                              }
                              Navigator.of(context).pop(
                                SettingsPageResult(localDirectory: directory),
                              );
                            },
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFFFF6E67),
                      ),
                      icon: Icon(actionIcon),
                      label: Text(actionLabel),
                    ),
                    if (controller.errorMessage != null) ...<Widget>[
                      const SizedBox(height: 16),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFF1F1),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Text(
                          controller.errorMessage!,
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
}
