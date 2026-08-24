import 'package:flutter/widgets.dart';

import '../../../core/localization/localization_extensions.dart';
import '../application/cast_controller.dart';

class CastScope extends InheritedNotifier<CastController> {
  const CastScope({
    super.key,
    required CastController controller,
    required this.onCastPressed,
    required super.child,
  }) : super(notifier: controller);

  final VoidCallback onCastPressed;

  CastController get controller => notifier!;

  static CastScope? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<CastScope>();
  }

  String actionLabel(BuildContext context) {
    final state = controller.state;
    if (state.isPreparing) {
      return context.l10n.castPreparing(state.preparationProgress);
    }
    if (state.isConnected) {
      return context.l10n.castConnected(
        state.deviceName ?? context.l10n.castDevice,
      );
    }
    return context.l10n.cast;
  }
}
