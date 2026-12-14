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
    return FutureBuilder<LogSyncResult>(
      future: _sync,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        final result = snapshot.data;
        if (result == null) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('Không đồng bộ được nhật ký.'),
                TextButton(onPressed: _resync, child: const Text('Thử lại')),
              ],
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
                padding: const EdgeInsets.all(20),
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Nhật ký',
                          style: Theme.of(context).textTheme.headlineMedium,
                        ),
                      ),
                      IconButton(
                        tooltip: 'Đồng bộ',
                        onPressed: _resync,
                        icon: const Icon(Icons.sync_rounded),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  _VerifyBanner(result),
                  if (mock != null) ...[
                    const SizedBox(height: 8),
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
                    const Text('Chưa có sự kiện.')
                  else
                    Card(
                      margin: EdgeInsets.zero,
                      elevation: 0,
                      color: Colors.white,
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        children: [
                          for (var i = start; i < end; i++)
                            _LogTile(
                              records[i],
                              broken: broken.contains(i),
                              key: ValueKey('log-$i'),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            if (records.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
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
                    Text('${start + 1}–$end / ${records.length}'),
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
    final colors = Theme.of(context).colorScheme;
    final ok = result.isValid;
    final count = result.brokenIndexes.length;
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: ok ? colors.primaryContainer : colors.errorContainer,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          children: [
            Icon(
              ok ? Icons.verified_user_outlined : Icons.gpp_bad_outlined,
              color: ok ? colors.primary : colors.error,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    ok ? 'Đã xác minh' : 'Nhật ký đã bị sửa',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: ok
                          ? colors.onPrimaryContainer
                          : colors.onErrorContainer,
                    ),
                  ),
                  Text(
                    ok
                        ? '${result.records.length} bản ghi · chuỗi hash nguyên vẹn'
                        : '$count bản ghi sai chuỗi hash',
                    style: TextStyle(
                      color: ok
                          ? colors.onPrimaryContainer
                          : colors.onErrorContainer,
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
    final time = DateTime.fromMillisecondsSinceEpoch(
      record.timestampUtc * 1000,
      isUtc: true,
    );
    final ok = record.resultCode == 0;
    final colors = Theme.of(context).colorScheme;
    final when =
        '${time.toIso8601String().substring(0, 16).replaceFirst('T', ' ')} UTC';
    return ListTile(
      tileColor: broken ? colors.errorContainer : null,
      leading: Icon(
        ok ? Icons.check_circle_outline : Icons.error_outline,
        semanticLabel: ok ? 'Thành công' : 'Lỗi',
        color: ok ? colors.primary : colors.error,
      ),
      title: Text(_events[record.eventType] ?? 'Sự kiện khác'),
      subtitle: Text(broken ? '$when · Sai chuỗi hash' : when),
      trailing: broken
          ? Icon(
              Icons.warning_amber_rounded,
              color: colors.error,
              semanticLabel: 'Bản ghi bị sửa',
            )
          : null,
    );
  }
}
