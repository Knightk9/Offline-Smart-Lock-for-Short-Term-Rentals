import 'package:material_ui/material_ui.dart';

import '../crypto/ble_frame.dart';
import '../demo_mode.dart';
import '../guests/guest_book.dart';
import '../lock/lock_client.dart';
import '../logs/log_events.dart';
import '../logs/log_sync.dart';
import '../transport/lock_transport.dart';
import '../transport/mock_lock_transport.dart';
import 'technical_details_card.dart';

class LogScreen extends StatefulWidget {
  const LogScreen({
    super.key,
    required this.transport,
    required this.keys,
    required this.guestBook,
    this.clock = DateTime.now,
    this.needsPairing = false,
    this.onOpenPairing,
  });
  final LockTransport transport;

  /// No lock paired and no mock lock (default build): nothing to read, so
  /// ask the owner to pair first instead of trying the lock.
  final bool needsPairing;

  /// Opens the Ghép đôi tab.
  final VoidCallback? onOpenPairing;

  /// BLE keys of the current lock (demo seed in simulation).
  final BleKeys keys;
  final GuestBook guestBook;
  final DateTime Function() clock;

  @override
  State<LogScreen> createState() => _LogScreenState();
}

class _LogScreenState extends State<LogScreen> {
  static const _pageSize = LogPage.maxRecords;

  /// First row of the current page, counted in display order (newest first).
  int _start = 0;
  LogSyncResult? _result;
  DateTime? _syncedAt;
  bool _syncing = true;
  bool _failed = false;

  /// Last `RESP_OK` from `CMD_SYNC_TIME`: battery, bolt state, lock clock.
  LockStatus? _lockStatus;
  bool _syncingTime = false;

  @override
  void initState() {
    super.initState();
    widget.guestBook.addListener(_onGuestsChanged);
    _run(announce: false);
  }

  @override
  void didUpdateWidget(LogScreen old) {
    super.didUpdateWidget(old);
    if (old.guestBook != widget.guestBook) {
      old.guestBook.removeListener(_onGuestsChanged);
      widget.guestBook.addListener(_onGuestsChanged);
    }
    if (old.transport != widget.transport ||
        old.keys != widget.keys ||
        old.needsPairing != widget.needsPairing) {
      // Another lock (e.g. back to the mock after unpairing): start over.
      _result = null;
      _syncedAt = null;
      _failed = false;
      _syncing = true;
      _start = 0;
      _lockStatus = null;
      _run(announce: false);
    }
  }

  @override
  void dispose() {
    widget.guestBook.removeListener(_onGuestsChanged);
    super.dispose();
  }

  void _onGuestsChanged() => setState(() {});

  Widget _logTile(List<LogRecord> records, int i, Set<int> broken) => _LogTile(
    records[i],
    broken: broken.contains(i),
    guest: _guestLabel(records[i]),
    demo: widget.transport is MockLockTransport,
    key: ValueKey('log-$i'),
  );

  /// Who a record belongs to: only PIN events carry a PIN hash.
  String? _guestLabel(LogRecord record) {
    if (!GuestBook.guestPinEvents.contains(record.eventType)) return null;
    return widget.guestBook.guestFor(record)?.guestName ?? 'Không rõ';
  }

  /// User-triggered sync: ignored while one is already running.
  void _sync({bool announce = true}) {
    // One BLE session at a time: the lock keeps a single HELLO nonce.
    if (_syncing || _syncingTime || widget.needsPairing) return;
    setState(() => _syncing = true);
    _run(announce: announce);
  }

  /// Demo: the newest PIN the lock would accept right now is typed on the
  /// keypad, stamped with the current time.
  void _simulateGuestUnlock(MockLockTransport mock) {
    final result = _result;
    if (_syncing || result == null) return;
    final now = widget.clock();
    final pin = widget.guestBook.usableAt(now, result.records);
    if (pin == null) return;
    mock.simulatePinUnlock(pin.pin, at: now);
    _sync(announce: false);
  }

