import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../crypto/ble_frame.dart';
import '../crypto/offline_pin.dart';
import '../guests/guest_book.dart';
import '../lock/lock_client.dart';
import '../transport/lock_transport.dart';

class PinScreen extends StatefulWidget {
  const PinScreen({
    super.key,
    required this.engine,
    required this.deviceId,
    required this.guestBook,
    this.clock = DateTime.now,
    this.needsPairing = false,
    this.onOpenPairing,
    this.transport,
    this.keys,
  });

  /// The lock that receives `CMD_BLACKLIST_PIN` when a PIN is revoked;
  /// without both, the guest book has no "Thu hồi" button.
  final LockTransport? transport;
  final BleKeys? keys;

  /// No lock paired and no mock lock (default build): the only seed is the
  /// demo one, so no PIN is made until a lock is paired.
  final bool needsPairing;

  /// Opens the Khóa tab (pairing).
  final VoidCallback? onOpenPairing;

  final OfflinePinEngine engine;
  final int deviceId;
  final GuestBook guestBook;
  final DateTime Function() clock;

  @override
  State<PinScreen> createState() => _PinScreenState();
}

class _PinScreenState extends State<PinScreen> {
  static const _types = {
    PinType.duration: 'Có thời hạn',
    PinType.oneTime: 'Một lần',
    PinType.permanent: 'Vĩnh viễn',
  };
  static const _maxHours = OfflinePinEngine.maxDurationHours;

  PinType _type = PinType.duration;

  /// Validity in whole hours, `1..672` (SPEC §2.2); null while the field
  /// holds something else.
  int? _hours = 24;
  final _hoursField = TextEditingController(text: '24');

  /// Start day (local) from the date picker, and the time typed in the
  /// hour : minute : second boxes. Each `_time` entry is null while its box
  /// holds something out of range.
  late DateTime _startDay;
  late final List<int?> _time;
  late final List<TextEditingController> _timeFields;
  String? _pin;
  String? _issuedTo;
  String? _nameError;
  final _name = TextEditingController();

  /// PIN being revoked (one BLE session at a time).
  String? _revoking;

  @override
  void initState() {
    super.initState();
    widget.guestBook.addListener(_onGuestsChanged);
    // Default: the start of the current hour, as the lock counts it.
    final now = widget.clock().toUtc();
    final start = DateTime.fromMillisecondsSinceEpoch(
      hourFromUtc(now) * 3600000,
      isUtc: true,
    ).toLocal();
    _startDay = DateTime(start.year, start.month, start.day);
    _time = [start.hour, start.minute, start.second];
    _timeFields = [
      for (final v in _time) TextEditingController(text: _two(v!)),
    ];
  }

  void _onGuestsChanged() => setState(() {});

  @override
  void didUpdateWidget(PinScreen old) {
    super.didUpdateWidget(old);
    if (old.guestBook != widget.guestBook) {
      old.guestBook.removeListener(_onGuestsChanged);
      widget.guestBook.addListener(_onGuestsChanged);
    }
    if (old.engine != widget.engine ||
        old.deviceId != widget.deviceId ||
        old.needsPairing != widget.needsPairing) {
      _pin = null;
      _issuedTo = null;
    }
  }

  @override
  void dispose() {
    widget.guestBook.removeListener(_onGuestsChanged);
    _name.dispose();
    _hoursField.dispose();
    for (final field in _timeFields) {
      field.dispose();
    }
    super.dispose();
  }

  /// Largest value each time box accepts: hour, minute, second.
  static const _timeMax = [23, 59, 59];

  /// The hour the PIN is made for: `T = floor(unix_utc_seconds / 3600)`
  /// (SPEC §2.2). The lock only knows whole UTC hours, so minutes and
  /// seconds typed here move nothing unless they cross an hour. Null while a
  /// time box is invalid.
  int? get _startHour {
    final [h, m, s] = _time;
    if (h == null || m == null || s == null) return null;
    final d = _startDay;
    return hourFromUtc(DateTime(d.year, d.month, d.day, h, m, s).toUtc());
  }

  DateTime? get _startUtc {
    final hour = _startHour;
    return hour == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(hour * 3600000, isUtc: true);
  }

  void _update(VoidCallback change) => setState(() {
    change();
    _pin = null;
    _issuedTo = null;
  });

