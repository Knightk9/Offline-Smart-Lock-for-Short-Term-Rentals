import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../crypto/offline_pin.dart';
import '../guests/guest_book.dart';
import 'technical_details_card.dart';

class PinScreen extends StatefulWidget {
  const PinScreen({
    super.key,
    required this.engine,
    required this.deviceId,
    required this.guestBook,
    this.clock = DateTime.now,
    this.needsPairing = false,
    this.onOpenPairing,
  });

  /// No lock paired and no mock lock (default build): the only seed is the
  /// demo one, so no PIN is made until a lock is paired.
  final bool needsPairing;

  /// Opens the Ghép đôi tab.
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
  static const _durations = [1, 4, 12, 24, 48, 72, 168, 336, 672];

  PinType _type = PinType.duration;
  int _hours = 24;

  /// Start of the validity window, always on a whole UTC hour.
  late int _startHour = hourFromUtc(widget.clock().toUtc());
  String? _pin;
  String? _issuedTo;
  String? _nameError;
  final _name = TextEditingController();

  @override
  void didUpdateWidget(PinScreen old) {
    super.didUpdateWidget(old);
    if (old.engine != widget.engine ||
        old.deviceId != widget.deviceId ||
        old.needsPairing != widget.needsPairing) {
      _pin = null;
      _issuedTo = null;
    }
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  DateTime get _startUtc =>
      DateTime.fromMillisecondsSinceEpoch(_startHour * 3600000, isUtc: true);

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
    final durationHours = _type == PinType.duration ? _hours : 0;
    final pin = widget.engine.generateOfflinePin(
      deviceId: widget.deviceId,
      startHourUtc: _startHour,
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
        startHourUtc: _startHour,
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

  Future<void> _pickStart() async {
    final current = _startUtc.toLocal();
    final today = widget.clock();
    final date = await showDatePicker(
      context: context,
      initialDate: current,
      firstDate: DateTime(today.year, today.month, today.day),
      lastDate: today.add(const Duration(days: 365)),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: current.hour, minute: 0),
      helpText: 'Chọn giờ bắt đầu',
    );
    if (time == null) return;
    final local = DateTime(date.year, date.month, date.day, time.hour);
    _update(() => _startHour = hourFromUtc(local.toUtc()));
  }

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
                  title: Text(
                    'Bắt đầu',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    _formatLocal(_startUtc),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  trailing: Icon(
                    Icons.edit_calendar_outlined,
                    color: colors.onSurfaceVariant,
                  ),
                  onTap: _pickStart,
                ),
                if (_type == PinType.duration) ...[
                  const SizedBox(height: 8),
                  DropdownButtonFormField<int>(
                    key: const ValueKey('duration'),
                    initialValue: _hours,
                    decoration: InputDecoration(
                      labelText: 'Thời lượng',
                      prefixIcon: Icon(
                        Icons.timelapse_rounded,
                        color: colors.primary,
                      ),
                    ),
                    items: [
                      for (final h in _durations)
                        DropdownMenuItem(
                          value: h,
                          child: Text(_durationLabel(h)),
                        ),
                    ],
                    onChanged: (h) => _update(() => _hours = h ?? _hours),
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
          onPressed: widget.needsPairing ? null : _generate,
          icon: const Icon(Icons.password_rounded),
          label: const Text('Tạo PIN'),
        ),
        const SizedBox(height: 16),
        Text(
          'Tạo mã ngay cả khi không có mạng; khóa tự kiểm tra theo giờ hiện tại.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 16),
        TechnicalDetailsCard(
          tileKey: const ValueKey('pin-tech-details'),
          entries: [
            (
              label: 'Mã thiết bị (device_id)',
              value:
                  '0x${widget.deviceId.toRadixString(16).toUpperCase().padLeft(8, '0')}',
            ),
            (
              label: 'Mốc giờ bắt đầu (UTC)',
              value: 'T = $_startHour (${_startUtc.toIso8601String()})',
            ),
          ],
        ),
      ],
    );
  }

  String _validity() {
    final start = _formatLocal(_startUtc);
    return switch (_type) {
      PinType.duration =>
        'Từ $start đến ${_formatLocal(_startUtc.add(Duration(hours: _hours)))}',
      PinType.oneTime => 'Dùng một lần, từ $start',
      PinType.permanent => 'Không hết hạn, từ $start',
    };
  }

  static String _group(String pin) =>
      '${pin.substring(0, 3)} ${pin.substring(3, 6)} ${pin.substring(6)}';

  static String _durationLabel(int hours) {
    if (hours < 24) return '$hours giờ';
    final days = hours ~/ 24;
    return days == 7 ? '1 tuần' : (days == 28 ? '4 tuần' : '$days ngày');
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
                    'Mã PIN được tạo từ khóa bí mật của khóa đã ghép đôi.',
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
