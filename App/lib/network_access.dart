import 'package:flutter/widgets.dart';

/// App-managed online content. External browser links use their own launcher.
class AppNetworkAccess extends InheritedWidget {
  const AppNetworkAccess({
    super.key,
    required this.allowed,
    required this.onChanged,
    required this.saveFailed,
    required super.child,
  });

  final bool allowed;
  final ValueChanged<bool>? onChanged;
  final bool saveFailed;

  static AppNetworkAccess of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppNetworkAccess>()!;

  @override
  bool updateShouldNotify(AppNetworkAccess oldWidget) =>
      allowed != oldWidget.allowed ||
      onChanged != oldWidget.onChanged ||
      saveFailed != oldWidget.saveFailed;
}