  /// Generates the PIN and records who it was given to, so the log can name
  /// the guest from `pin_short_id` later.
  Future<void> _generate() async {
    if (widget.needsPairing) return;
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _nameError = 'Nhập tên khách trước khi tạo PIN');
      return;
    }
    final hours = _hours;
    final startHour = _startHour;
    if (startHour == null) return;
    if (_type == PinType.duration && hours == null) return;
    final durationHours = _type == PinType.duration ? hours! : 0;
    final pin = widget.engine.generateOfflinePin(
      deviceId: widget.deviceId,
      startHourUtc: startHour,
      durationHours: durationHours,
      type: _type,
    );
    setState(() {
      _nameError = null;
      _pin = pin;
      _issuedTo = name;
    });
    try {
      await widget.guestBook.add(
        guestName: name,
        pin: pin,
        type: _type,
        startHourUtc: startHour,
        durationHours: durationHours,
        issuedAt: widget.clock(),
      );
    } on Object {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Không lưu được tên khách cho PIN này')),
      );
    }
  }

  /// Asks first, then sends `CMD_BLACKLIST_PIN` (Mode B) and marks the PIN
  /// revoked in the guest book once the lock answers `RESP_OK`.
  Future<void> _revoke(IssuedPin entry) async {
    final transport = widget.transport;
    final keys = widget.keys;
    if (transport == null || keys == null || _revoking != null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Thu hồi PIN của ${entry.guestName}?'),
        content: const Text(
          'Khóa sẽ không nhận mã PIN này nữa. Không thể hoàn tác.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Huỷ'),
          ),
          FilledButton(
            key: const ValueKey('revoke-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Thu hồi'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final book = widget.guestBook;
    setState(() => _revoking = entry.pin);
    String message;
    try {
      await LockClient(
        transport,
        keys,
      ).blacklistPin(book.pinHashOf(entry.pin), entry.expireHourUtc);
      await book.markRevoked(entry.pin);
      message = 'Đã thu hồi PIN của ${entry.guestName}.';
    } on LockCommandException catch (e) {
      message = e.code == BleErrorCode.storageFail
          ? 'Khóa đã giữ đủ 32 mã bị thu hồi, không thu hồi thêm được.'
          : 'Không thu hồi được PIN. Hãy đứng gần khóa rồi thử lại.';
    } on Object {
      message = 'Không thu hồi được PIN. Hãy đứng gần khóa rồi thử lại.';
    }
    if (!mounted) return;
    setState(() => _revoking = null);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// Picks the start day only; the time is typed in the boxes below.
  Future<void> _pickStartDay() async {
    final today = widget.clock().toLocal();
    final first = DateTime(today.year, today.month, today.day);
    final date = await showDatePicker(
      context: context,
      initialDate: _startDay.isBefore(first) ? first : _startDay,
      firstDate: first,
      lastDate: today.add(const Duration(days: 365)),
      helpText: 'Chọn ngày bắt đầu',
    );
    if (date == null || !mounted) return;
    _update(() => _startDay = DateTime(date.year, date.month, date.day));
  }

  void _onTimeChanged(int i, String text) => _update(() {
    final v = int.tryParse(text);
    _time[i] = v != null && v >= 0 && v <= _timeMax[i] ? v : null;
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final pin = _pin;
    final heroFg = pin != null
        ? colors.onPrimaryContainer
        : colors.onSurfaceVariant;
    final heroIconBg = pin != null
        ? colors.primary.withValues(alpha: 0.14)
        : colors.surfaceContainerHighest;
    final heroIconColor = pin != null
        ? colors.primary
        : colors.onSurfaceVariant;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          'Tạo PIN',
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        AnimatedContainer(
          key: const ValueKey('pin-hero'),
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            color: pin != null
                ? colors.primaryContainer
                : colors.surfaceContainerHigh,
            border: Border.all(
              color: pin != null
                  ? colors.primary.withValues(alpha: 0.3)
                  : colors.outlineVariant,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: heroIconBg,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Icon(
                      Icons.key_rounded,
                      size: 20,
                      color: heroIconColor,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      pin == null
                          ? 'Chưa tạo PIN'
                          : 'PIN ${_types[_type]} · $_issuedTo',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: heroFg,
                      ),
                    ),
                  ),
                  if (pin != null)
                    IconButton(
                      tooltip: 'Sao chép PIN',
                      color: colors.onPrimaryContainer,
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: pin));
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Đã sao chép PIN')),
                        );
                      },
                      icon: const Icon(Icons.copy_rounded),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  pin == null ? '••• ••• •••' : _group(pin),
                  semanticsLabel: pin?.split('').join(' '),
                  style: theme.textTheme.headlineLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                    letterSpacing: 4,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    color: pin != null
                        ? colors.onPrimaryContainer
                        : colors.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.schedule_outlined, size: 16, color: heroFg),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _validity(),
                      style: theme.textTheme.bodySmall?.copyWith(color: heroFg),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  key: const ValueKey('guest-name'),
                  controller: _name,
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.done,
                  decoration: InputDecoration(
                    labelText: 'Tên khách',
                    errorText: _nameError,
                    prefixIcon: Icon(
                      Icons.person_outline_rounded,
                      color: colors.primary,
                    ),
                  ),
                  onChanged: (_) => _update(() => _nameError = null),
                ),
                const SizedBox(height: 16),
                Text(
                  'Loại PIN',
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: colors.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                SegmentedButton<PinType>(
                  showSelectedIcon: false,
                  expandedInsets: EdgeInsets.zero,
                  segments: [
                    for (final entry in _types.entries)
                      ButtonSegment<PinType>(
                        value: entry.key,
                        label: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            entry.value,
                            maxLines: 1,
                            softWrap: false,
                          ),
                        ),
                      ),
                  ],
                  selected: {_type},
                  onSelectionChanged: (selected) =>
                      _update(() => _type = selected.first),
                ),
                const SizedBox(height: 16),
                ListTile(
                  visualDensity: VisualDensity.compact,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                    side: BorderSide(color: colors.outlineVariant),
                  ),
                  tileColor: colors.surfaceContainerLowest,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                  leading: Icon(Icons.schedule_rounded, color: colors.primary),
                  key: const ValueKey('start-day'),
                  title: Text(
                    'Ngày bắt đầu',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    _formatDay(_startDay),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  trailing: Icon(
                    Icons.edit_calendar_outlined,
                    color: colors.onSurfaceVariant,
                  ),
                  onTap: _pickStartDay,
                ),
                const SizedBox(height: 16),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final (i, label) in const [
                      'Giờ',
                      'Phút',
                      'Giây',
                    ].indexed) ...[
                      if (i > 0)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 16, 8, 0),
                          child: Text(':', style: theme.textTheme.titleLarge),
                        ),
                      Expanded(
                        child: TextField(
                          key: ValueKey(
                            const [
                              'start-hour',
                              'start-minute',
                              'start-second',
                            ][i],
                          ),
                          controller: _timeFields[i],
                          keyboardType: TextInputType.number,
                          textAlign: TextAlign.center,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                            LengthLimitingTextInputFormatter(2),
                          ],
                          decoration: InputDecoration(
                            labelText: label,
                            errorText: _time[i] == null
                                ? '0–${_timeMax[i]}'
                                : null,
                          ),
                          onChanged: (text) => _onTimeChanged(i, text),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  _startUtc == null
                      ? 'Nhập giờ 0–23, phút và giây 0–59'
                      : 'Khóa tính theo giờ: PIN có hiệu lực từ '
                            '${_formatTime(_startUtc!)}',
                  key: const ValueKey('start-hour-note'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: _startUtc == null
                        ? colors.error
                        : colors.onSurfaceVariant,
                  ),
                ),
                if (_type == PinType.duration) ...[
                  const SizedBox(height: 8),
                  TextField(
                    key: const ValueKey('duration'),
                    controller: _hoursField,
                    keyboardType: TextInputType.number,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(3),
                    ],
                    decoration: InputDecoration(
                      labelText: 'Thời hạn',
                      suffixText: 'giờ',
                      helperText: _hours == null
                          ? null
                          : '${_durationLabel(_hours!)} · tối đa $_maxHours giờ',
                      errorText: _hours == null
                          ? 'Nhập số giờ từ 1 đến $_maxHours'
                          : null,
                      prefixIcon: Icon(
                        Icons.timelapse_rounded,
                        color: colors.primary,
                      ),
                    ),
                    onChanged: (text) => _update(() {
                      final h = int.tryParse(text);
                      _hours = h != null && h >= 1 && h <= _maxHours ? h : null;
                    }),
                  ),
                ],
              ],
            ),
          ),
        ),
        if (widget.needsPairing) ...[
          const SizedBox(height: 16),
          _NeedsPairingNotice(onOpen: widget.onOpenPairing),
        ],
        const SizedBox(height: 16),
        FilledButton.icon(
          key: const ValueKey('generate-pin'),
          onPressed:
              widget.needsPairing ||
                  _startHour == null ||
                  (_type == PinType.duration && _hours == null)
              ? null
              : _generate,
          icon: const Icon(Icons.password_rounded),
          label: const Text('Tạo PIN'),
        ),
        const SizedBox(height: 16),
        Text(
          'Không cần mạng để tạo mã. Khóa tự biết mã còn hạn hay đã hết hạn.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
        if (widget.guestBook.pins.isNotEmpty) ...[
          const SizedBox(height: 16),
          _GuestBookCard(
            pins: widget.guestBook.pins,
            revoking: _revoking,
            onRevoke:
                widget.needsPairing ||
                    widget.transport == null ||
                    widget.keys == null
                ? null
                : _revoke,
          ),
        ],
      ],
    );
  }

  String _validity() {
    final start = _startUtc;
    if (start == null) return 'Nhập giờ bắt đầu hợp lệ';
    return _type == PinType.duration && _hours == null
        ? 'Nhập thời hạn từ 1 đến $_maxHours giờ'
        : _validityOf(_type, start, _hours ?? 0);
  }

  static String _validityOf(PinType type, DateTime startUtc, int hours) {
    final start = _formatLocal(startUtc);
    return switch (type) {
      PinType.duration =>
        'Từ $start đến ${_formatLocal(startUtc.add(Duration(hours: hours)))}',
      PinType.oneTime => 'Dùng một lần, từ $start',
      PinType.permanent => 'Không hết hạn, từ $start',
    };
  }

  static String _group(String pin) =>
      '${pin.substring(0, 3)} ${pin.substring(3, 6)} ${pin.substring(6)}';

  /// "36 giờ" → "1 ngày 12 giờ"; under a day it stays in hours.
  static String _durationLabel(int hours) {
    if (hours < 24) return '$hours giờ';
    final days = hours ~/ 24;
    final rest = hours % 24;
    return rest == 0 ? '$days ngày' : '$days ngày $rest giờ';
  }

  static String _two(int v) => v.toString().padLeft(2, '0');

  static String _zone(DateTime local) {
    final offset = local.timeZoneOffset;
    final sign = offset.isNegative ? '-' : '+';
    final abs = offset.abs();
    return abs.inMinutes % 60 == 0
        ? 'GMT$sign${abs.inHours}'
        : 'GMT$sign${abs.inHours}:${_two(abs.inMinutes % 60)}';
  }

  static String _formatLocal(DateTime utc) {
    final t = utc.toLocal();
    return '${_two(t.day)}/${_two(t.month)}/${t.year} '
        '${_two(t.hour)}:${_two(t.minute)} (${_zone(t)})';
  }

  /// "09/12/2026 (GMT+7)".
  static String _formatDay(DateTime local) =>
      '${_two(local.day)}/${_two(local.month)}/${local.year} '
      '(${_zone(local)})';

  /// Local "HH:MM:SS" of a UTC instant.
  static String _formatTime(DateTime utc) {
    final t = utc.toLocal();
    return '${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}';
  }
}

