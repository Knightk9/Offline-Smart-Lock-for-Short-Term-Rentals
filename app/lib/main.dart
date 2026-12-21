import 'package:material_ui/material_ui.dart';

import 'app_setup.dart';
import 'crypto/ble_frame.dart';
import 'crypto/offline_pin.dart';
import 'demo_mode.dart';
import 'guests/guest_book.dart';
import 'lock/lock_client.dart';
import 'pairing/pairing_service.dart';
import 'screens/log_screen.dart';
import 'screens/pairing_screen.dart';
import 'screens/pin_screen.dart';
import 'security/credential_store.dart';
import 'security/secret_store.dart';
import 'transport/lock_transport.dart';
import 'transport/mock_lock_transport.dart';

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
      keys: setup.keys,
      guestBook: setup.guestBook,
      credentialStore: setup.credentialStore,
      simulation: setup.simulation,
      simulationTransport: () =>
          MockLockTransport(latency: const Duration(milliseconds: 500)),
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
    this.keys,
    this.credentialStore,
    this.simulation = true,
    this.clock = DateTime.now,
    this.simulationTransport = MockLockTransport.new,
  });

  /// Demo seed + mock lock (no paired lock yet).
  final bool simulation;
  final LockTransport transport;
  final OfflinePinEngine pinEngine;
  final int deviceId;
  final GuestBook guestBook;

  /// BLE keys of the paired lock; null means the demo seed.
  final BleKeys? keys;
  final CredentialStore? credentialStore;
  final DateTime Function() clock;

  /// Builds the mock lock used after unpairing when the current transport
  /// is a real one.
  final MockLockTransport Function() simulationTransport;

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
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          shape: shape,
          side: BorderSide(color: colors.outlineVariant),
        ),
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
        pinEngine: pinEngine,
        deviceId: deviceId,
        keys: keys ?? MockLockTransport.demoKeys,
        clock: clock,
        guestBook: guestBook,
        credentialStore: credentialStore,
        simulation: simulation,
        simulationTransport: simulationTransport,
      ),
    );
  }
}

class _Home extends StatefulWidget {
  const _Home({
    required this.transport,
    required this.pinEngine,
    required this.deviceId,
    required this.keys,
    required this.clock,
    required this.guestBook,
    required this.credentialStore,
    required this.simulation,
    required this.simulationTransport,
  });
  final bool simulation;
  final MockLockTransport Function() simulationTransport;
  final LockTransport transport;
  final OfflinePinEngine pinEngine;
  final int deviceId;
  final BleKeys keys;
  final DateTime Function() clock;
  final GuestBook guestBook;
  final CredentialStore? credentialStore;

  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  int _tab = 0;
  late bool _simulation = widget.simulation;
  late LockTransport _transport = widget.transport;
  late int _deviceId = widget.deviceId;
  late BleKeys _keys = widget.keys;
  late OfflinePinEngine _pinEngine = widget.pinEngine;
  late GuestBook _guestBook = widget.guestBook;
  late CredentialStore _credentialStore =
      widget.credentialStore ?? CredentialStore(MemorySecretStore());

  /// Every paired lock; the active one is [_deviceId] unless [_simulation].
  List<PairedLock> _locks = const [];

  int? get _activeId => _simulation ? null : _deviceId;

