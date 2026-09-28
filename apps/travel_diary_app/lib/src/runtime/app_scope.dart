import 'package:flutter/widgets.dart';

import 'app_runtime.dart';

class AppScope extends InheritedNotifier<AppRuntime> {
  const AppScope({
    required AppRuntime runtime,
    required super.child,
    super.key,
  }) : super(notifier: runtime);

  static AppRuntime of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'AppScope is missing above this context');
    return scope!.notifier!;
  }

  static AppRuntime? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppScope>()?.notifier;
}