  /// Syncs the whole log, then opens the page of the first broken record.
  /// Keeps the previous result on screen until the new one arrives.
  Future<void> _run({required bool announce}) async {
    if (widget.needsPairing) {
      _syncing = false; // build() shows the pairing card.
      return;
    }
    final transport = widget.transport;
    final keys = widget.keys;
    bool stale() => transport != widget.transport || keys != widget.keys;
    try {
      final result = await syncLogs(transport, keys);
      if (!mounted || stale()) return;
      final at = widget.clock();
      setState(() {
        _result = result;
        _syncedAt = at;
        _failed = false;
        _syncing = false;
        // Newest first: the newest broken record is the first one shown.
        _start = result.isValid
            ? 0
            : (result.records.length - 1 - result.brokenIndexes.last) ~/
                  _pageSize *
                  _pageSize;
      });
      if (announce) _toast(_syncedText(result, at));
    } catch (_) {
      if (!mounted || stale()) return;
      setState(() {
        _failed = true;
        _syncing = false;
      });
      if (announce || _result != null) {
        _toast(
          'Cập nhật thất bại. Hãy đứng gần khóa rồi thử lại.',
          error: true,
        );
      }
    }
  }

  /// Sends `CMD_SYNC_TIME` with the phone's time, shows the lock's status
  /// from `RESP_OK`, then re-reads the log so `rtc_trusted` is current.
  Future<void> _syncTime() async {
    if (_syncing || _syncingTime) return;
    final transport = widget.transport;
    final keys = widget.keys;
    setState(() => _syncingTime = true);
    try {
      final status = await LockClient(transport, keys).syncTime(widget.clock());
      if (!mounted || transport != widget.transport || keys != widget.keys) {
        return;
      }
      setState(() {
        _lockStatus = status;
        _syncingTime = false;
      });
      _toast('Đã đồng bộ giờ cho khóa.');
      _sync(announce: false);
    } catch (_) {
      if (!mounted) return;
      setState(() => _syncingTime = false);
      _toast(
        'Không đồng bộ được giờ. Hãy đứng gần khóa rồi thử lại.',
        error: true,
      );
    }
  }

  void _toast(String message, {bool error = false}) {
    final colors = Theme.of(context).colorScheme;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            message,
            style: error ? TextStyle(color: colors.onError) : null,
          ),
          backgroundColor: error ? colors.error : null,
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  static String _syncedText(LogSyncResult result, DateTime at) {
    String two(int v) => v.toString().padLeft(2, '0');
    return 'Đã cập nhật ${result.records.length} mục lúc '
        '${two(at.hour)}:${two(at.minute)}';
  }