  String? get _activeName {
    for (final l in _locks) {
      if (l.deviceId == _activeId) return l.name;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _reloadLocks();
  }

  Future<void> _reloadLocks() async {
    List<PairedLock> locks;
    try {
      locks = await _credentialStore.pairedLocks();
    } on Object catch (e) {
      debugPrint('Paired locks unavailable (${e.runtimeType})');
      locks = const [];
    }
    if (mounted) setState(() => _locks = locks);
  }

  @override
  void didUpdateWidget(_Home old) {
    super.didUpdateWidget(old);
    if (old.simulation != widget.simulation) _simulation = widget.simulation;
    if (old.transport != widget.transport) _transport = widget.transport;
    if (old.deviceId != widget.deviceId) _deviceId = widget.deviceId;
    if (old.keys != widget.keys) _keys = widget.keys;
    if (old.pinEngine != widget.pinEngine) _pinEngine = widget.pinEngine;
    if (old.guestBook != widget.guestBook) _guestBook = widget.guestBook;
    if (old.credentialStore != widget.credentialStore) {
      _credentialStore =
          widget.credentialStore ?? CredentialStore(MemorySecretStore());
      _reloadLocks();
    }
  }

  /// Makes [deviceId] the lock the app works with: its keys, PIN engine,
  /// guest book and, for a mock pairing, the mock lock acting as that lock.
  /// Switches only once the guest book has loaded, so a PIN issued right
  /// after pairing cannot be wiped by a late `load()`.
  Future<void> _activate(int deviceId) async {
    final creds = await _credentialStore.loadLock(deviceId);
    if (creds == null) return;
    await _credentialStore.setActive(deviceId);
    final kPin = creds.kPin;
    final nextBook = GuestBook(kPin: kPin, storage: _guestBook.storage);
    await nextBook.load();
    final locks = await _credentialStore.pairedLocks();
    if (!mounted) return;
    String? lockId;
    for (final l in locks) {
      if (l.deviceId == deviceId) lockId = l.lockId;
    }
    setState(() {
      _simulation = false;
      _deviceId = deviceId;
      _keys = BleKeys.derive(creds.masterSeed, creds.deviceId);
      _pinEngine = OfflinePinEngine(kPin: kPin);
      _guestBook = nextBook;
      _locks = locks;
      _transport = _transportFor(creds, lockId);
    });
  }

  /// The mock lock stands in for every mock pairing, one at a time; a real
  /// lock keeps the current transport, pointed at that lock.
  LockTransport _transportFor(LockCredentials creds, String? lockId) {
    final current = _transport;
    if (!creds.simulated) {
      if (current case final LockLink link) link.useLock(lockId);
      return current;
    }
    final MockLockTransport mock;
    if (current is MockLockTransport) {
      mock = current;
    } else if (DemoMode.enabled) {
      mock = widget.simulationTransport();
    } else {
      return current;
    }
    return mock
      ..restorePairing(masterSeed: creds.masterSeed, deviceId: creds.deviceId);
  }

  Future<void> _onPaired(PairingResult result) => _activate(result.deviceId);

  /// Unpairs one lock. The transport must reach it, so it becomes the
  /// active lock first; afterwards the app goes back to the lock that was
  /// active before (or the first one left), or to simulation if none is.
  Future<UnpairResult> _unpair(int deviceId) async {
    final before = _activeId;
    if (before != deviceId) await _activate(deviceId);
    final result = await PairingService(
      transport: _transport,
      credentialStore: _credentialStore,
    ).unpair(deviceId: deviceId);
    final left = await _credentialStore.pairedLocks();
    if (left.isEmpty) {
      if (mounted) setState(() => _locks = left);
      await _onUnpaired(result);
    } else {
      final next = left.any((l) => l.deviceId == before)
          ? before!
          : left.first.deviceId;
      await _activate(next);
    }
    return result;
  }

  Future<void> _rename(int deviceId, String name) async {
    await _credentialStore.rename(deviceId, name);
    await _reloadLocks();
  }

  Future<LockStatus> _unlock() => LockClient(_transport, _keys).unlock();

  Future<LockStatus> _changeMasterPin(String pin) =>
      LockClient(_transport, _keys).changeMasterPin(pin);

  Future<void> _select(int deviceId) async {
    if (deviceId != _activeId) await _activate(deviceId);
  }

  /// Back to simulation right away: demo seed, demo guest book view, and a
  /// mock lock (the current one if it is already a mock). Without the DEMO
  /// build flag there is no mock lock: the BLE transport stays.
  Future<void> _onUnpaired(UnpairResult result) async {
    final kPin = deriveKPin(
      MockLockTransport.demoMasterSeed,
      MockLockTransport.demoDeviceId,
    );
    final nextBook = GuestBook(kPin: kPin, storage: _guestBook.storage);
    await nextBook.load();
    if (!mounted) return;
    final current = _transport;
    // Even when the lock was out of reach, it is no longer this phone's.
    if (current case final LockLink link when !DemoMode.enabled) {
      link.useLock(null);
    }
    setState(() {
      _simulation = true;
      _deviceId = MockLockTransport.demoDeviceId;
      _keys = MockLockTransport.demoKeys;
      _pinEngine = OfflinePinEngine(kPin: kPin);
      _guestBook = nextBook;
      // Without the DEMO flag there is no mock lock: the BLE transport
      // stays, pointed at no lock until the next pairing.
      _transport = !DemoMode.enabled || current is MockLockTransport
          ? current
          : widget.simulationTransport();
    });
  }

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
            constraints: const BoxConstraints(maxWidth: 160),
            child: Text(
              !_simulation
                  ? (_locks.length > 1 ? _activeName : null) ?? 'Đã ghép đôi'
                  : DemoMode.enabled
                  ? 'Chế độ demo'
                  : 'Chưa ghép đôi',
              key: const ValueKey('lock-chip'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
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
                PinScreen(
                  engine: _pinEngine,
                  deviceId: _deviceId,
                  guestBook: _guestBook,
                  clock: widget.clock,
                  needsPairing: _simulation && !DemoMode.enabled,
                  onOpenPairing: () => setState(() => _tab = 2),
                  transport: _transport,
                  keys: _keys,
                ),
                LogScreen(
                  transport: _transport,
                  keys: _keys,
                  guestBook: _guestBook,
                  clock: widget.clock,
                  needsPairing: _simulation && !DemoMode.enabled,
                  onOpenPairing: () => setState(() => _tab = 2),
                ),
                PairingScreen(
                  transport: _transport,
                  credentialStore: _credentialStore,
                  locks: _locks,
                  activeDeviceId: _activeId,
                  onPaired: _onPaired,
                  onSelect: _select,
                  onRename: _rename,
                  onUnpair: _unpair,
                  onUnlock: _simulation ? null : _unlock,
                  onChangeMasterPin: _simulation ? null : _changeMasterPin,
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
          NavigationDestination(
            icon: Icon(Icons.bluetooth_rounded),
            label: 'Khóa',
          ),
        ],
      ),
    );
  }
}