/// Shown above the disabled "Tạo PIN" button while no lock is paired.
class _NeedsPairingNotice extends StatelessWidget {
  const _NeedsPairingNotice({required this.onOpen});
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      key: const ValueKey('pin-needs-pairing'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Icon(Icons.link_rounded, color: colors.primary),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Cần ghép đôi với khóa trước',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    'Ghép đôi điện thoại với khóa để bắt đầu tạo mã PIN cho khách.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (onOpen != null)
              TextButton(
                key: const ValueKey('pin-open-pairing'),
                onPressed: onOpen,
                child: const Text('Ghép đôi'),
              ),
          ],
        ),
      ),
    );
  }
}

/// Issued PINs, newest first, each with a "Thu hồi" button
/// (`CMD_BLACKLIST_PIN`) until the lock has revoked it.
class _GuestBookCard extends StatelessWidget {
  const _GuestBookCard({
    required this.pins,
    required this.revoking,
    required this.onRevoke,
  });
  final List<IssuedPin> pins;

  /// PIN whose revoke is in flight.
  final String? revoking;

  /// Null while no lock can be reached (not paired).
  final void Function(IssuedPin)? onRevoke;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final onRevoke = this.onRevoke;
    return Card(
      key: const ValueKey('guest-book'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text(
              'Sổ khách',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          for (final (i, p) in pins.indexed) ...[
            if (i > 0)
              Divider(
                height: 1,
                indent: 16,
                endIndent: 16,
                color: colors.outlineVariant,
              ),
            ListTile(
              key: ValueKey('guest-$i'),
              title: Text(
                '${p.guestName} · ${_PinScreenState._group(p.pin)}',
                style: theme.textTheme.bodyLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                  decoration: p.revoked ? TextDecoration.lineThrough : null,
                ),
              ),
              subtitle: Text(
                _PinScreenState._validityOf(
                  p.type,
                  p.startUtc,
                  p.durationHours,
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              trailing: p.revoked
                  ? Chip(
                      key: ValueKey('revoked-$i'),
                      label: const Text('Đã thu hồi'),
                    )
                  : revoking == p.pin
                  ? const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : TextButton(
                      key: ValueKey('revoke-$i'),
                      onPressed: onRevoke == null || revoking != null
                          ? null
                          : () => onRevoke(p),
                      child: const Text('Thu hồi'),
                    ),
            ),
          ],
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}
