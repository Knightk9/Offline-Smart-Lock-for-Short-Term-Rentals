import 'dart:async';

import 'package:smart_lock_owner/demo_mode.dart';

/// Runs before every test file: tests drive the mock lock and the demo
/// buttons, so they run as a DEMO build. Tests of the default build set
/// `DemoMode.enabled = false` themselves and restore it.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  DemoMode.enabled = true;
  await testMain();
}
