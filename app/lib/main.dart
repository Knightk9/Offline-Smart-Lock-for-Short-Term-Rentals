import 'package:material_ui/material_ui.dart';

import 'app_setup.dart';
import 'crypto/offline_pin.dart';
import 'guests/guest_book.dart';
import 'screens/log_screen.dart';
import 'screens/pin_screen.dart';
import 'security/secret_store.dart';
import 'transport/lock_transport.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final setup = await loadAppSetup(
    secrets: PlatformSecretStore(),
    guestFile: FileGuestStorage(),
    mockLatency: const Duration(milliseconds: 500),
  );
  runApp(
    OwnerApp(
      transport: setup.transport,
      pinEngine: setup.pinEngine,
      deviceId: setup.deviceId,
      guestBook: setup.guestBook,
      simulation: setup.simulation,
    ),
  );
}

class OwnerApp extends StatelessWidget {
  const OwnerApp({
    super.key,
    required this.transport,
    required this.pinEngine,
    required this.deviceId,
    required this.guestBook,
    this.simulation = true,
    this.clock = DateTime.now,
  });

  /// Demo seed + mock lock (no paired lock yet).
  final bool simulation;
  final LockTransport transport;
  final OfflinePinEngine pinEngine;
  final int deviceId;
  final GuestBook guestBook;
  final DateTime Function() clock;

  static const _seedColor = Color(0xFF00796B);

  static ThemeData _buildTheme(Brightness brightness) {
    final colors = ColorScheme.fromSeed(
      seedColor: _seedColor,
      brightness: brightness,
    );
    final radius = BorderRadius.circular(16);
    final shape = RoundedRectangleBorder(borderRadius: radius);
    return ThemeData(
      useMaterial3: true,
      colorScheme: colors,
      appBarTheme: AppBarTheme(
        backgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        margin: EdgeInsets.zero,
        color: colors.surfaceContainerLow,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: colors.outlineVariant),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colors.surfaceContainerLowest,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        border: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: colors.outlineVariant),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: colors.outlineVariant),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: colors.primary, width: 2),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 48),
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
          shape: shape,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 48),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          shape: shape,
        ),
      ),
      chipTheme: ChipThemeData(
        shape: shape,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 0),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: shape,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Smart Lock',
      locale: const Locale('vi'),
      supportedLocales: const [Locale('vi')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: _buildTheme(Brightness.light),
      darkTheme: _buildTheme(Brightness.dark),
      themeMode: ThemeMode.system,
      home: _Home(
        transport: transport,
        clock: clock,
        guestBook: guestBook,
        simulation: simulation,
        pin: PinScreen(
          engine: pinEngine,
          deviceId: deviceId,
          guestBook: guestBook,
          clock: clock,
        ),
      ),
    );
  }
}

class _Home extends StatefulWidget {
  const _Home({
    required this.transport,
    required this.clock,
    required this.guestBook,
    required this.simulation,
    required this.pin,
  });
  final bool simulation;
  final LockTransport transport;
  final DateTime Function() clock;
  final GuestBook guestBook;
  final PinScreen pin;

  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        leading: Icon(Icons.lock_outline_rounded, color: colors.primary),
        titleSpacing: 0,
        title: const Text(
          'Smart Lock',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        actions: [
          Container(
            margin: const EdgeInsets.only(right: 16),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            decoration: BoxDecoration(
              color: colors.secondaryContainer,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Text(
              widget.simulation ? 'Mô phỏng' : 'Đã ghép đôi',
              style: theme.textTheme.labelMedium?.copyWith(
                color: colors.onSecondaryContainer,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: IndexedStack(
              index: _tab,
              children: [
                widget.pin,
                LogScreen(
                  transport: widget.transport,
                  guestBook: widget.guestBook,
                  clock: widget.clock,
                ),
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (value) => setState(() => _tab = value),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.dialpad_rounded),
            label: 'Tạo PIN',
          ),
          NavigationDestination(
            icon: Icon(Icons.history_rounded),
            label: 'Nhật ký',
          ),
        ],
      ),
    );
  }
}
