/// Build flag for the demo: `flutter run --dart-define=DEMO=true`.
///
/// With the flag the app may use the mock lock (simulation before pairing,
/// "pair" with a mock lock) and shows the demo buttons in Nhật ký. Without
/// it (the default) the mock lock is never chosen and no demo button shows.
abstract final class DemoMode {
  /// Value baked in at build time.
  static const fromEnvironment = bool.fromEnvironment('DEMO');

  /// Read everywhere at run time. Only tests change it (see
  /// `test/flutter_test_config.dart`); the app never does.
  static bool enabled = fromEnvironment;
}
