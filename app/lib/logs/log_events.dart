import '../transport/lock_transport.dart';

/// How an audit-log event (SPEC §4 `event_type`) is shown to the owner:
/// plain Vietnamese, never protocol names such as RTC_TAMPER or LOCKOUT.
final class LogEventText {
  const LogEventText(this.title, {this.note, this.alert = false});

  final String title;

  /// One short sentence on what it means for the owner, if needed.
  final String? note;

  /// Worth the owner's attention even though the lock handled it.
  final bool alert;
}

const _events = {
  0x01: LogEventText('Mở khóa qua điện thoại'),
  0x02: LogEventText('Mở khóa bằng PIN'),
  0x03: LogEventText('Mở khóa bằng PIN chủ'),
  0x04: LogEventText('Nhập sai PIN'),
  0x05: LogEventText(
    'Bàn phím tạm khóa vì nhập sai nhiều lần',
    note: 'Khóa ngừng nhận PIN vài phút để chống dò mã.',
    alert: true,
  ),
  0x06: LogEventText(
    'Đã chặn một lệnh mở khóa không hợp lệ',
    note: 'Có thiết bị gửi lại hoặc sửa lệnh Bluetooth.',
    alert: true,
  ),
  0x07: LogEventText('Thu hồi PIN'),
  0x08: LogEventText(
    'Đồng hồ của khóa bị sai giờ',
    note:
        'PIN có thời hạn và PIN một lần tạm không dùng được cho tới khi '
        'đồng bộ giờ từ điện thoại.',
    alert: true,
  ),
  0x09: LogEventText('Cửa bị mở bất thường', alert: true),
};

LogEventText describeLogEvent(int eventType) =>
    _events[eventType] ?? const LogEventText('Hoạt động khác');

/// Technical extras shown only in demo mode: the event code and, for
/// phone unlocks, the battery voltage the lock reported.
String demoLogDetails(LogRecord record) {
  final code =
      'Mã 0x${record.eventType.toRadixString(16).toUpperCase().padLeft(2, '0')}';
  final mv = record.batteryMv;
  return mv == null ? code : '$code · Pin $mv mV';
}
