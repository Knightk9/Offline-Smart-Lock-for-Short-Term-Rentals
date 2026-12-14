import 'package:material_ui/material_ui.dart';

import '../transport/lock_transport.dart';

class LogScreen extends StatefulWidget {
  const LogScreen({super.key, required this.transport});
  final LockTransport transport;

  @override
  State<LogScreen> createState() => _LogScreenState();
}

class _LogScreenState extends State<LogScreen> {
  int _start = 0;
  late Future<LogPage> _page = _fetch(0);

  Future<LogPage> _fetch(int start) async {
    await widget.transport.hello();
    return widget.transport.getLogs(start, LogPage.maxRecords);
  }

  void _open(int start) => setState(() {
    _start = start;
    _page = _fetch(start);
  });

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<LogPage>(
      future: _page,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        final page = snapshot.data;
        if (page == null) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('Không tải được nhật ký.'),
                TextButton(
                  onPressed: () => _open(0),
                  child: const Text('Thử lại'),
                ),
              ],
            ),
          );
        }
        return Column(
          children: [
            Expanded(
              child: ListView(
                key: ValueKey(_start),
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
                        tooltip: 'Tải lại',
                        onPressed: () => _open(0),
                        icon: const Icon(Icons.refresh_rounded),
                      ),
                    ],
                  ),
                  const Text('Dữ liệu mẫu · Chưa xác minh'),
                  const SizedBox(height: 16),
                  if (page.records.isEmpty)
                    const Text('Chưa có sự kiện.')
                  else
                    Card(
                      margin: EdgeInsets.zero,
                      elevation: 0,
                      color: Colors.white,
                      child: Column(
                        children: [
                          for (final record in page.records) _LogTile(record),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            if (page.records.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    IconButton(
                      tooltip: 'Trang trước',
                      onPressed: _start == 0
                          ? null
                          : () => _open(_start - LogPage.maxRecords),
                      icon: const Icon(Icons.chevron_left),
                    ),
                    Text(
                      '${_start + 1}–${_start + page.returnedCount} / ${page.totalLogs}',
                    ),
                    IconButton(
                      tooltip: 'Trang sau',
                      onPressed: page.hasMore
                          ? () => _open(_start + page.returnedCount)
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

class _LogTile extends StatelessWidget {
  const _LogTile(this.record);
  final LogRecord record;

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
    return ListTile(
      leading: Icon(
        ok ? Icons.check_circle_outline : Icons.error_outline,
        semanticLabel: ok ? 'Thành công' : 'Lỗi',
        color: ok ? colors.primary : colors.error,
      ),
      title: Text(_events[record.eventType] ?? 'Sự kiện khác'),
      subtitle: Text(
        '${time.toIso8601String().substring(0, 16).replaceFirst('T', ' ')} UTC',
      ),
    );
  }
}
