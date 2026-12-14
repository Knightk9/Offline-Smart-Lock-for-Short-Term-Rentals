import 'package:material_ui/material_ui.dart';

import '../logs/log_sync.dart';
import '../transport/lock_transport.dart';
import '../transport/mock_lock_transport.dart';

class LogScreen extends StatefulWidget {
  const LogScreen({super.key, required this.transport});
  final LockTransport transport;

  @override
  State<LogScreen> createState() => _LogScreenState();
}

class _LogScreenState extends State<LogScreen> {
  static const _pageSize = LogPage.maxRecords;

  int _start = 0;
  late Future<LogSyncResult> _sync = _load();

  /// Syncs the whole log, then opens the page of the first broken record.
  Future<LogSyncResult> _load() async {
    final result = await syncLogs(widget.transport);
    if (mounted) {
      setState(() {
        _start = result.isValid
            ? 0
            : result.brokenIndexes.first ~/ _pageSize * _pageSize;
      });
    }
    return result;
  }

  void _resync() {
    final sync = _load();
    setState(() {
      _sync = sync;
    });
  }

  MockLockTransport? get _mock {
    final transport = widget.transport;
    return transport is MockLockTransport ? transport : null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return FutureBuilder<LogSyncResult>(
      future: _sync,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        final result = snapshot.data;
        if (result == null) {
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
                        'Không đồng bộ được nhật ký.',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 16),
                      FilledButton.tonal(
                        onPressed: _resync,
                        child: const Text('Thử lại'),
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
                        tooltip: 'Đồng bộ',
                        onPressed: _resync,
                        style: IconButton.styleFrom(
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        icon: const Icon(Icons.sync_rounded),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  _VerifyBanner(result),
                  if (mock != null) ...[
                    const SizedBox(height: 16),
                    _DemoControls(
                      tampered: mock.isTampered,
                      onTamper: records.isEmpty
                          ? null
                          : () {
                              mock.simulateTamper();
                              _resync();
                            },
                      onRestore: () {
                        mock.restore();
                        _resync();
                      },
                    ),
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
                              'Chưa có sự kiện.',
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
                          for (var i = start; i < end; i++) ...[
                            if (i > start)
                              Divider(
                                height: 1,
                                indent: 16,
                                endIndent: 16,
                                color: colors.outlineVariant,
                              ),
                            _LogTile(
                              records[i],
                              broken: broken.contains(i),
                              key: ValueKey('log-$i'),
                            ),
                          ],
                        ],
                      ),
                    ),
                ],
              ),
            ),
            if (records.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 8,
                  ),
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
      },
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
                    ok ? 'Đã xác minh' : 'Nhật ký đã bị sửa',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: fg,
                    ),
                  ),
                  Text(
                    ok
                        ? '${result.records.length} bản ghi · chuỗi hash nguyên vẹn'
                        : '$count bản ghi sai chuỗi hash',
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

class _DemoControls extends StatelessWidget {
  const _DemoControls({
    required this.tampered,
    required this.onTamper,
    required this.onRestore,
  });
  final bool tampered;
  final VoidCallback? onTamper;
  final VoidCallback onRestore;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: tampered
          ? OutlinedButton.icon(
              onPressed: onRestore,
              icon: const Icon(Icons.restore_rounded),
              label: const Text('Khôi phục log gốc'),
            )
          : OutlinedButton.icon(
              onPressed: onTamper,
              icon: const Icon(Icons.bug_report_outlined),
              label: const Text('Giả lập log bị sửa'),
            ),
    );
  }
}

class _LogTile extends StatelessWidget {
  const _LogTile(this.record, {required this.broken, super.key});
  final LogRecord record;
  final bool broken;

  static const _events = {
    0x01: 'Mở khóa qua BLE',
    0x02: 'Mở khóa bằng PIN',
    0x03: 'Mở khóa bằng PIN chủ',
    0x04: 'Nhập sai PIN',
    0x05: 'Tạm khóa bàn phím',
    0x06: 'Từ chối lệnh BLE lặp lại',
    0x07: 'Thu hồi PIN',
    0x08: 'Đồng hồ bất thường',
    0x09: 'Cửa bị cạy mở',
  };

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
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      tileColor: broken ? colors.errorContainer : null,
      leading: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: broken
              ? colors.error.withValues(alpha: 0.14)
              : (ok ? colors.primaryContainer : colors.errorContainer),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Icon(
          ok ? Icons.check_circle_outline : Icons.error_outline,
          semanticLabel: ok ? 'Thành công' : 'Lỗi',
          color: ok
              ? (broken ? colors.onErrorContainer : colors.primary)
              : colors.error,
        ),
      ),
      title: Text(
        _events[record.eventType] ?? 'Sự kiện khác',
        style: theme.textTheme.bodyLarge?.copyWith(
          fontWeight: FontWeight.w600,
          color: broken ? colors.onErrorContainer : colors.onSurface,
        ),
      ),
      subtitle: Text(
        broken ? '$when · Sai chuỗi hash' : when,
        style: theme.textTheme.bodySmall?.copyWith(
          color: broken ? colors.onErrorContainer : colors.onSurfaceVariant,
        ),
      ),
      trailing: broken
          ? Icon(
              Icons.warning_amber_rounded,
              color: colors.error,
              semanticLabel: 'Bản ghi bị sửa',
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
