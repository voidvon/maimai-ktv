import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/localization/locale_controller.dart';
import '../../../core/localization/localization_extensions.dart';

String settingsLocaleLabel(BuildContext context, Locale? locale) {
  if (locale == null) {
    return context.l10n.followSystem;
  }
  if (locale == LocaleController.traditionalChinese) {
    return context.l10n.traditionalChinese;
  }
  if (locale == LocaleController.english) {
    return context.l10n.english;
  }
  return context.l10n.simplifiedChinese;
}

class LanguageSettingsPage extends StatelessWidget {
  const LanguageSettingsPage({super.key, required this.controller});

  final LocaleController controller;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0A0014),
      appBar: AppBar(
        title: Text(context.l10n.language),
        backgroundColor: Colors.transparent,
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: AnimatedBuilder(
              animation: controller,
              builder: (BuildContext context, _) {
                return ListView(
                  padding: const EdgeInsets.all(24),
                  children: <Widget>[
                    Text(
                      context.l10n.languagePageDescription,
                      style: const TextStyle(height: 1.5),
                    ),
                    const SizedBox(height: 16),
                    _LanguageOption(
                      label: context.l10n.followSystem,
                      selected: controller.followsSystem,
                      onTap: () => unawaited(controller.setLocale(null)),
                    ),
                    _LanguageOption(
                      label: context.l10n.simplifiedChinese,
                      selected:
                          controller.locale ==
                          LocaleController.simplifiedChinese,
                      onTap: () => unawaited(
                        controller.setLocale(
                          LocaleController.simplifiedChinese,
                        ),
                      ),
                    ),
                    _LanguageOption(
                      label: context.l10n.traditionalChinese,
                      selected:
                          controller.locale ==
                          LocaleController.traditionalChinese,
                      onTap: () => unawaited(
                        controller.setLocale(
                          LocaleController.traditionalChinese,
                        ),
                      ),
                    ),
                    _LanguageOption(
                      label: context.l10n.english,
                      selected: controller.locale == LocaleController.english,
                      onTap: () => unawaited(
                        controller.setLocale(LocaleController.english),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _LanguageOption extends StatelessWidget {
  const _LanguageOption({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      minTileHeight: 56,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      title: Text(label),
      trailing: selected
          ? Icon(
              Icons.check_rounded,
              color: Theme.of(context).colorScheme.primary,
            )
          : const SizedBox(width: 24),
      onTap: onTap,
    );
  }
}
