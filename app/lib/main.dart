import 'package:material_ui/material_ui.dart';

import 'screens/log_screen.dart';
import 'screens/pin_screen.dart';
import 'transport/lock_transport.dart';
import 'transport/mock_lock_transport.dart';

void main() => runApp(OwnerApp(transport: MockLockTransport()));

class OwnerApp extends StatelessWidget {
  const OwnerApp({super.key, required this.transport});

  final LockTransport transport;

  @override
  Widget build(BuildContext context) {
    final colors = ColorScheme.fromSeed(
      seedColor: const Color(0xff00796b),
      primary: const Color(0xff006c60),
      surface: const Color(0xfff5f7f8),
    );
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Smart Lock',
      locale: const Locale('vi'),
      supportedLocales: const [Locale('vi')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: ThemeData(colorScheme: colors),
      home: _Home(transport: transport),
    );
  }
}

class _Home extends StatefulWidget {
  const _Home({required this.transport});
  final LockTransport transport;

  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        leading: Icon(Icons.lock_outline_rounded, color: colors.primary),
        titleSpacing: 0,
        title: const Text(
          'Smart Lock',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        actions: [
          Container(
            margin: const EdgeInsets.only(right: 16),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: colors.primaryContainer,
              borderRadius: BorderRadius.circular(20),
            ),
            child: const Text('Mô phỏng'),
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
                const PinScreen(),
                LogScreen(transport: widget.transport),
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