  static String _hex(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  /// The mock lock, only in a DEMO build: demo buttons show only then.
  MockLockTransport? get _mock {
    final transport = widget.transport;
    return DemoMode.enabled && transport is MockLockTransport
        ? transport
        : null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    if (widget.needsPairing) return _NeedsPairing(onOpen: widget.onOpenPairing);
    final result = _result;
    if (result == null) {
      if (!_failed) {
        return const Center(child: CircularProgressIndicator());
      }
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.sync_problem_rounded,
                    size: 40,
                    color: colors.error,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Không tải được nhật ký.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: 16),
                  FilledButton.tonal(
                    onPressed: _syncing ? null : _sync,
                    child: _syncing
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('Thử lại'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    final records = result.records;
    final start = _start.clamp(0, records.length);
    final end = (start + _pageSize).clamp(0, records.length);
    final broken = result.brokenIndexes.toSet();
    final mock = _mock;
    final usable = mock == null
        ? null
        : widget.guestBook.usableAt(widget.clock(), records);
    return Column(
      children: [
        Expanded(
          child: ListView(
            key: ValueKey(start),
            padding: const EdgeInsets.all(16),
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Nhật ký',
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton.filledTonal(
                    key: const ValueKey('sync'),
                    tooltip: 'Cập nhật',
                    onPressed: _syncing || _syncingTime ? null : _sync,
                    style: IconButton.styleFrom(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                    ),
                    icon: _syncing
                        ? const SizedBox.square(
                            key: ValueKey('sync-progress'),
                            dimension: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.sync_rounded),
                  ),
                ],
              ),
              Semantics(
                liveRegion: true,
                child: Text(
                  _syncing ? 'Đang cập nhật…' : _syncedText(result, _syncedAt!),
                  key: const ValueKey('sync-status'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              _VerifyBanner(result),
              if (!result.hello.rtcTrusted) ...[
                const SizedBox(height: 16),
                const _RtcBanner(),
              ],
              if (mock != null) ...[
                const SizedBox(height: 16),
                _DemoControls(
                  tampered: mock.isTampered,
                  onTamper: records.isEmpty || _syncing
                      ? null
                      : () {
                          mock.simulateTamper();
                          _sync(announce: false);
                        },
                  onRestore: _syncing
                      ? null
                      : () {
                          mock.restore();
                          _sync(announce: false);
                        },
                  onGuestUnlock: usable == null || _syncing
                      ? null
                      : () => _simulateGuestUnlock(mock),
                  onRtcTamper: !mock.rtcTrusted || _syncing
                      ? null
                      : () {
                          mock.simulateRtcTamper(at: widget.clock());
                          _sync(announce: false);
                        },
                ),
                if (usable == null) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Hãy tạo một mã PIN còn hạn để thử khách mở khóa.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
              const SizedBox(height: 16),
              if (records.isEmpty)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.inbox_outlined,
                          size: 40,
                          color: colors.onSurfaceVariant,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Chưa có hoạt động nào.',
                          style: theme.textTheme.bodyLarge?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else
                Card(
                  child: Column(
                    children: [
                      // Newest first. Keys keep the record's index in log
                      // order (oldest = 0), not its row on screen.
                      for (var p = start; p < end; p++) ...[
                        if (p > start)
                          Divider(
                            height: 1,
                            indent: 16,
                            endIndent: 16,
                            color: colors.outlineVariant,
                          ),
                        _logTile(records, records.length - 1 - p, broken),
                      ],
                    ],
                  ),
                ),
              const SizedBox(height: 16),
              _LockStatusCard(
                status: _lockStatus,
                busy: _syncingTime,
                onSyncTime: _syncing || _syncingTime ? null : _syncTime,
              ),
              const SizedBox(height: 16),
              TechnicalDetailsCard(
                tileKey: const ValueKey('log-tech-details'),
                entries: [
                  (
                    label: 'Lệnh giao tiếp',
                    value: 'CMD_HELLO → RESP_NONCE, CMD_GET_LOGS → RESP_LOGS',
                  ),
                  (
                    label: 'Chuỗi hash gốc (anchor_chain_hash)',
                    value: _hex(result.anchorChainHash),
                  ),
                  if (records.isNotEmpty)
                    (
                      label: 'Chuỗi hash mới nhất',
                      value: _hex(records.last.chainHash),
                    ),
                  (
                    label: 'Kiểm tra chuỗi hash',
                    value: result.isValid
                        ? 'Nguyên vẹn (${records.length} bản ghi)'
                        : 'Sai chuỗi hash tại ${result.brokenIndexes.length} bản ghi '
                              '(${result.brokenIndexes.map((i) => '#${records[i].logId}').join(', ')})',
                  ),
                ],
              ),
            ],
          ),
        ),
        if (records.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              decoration: BoxDecoration(
                color: colors.surfaceContainerLow,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: colors.outlineVariant),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  IconButton(
                    tooltip: 'Trang trước',
                    onPressed: start == 0
                        ? null
                        : () => setState(() => _start = start - _pageSize),
                    icon: const Icon(Icons.chevron_left),
                  ),
                  Text(
                    '${start + 1}–$end / ${records.length}',
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Trang sau',
                    onPressed: end < records.length
                        ? () => setState(() => _start = end)
                        : null,
                    icon: const Icon(Icons.chevron_right),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _VerifyBanner extends StatelessWidget {
  const _VerifyBanner(this.result);
  final LogSyncResult result;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final ok = result.isValid;
    final count = result.brokenIndexes.length;
    final fg = ok ? colors.onPrimaryContainer : colors.onErrorContainer;
    final accent = ok ? colors.primary : colors.error;
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: ok ? colors.primaryContainer : colors.errorContainer,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: accent.withValues(alpha: 0.3)),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Icon(
                ok ? Icons.verified_user_outlined : Icons.gpp_bad_outlined,
                color: accent,
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    ok ? 'Nhật ký nguyên vẹn' : 'Phát hiện sửa đổi',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: fg,
                    ),
                  ),
                  Text(
                    ok
                        ? '${result.records.length} mục · chưa bị chỉnh sửa'
                        : '$count mục có dấu hiệu bị chỉnh sửa',
                    style: theme.textTheme.bodySmall?.copyWith(color: fg),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Shown instead of the log while no lock is paired (default build).
class _NeedsPairing extends StatelessWidget {
  const _NeedsPairing({required this.onOpen});
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Card(
          key: const ValueKey('log-needs-pairing'),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.link_rounded, size: 40, color: colors.primary),
                const SizedBox(height: 16),
                Text(
                  'Cần ghép đôi với khóa trước',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                Text(
                  'Nhật ký được đọc từ khóa đã ghép đôi với điện thoại này.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                if (onOpen != null) ...[
                  const SizedBox(height: 16),
                  FilledButton.tonal(
                    key: const ValueKey('log-open-pairing'),
                    onPressed: onOpen,
                    child: const Text('Ghép đôi'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DemoControls extends StatelessWidget {
  const _DemoControls({
    required this.tampered,
    required this.onTamper,
    required this.onRestore,
    required this.onGuestUnlock,
    required this.onRtcTamper,
  });
  final bool tampered;
  final VoidCallback? onTamper;
  final VoidCallback? onRestore;
  final VoidCallback? onGuestUnlock;

  /// Pulls the mock lock's RTC battery; null once its clock is untrusted.
  final VoidCallback? onRtcTamper;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        OutlinedButton.icon(
          onPressed: onGuestUnlock,
          icon: const Icon(Icons.person_pin_rounded),
          label: const Text('Thử khách mở khóa'),
        ),
        if (tampered)
          OutlinedButton.icon(
            onPressed: onRestore,
            icon: const Icon(Icons.restore_rounded),
            label: const Text('Khôi phục nhật ký gốc'),
          )
        else
          OutlinedButton.icon(
            onPressed: onTamper,
            icon: const Icon(Icons.bug_report_outlined),
            label: const Text('Thử sửa nhật ký'),
          ),
        OutlinedButton.icon(
          key: const ValueKey('rtc-tamper'),
          onPressed: onRtcTamper,
          icon: const Icon(Icons.battery_alert_rounded),
          label: const Text('Thử tháo pin đồng hồ'),
        ),
      ],
    );
  }
}

/// Battery, bolt state and lock clock from the last `RESP_OK`, with the
/// "Đồng bộ giờ" button that fetches them (`CMD_SYNC_TIME`).
class _LockStatusCard extends StatelessWidget {
  const _LockStatusCard({
    required this.status,
    required this.busy,
    required this.onSyncTime,
  });
  final LockStatus? status;
  final bool busy;
  final VoidCallback? onSyncTime;

  static String _volts(int mv) =>
      '${(mv / 1000).toStringAsFixed(2).replaceAll('.', ',')} V';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final s = status;
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: colors.onSurfaceVariant,
    );
    Widget row(IconData icon, String label, String value, String key) =>
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Row(
            children: [
              Icon(icon, size: 20, color: colors.onSurfaceVariant),
              const SizedBox(width: 8),
              Text('$label: ', style: muted),
              Expanded(
                child: Text(
                  value,
                  key: ValueKey(key),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        );
    return Card(
      key: const ValueKey('lock-status'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Tình trạng khóa',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            if (s == null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'Bấm "Đồng bộ giờ" để chỉnh giờ cho khóa và xem pin.',
                  style: muted,
                ),
              )
            else ...[
              row(
                s.lockState == LockStatus.unlocked
                    ? Icons.lock_open_rounded
                    : Icons.lock_rounded,
                'Trạng thái',
                switch (s.lockState) {
                  LockStatus.locked => 'Đang khóa',
                  LockStatus.unlocked => 'Đang mở',
                  _ => 'Không rõ',
                },
                'lock-state',
              ),
              row(
                Icons.battery_std_rounded,
                'Pin',
                _volts(s.batteryMv),
                'lock-battery',
              ),
              row(
                Icons.schedule_rounded,
                'Giờ trên khóa',
                _LogTile._formatLocal(
                  DateTime.fromMillisecondsSinceEpoch(
                    s.unixUtc * 1000,
                    isUtc: true,
                  ),
                ),
                'lock-clock',
              ),
            ],
            const SizedBox(height: 16),
            FilledButton.tonalIcon(
              key: const ValueKey('sync-time'),
              onPressed: onSyncTime,
              icon: busy
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.update_rounded),
              label: const Text('Đồng bộ giờ'),
            ),
          ],
        ),
      ),
    );
  }
}

/// The lock reported `rtc_trusted = false` in `RESP_NONCE` (SPEC §5,
/// Attack 4): time-limited PINs are refused until the clock is synced.
class _RtcBanner extends StatelessWidget {
  const _RtcBanner();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      key: const ValueKey('rtc-untrusted'),
      color: colors.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.schedule_rounded, color: colors.onErrorContainer),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Đồng hồ của khóa bị sai giờ',
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: colors.onErrorContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Mã PIN có thời hạn và mã PIN dùng một lần tạm thời '
                    'không mở được khóa. Hãy đồng bộ lại giờ cho khóa.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onErrorContainer,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LogTile extends StatelessWidget {
  const _LogTile(
    this.record, {
    required this.broken,
    required this.guest,
    required this.demo,
    super.key,
  });

  /// Demo mode: also show the event code and battery mV.
  final bool demo;
  final LogRecord record;
  final bool broken;

  /// Guest name for PIN events ("Không rõ" if unmatched), null otherwise.
  final String? guest;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final time = DateTime.fromMillisecondsSinceEpoch(
      record.timestampUtc * 1000,
      isUtc: true,
    );
    final ok = record.resultCode == 0;
    final when = _formatLocal(time);
    final event = describeLogEvent(record.eventType);
    final alert = event.alert || !ok;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      tileColor: broken ? colors.errorContainer : null,
      leading: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: broken
              ? colors.error.withValues(alpha: 0.14)
              : (alert ? colors.errorContainer : colors.primaryContainer),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Icon(
          event.alert
              ? Icons.warning_amber_rounded
              : (ok ? Icons.check_circle_outline : Icons.error_outline),
          semanticLabel: event.alert ? 'Cảnh báo' : (ok ? 'Thành công' : 'Lỗi'),
          color: alert
              ? colors.error
              : (broken ? colors.onErrorContainer : colors.primary),
        ),
      ),
      title: Text(
        event.title,
        style: theme.textTheme.bodyLarge?.copyWith(
          fontWeight: FontWeight.w600,
          color: broken ? colors.onErrorContainer : colors.onSurface,
        ),
      ),
      subtitle: Text(
        [
          [?guest, when, if (broken) 'Có dấu hiệu bị chỉnh sửa'].join(' · '),
          ?event.note,
          if (demo) demoLogDetails(record),
        ].join('\n'),
        style: theme.textTheme.bodySmall?.copyWith(
          color: broken ? colors.onErrorContainer : colors.onSurfaceVariant,
        ),
      ),
      trailing: broken
          ? Icon(
              Icons.warning_amber_rounded,
              color: colors.error,
              semanticLabel: 'Mục bị chỉnh sửa',
            )
          : null,
    );
  }

  static String _formatLocal(DateTime utc) {
    final t = utc.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    final offset = t.timeZoneOffset;
    final sign = offset.isNegative ? '-' : '+';
    final abs = offset.abs();
    final zone = abs.inMinutes % 60 == 0
        ? 'GMT$sign${abs.inHours}'
        : 'GMT$sign${abs.inHours}:${two(abs.inMinutes % 60)}';
    return '${two(t.day)}/${two(t.month)}/${t.year} '
        '${two(t.hour)}:${two(t.minute)} ($zone)';
  }
}
