import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/localization/localization_extensions.dart';
import '../../media_library/data/webdav/webdav_models.dart';
import '../application/webdav_settings_controller.dart';
import 'settings_shared_widgets.dart';

class WebDavSettingsPage extends StatefulWidget {
  const WebDavSettingsPage({super.key, required this.controller});

  final WebDavSettingsController controller;

  @override
  State<WebDavSettingsPage> createState() => _WebDavSettingsPageState();
}

class _WebDavSettingsPageState extends State<WebDavSettingsPage> {
  late final TextEditingController _serverController = TextEditingController(
    text: widget.controller.serverUrl ?? '',
  );
  late final TextEditingController _usernameController = TextEditingController(
    text: widget.controller.username ?? '',
  );
  final TextEditingController _passwordController = TextEditingController();
  late final TextEditingController _rootController = TextEditingController(
    text: widget.controller.rootPath ?? '/',
  );
  bool _obscurePassword = true;

  @override
  void dispose() {
    _serverController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    _rootController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (BuildContext context, _) {
        final bool busy =
            widget.controller.isLoading ||
            widget.controller.isSaving ||
            widget.controller.isTesting ||
            widget.controller.isBrowsing;
        return Scaffold(
          backgroundColor: const Color(0xFF0A0014),
          appBar: AppBar(
            title: const Text('WebDAV'),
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
                      context.l10n.webDavDescription,
                      style: const TextStyle(height: 1.5),
                    ),
                    const SizedBox(height: 18),
                    TextField(
                      controller: _serverController,
                      enabled: !busy,
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      decoration: InputDecoration(
                        labelText: context.l10n.serverAddress,
                        hintText:
                            'https://dav.example.com/remote.php/dav/files/user',
                        prefixIcon: const Icon(Icons.dns_rounded),
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: _usernameController,
                      enabled: !busy,
                      autocorrect: false,
                      decoration: InputDecoration(
                        labelText: context.l10n.username,
                        prefixIcon: const Icon(Icons.person_outline_rounded),
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: _passwordController,
                      enabled: !busy,
                      obscureText: _obscurePassword,
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: InputDecoration(
                        labelText: widget.controller.hasPassword
                            ? context.l10n.passwordKeepHint
                            : context.l10n.password,
                        prefixIcon: const Icon(Icons.lock_outline_rounded),
                        suffixIcon: IconButton(
                          tooltip: _obscurePassword
                              ? context.l10n.showPassword
                              : context.l10n.hidePassword,
                          onPressed: () {
                            setState(() {
                              _obscurePassword = !_obscurePassword;
                            });
                          },
                          icon: Icon(
                            _obscurePassword
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                        ),
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: _rootController,
                      enabled: !busy,
                      readOnly: true,
                      showCursor: false,
                      onTap: _chooseRootDirectory,
                      autocorrect: false,
                      decoration: InputDecoration(
                        labelText: context.l10n.songRootDirectory,
                        hintText: '/KTV',
                        prefixIcon: const Icon(Icons.folder_open_rounded),
                        suffixIcon: IconButton(
                          tooltip: context.l10n.selectDirectory,
                          onPressed: busy ? null : _chooseRootDirectory,
                          icon: const Icon(Icons.drive_file_move_outline),
                        ),
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 18),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: busy ? null : _testConnection,
                            icon: widget.controller.isTesting
                                ? const SizedBox.square(
                                    dimension: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.cable_rounded),
                            label: Text(
                              widget.controller.isTesting
                                  ? context.l10n.testing
                                  : context.l10n.testConnection,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: busy ? null : _saveAndScan,
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFFFF6E67),
                            ),
                            icon: const Icon(Icons.save_rounded),
                            label: Text(
                              widget.controller.isSaving
                                  ? context.l10n.saving
                                  : context.l10n.saveAndScan,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (widget.controller.isConfigured) ...<Widget>[
                      const SizedBox(height: 12),
                      TextButton.icon(
                        onPressed: busy ? null : _clearSettings,
                        icon: const Icon(Icons.delete_outline_rounded),
                        label: Text(context.l10n.clearWebDavConfiguration),
                      ),
                    ],
                    if (widget.controller.successMessage != null) ...<Widget>[
                      const SizedBox(height: 14),
                      SettingsStatusMessage(
                        message: widget.controller.successMessage!,
                        isError: false,
                      ),
                    ],
                    if (widget.controller.errorMessage != null) ...<Widget>[
                      const SizedBox(height: 14),
                      SettingsStatusMessage(
                        message: widget.controller.errorMessage!,
                        isError: true,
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

  Future<void> _testConnection() async {
    await widget.controller.testConnection(
      serverUrl: _serverController.text,
      username: _usernameController.text,
      password: _passwordController.text,
      rootPath: _rootController.text,
    );
  }

  Future<void> _chooseRootDirectory() async {
    if (widget.controller.isLoading ||
        widget.controller.isSaving ||
        widget.controller.isTesting ||
        widget.controller.isBrowsing) {
      return;
    }
    final String? selectedPath = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => _WebDavDirectoryPickerDialog(
        controller: widget.controller,
        serverUrl: _serverController.text,
        username: _usernameController.text,
        password: _passwordController.text,
        initialPath: _rootController.text,
      ),
    );
    if (selectedPath != null && mounted) {
      _rootController.text = selectedPath;
    }
  }

  Future<void> _saveAndScan() async {
    final bool saved = await widget.controller.saveSettings(
      serverUrl: _serverController.text,
      username: _usernameController.text,
      password: _passwordController.text,
      rootPath: _rootController.text,
    );
    if (!saved || !mounted) {
      return;
    }
    Navigator.of(
      context,
    ).pop(const SettingsPageResult(refreshAggregatedSources: true));
  }

  Future<void> _clearSettings() async {
    await widget.controller.clearSettings();
    if (!mounted) {
      return;
    }
    _serverController.clear();
    _usernameController.clear();
    _passwordController.clear();
    _rootController.text = '/';
    Navigator.of(
      context,
    ).pop(const SettingsPageResult(refreshAggregatedSources: true));
  }
}

class _WebDavDirectoryPickerDialog extends StatefulWidget {
  const _WebDavDirectoryPickerDialog({
    required this.controller,
    required this.serverUrl,
    required this.username,
    required this.password,
    required this.initialPath,
  });

  final WebDavSettingsController controller;
  final String serverUrl;
  final String username;
  final String password;
  final String initialPath;

  @override
  State<_WebDavDirectoryPickerDialog> createState() =>
      _WebDavDirectoryPickerDialogState();
}

class _WebDavDirectoryPickerDialogState
    extends State<_WebDavDirectoryPickerDialog> {
  late String _path = _normalizePath(widget.initialPath);
  List<WebDavRemoteFile> _directories = const <WebDavRemoteFile>[];
  Object? _error;
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_loadDirectories(_path));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(context.l10n.selectDirectory),
      content: SizedBox(
        width: 520,
        height: 420,
        child: Column(
          children: <Widget>[
            Row(
              children: <Widget>[
                IconButton(
                  tooltip: context.l10n.back,
                  onPressed: _path == '/' || _isLoading
                      ? null
                      : () => _loadDirectories(_parentPath(_path)),
                  icon: const Icon(Icons.arrow_back),
                ),
                Expanded(
                  child: Text(
                    _path,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                IconButton(
                  tooltip: context.l10n.retry,
                  onPressed: _isLoading ? null : () => _loadDirectories(_path),
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
            const Divider(height: 1),
            const SizedBox(height: 8),
            Expanded(child: _buildDirectoryBody(context)),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _isLoading ? null : () => Navigator.pop(context),
          child: Text(context.l10n.cancel),
        ),
        FilledButton.icon(
          onPressed: _isLoading ? null : () => Navigator.pop(context, _path),
          icon: const Icon(Icons.folder_open),
          label: Text(context.l10n.chooseCurrentDirectory),
        ),
      ],
    );
  }

  Widget _buildDirectoryBody(BuildContext context) {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    final Object? error = _error;
    if (error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(Icons.error_outline, size: 32),
            const SizedBox(height: 10),
            Text(
              error.toString(),
              textAlign: TextAlign.center,
              style: const TextStyle(height: 1.4),
            ),
            const SizedBox(height: 10),
            TextButton.icon(
              onPressed: () => _loadDirectories(_path),
              icon: const Icon(Icons.refresh),
              label: Text(context.l10n.retry),
            ),
          ],
        ),
      );
    }
    if (_directories.isEmpty) {
      return Center(child: Text(context.l10n.noSubdirectories));
    }
    return ListView.separated(
      itemCount: _directories.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (BuildContext context, int index) {
        final WebDavRemoteFile directory = _directories[index];
        return ListTile(
          leading: const Icon(Icons.folder_outlined),
          title: Text(
            directory.serverFilename,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _loadDirectories(directory.path),
        );
      },
    );
  }

  Future<void> _loadDirectories(String path) async {
    final String normalizedPath = _normalizePath(path);
    setState(() {
      _path = normalizedPath;
      _directories = const <WebDavRemoteFile>[];
      _error = null;
      _isLoading = true;
    });
    try {
      final List<WebDavRemoteFile> directories = await widget.controller
          .listDirectories(
            serverUrl: widget.serverUrl,
            username: widget.username,
            password: widget.password,
            path: normalizedPath,
          );
      directories.sort(
        (WebDavRemoteFile left, WebDavRemoteFile right) => left.serverFilename
            .toLowerCase()
            .compareTo(right.serverFilename.toLowerCase()),
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _directories = directories;
        _isLoading = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _error = error;
        _isLoading = false;
      });
    }
  }

  String _parentPath(String path) {
    if (path == '/') {
      return '/';
    }
    final List<String> segments = path
        .split('/')
        .where((String segment) => segment.isNotEmpty)
        .toList(growable: false);
    if (segments.length <= 1) {
      return '/';
    }
    return '/${segments.sublist(0, segments.length - 1).join('/')}';
  }

  String _normalizePath(String value) {
    final List<String> segments = value
        .trim()
        .split('/')
        .where((String segment) => segment.isNotEmpty)
        .toList(growable: false);
    return segments.isEmpty ? '/' : '/${segments.join('/')}';
  }
}
