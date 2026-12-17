import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../demo_mode.dart';
import '../pairing/pairing_service.dart';
import '../security/credential_store.dart';
import '../transport/lock_transport.dart';
import '../transport/mock_lock_transport.dart';
import 'technical_details_card.dart';

/// Owner pairing flow: scan nearby locks, bond through the operating
/// system's pairing dialog (the 6-digit OLED passkey is typed there, never in
/// this screen), receive `RESP_PROVISION_SEED`, save the seed in secure
/// storage, and report success or failure.
class PairingScreen extends StatefulWidget {
  const PairingScreen({
    super.key,
    required this.transport,
    required this.credentialStore,
    this.pairedDeviceId,
    this.onPaired,
    this.onUnpaired,
  });

  final LockTransport transport;
  final CredentialStore credentialStore;

  /// Currently paired lock's `device_id`, or null while in simulation mode.
  final int? pairedDeviceId;

  /// Invoked after `master_seed` and `device_id` have been saved in secure
  /// storage.
  final ValueChanged<PairingResult>? onPaired;

  /// Invoked after the pairing data was wiped from secure storage; the app
  /// should return to simulation before this completes.
  final Future<void> Function(UnpairResult result)? onUnpaired;

  @override
  State<PairingScreen> createState() => _PairingScreenState();
}

class _PairingScreenState extends State<PairingScreen> {
  final _scroll = ScrollController();

  List<DiscoveredLock>? _locks;
  DiscoveredLock? _selected;
  PairingResult? _result;
  String? _errorTitle;
  String? _error;
  String? _techError;
  bool _scanning = false;
  bool _pairing = false;
  bool _unpairing = false;

  static String _friendlyError(
    ProvisioningException e, {
    bool unpairing = false,
  }) => switch (e.failure) {
    ProvisioningFailure.bondingCancelled => 'Bạn đã huỷ ghép đôi.',
    ProvisioningFailure.bondingFailed => 'Không ghép đôi được. Hãy kiểm tra lại 6 số trên màn hình khóa rồi thử lại.',
    ProvisioningFailure.notBonded =>
      'Chưa kết nối được với khóa. Hãy thử ghép đôi lại.',
    ProvisioningFailure.invalidState =>
      'Khóa chưa bật chế độ ghép đôi hoặc đã có chủ.',
    ProvisioningFailure.lockNotFound =>
      'Không thấy khóa đã chọn. Hãy đứng gần cửa rồi quét lại.',
    ProvisioningFailure.storageFailed =>
      unpairing
          ? 'Không xoá được thông tin khóa trên điện thoại. Khóa vẫn đang ghép đôi.'
          : 'Không lưu được thông tin khóa trên điện thoại. Hãy thử lại.',
    ProvisioningFailure.confirmFailed =>
      'Khóa chưa xác nhận ghép đôi. Đã xoá dữ liệu tạm, hãy thử lại.',
    ProvisioningFailure.unsupported =>
      'Điện thoại hiện chưa hỗ trợ kết nối trực tiếp với khóa này.',
    ProvisioningFailure.protocolError =>
      'Không liên lạc được với khóa. Hãy đứng gần cửa rồi thử lại.',
  };

  PairingService get _service => PairingService(
    transport: widget.transport,
    credentialStore: widget.credentialStore,
  );

  MockLockTransport? get _mock {
    final transport = widget.transport;
    return transport is MockLockTransport ? transport : null;
  }

  @override
  void initState() {
    super.initState();
    _attachMockPrompt(widget.transport);
  }

  @override
  void didUpdateWidget(PairingScreen old) {
    super.didUpdateWidget(old);
    if (old.transport != widget.transport) {
      _detachMockPrompt(old.transport);
      _attachMockPrompt(widget.transport);
    }
  }

  @override
  void dispose() {
    _detachMockPrompt(widget.transport);
    _scroll.dispose();
    super.dispose();
  }

  // The mock lock has no OS behind it, so this screen plays the system
  // pairing dialog. A real transport gets the dialog from Android/iOS.
  void _attachMockPrompt(LockTransport transport) {
    if (transport is MockLockTransport) {
      transport.bondingPrompt = _showMockSystemPairingDialog;
    }
  }

  void _detachMockPrompt(LockTransport transport) {
    if (transport is MockLockTransport &&
        transport.bondingPrompt == _showMockSystemPairingDialog) {
      transport.bondingPrompt = null;
    }
  }

  Future<String?> _showMockSystemPairingDialog(String lockName) {
    if (!mounted) return Future.value();
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _MockSystemPairingDialog(lockName: lockName),
    );
  }

  void _scrollToBanner() {
    if (!_scroll.hasClients) return;
    _scroll.animateTo(
      0,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
  }

  Future<void> _scan() async {
    if (_scanning || _pairing) return;
    setState(() {
      _scanning = true;
      _error = null;
      _errorTitle = null;
      _techError = null;
    });
    try {
      final found = await _service.scanLocks();
      if (!mounted) return;
      DiscoveredLock? nextSelected = _selected;
      if (nextSelected != null) {
        final match = found.where(
          (l) => l.id == nextSelected!.id && l.inSetupMode,
        );
        nextSelected = match.isEmpty ? null : match.first;
      }
      setState(() {
        _locks = found;
        _selected = nextSelected;
        _scanning = false;
      });
    } on ProvisioningException catch (e) {
      if (!mounted) return;
      final message = _friendlyError(e);
      setState(() {
        _scanning = false;
        _errorTitle = 'Không tìm được khóa';
        _error = message;
        _techError = e.message;
      });
      _toast(message, error: true);
    }
  }

  void _selectLock(DiscoveredLock lock) {
    if (_scanning || _pairing) return;
    if (!lock.inSetupMode) {
      _toast(
        'Khóa này đã có chủ. Hãy đặt lại khóa trước khi ghép đôi.',
        error: true,
      );
      return;
    }
    setState(() {
      _selected = lock;
      _error = null;
      _errorTitle = null;
      _techError = null;
    });
  }

  Future<void> _pair() async {
    final lock = _selected;
    if (lock == null || _pairing || _scanning) return;
    setState(() {
      _pairing = true;
      _error = null;
      _errorTitle = null;
      _techError = null;
    });
    try {
      final result = await _service.pairLock(lock: lock);
      if (!mounted) return;
      final updatedLocks = _locks
          ?.map(
            (l) => l.id == lock.id
                ? DiscoveredLock(
                    id: l.id,
                    name: l.name,
                    state: LockAdvertisingState.provisionedNormal,
                    rssi: l.rssi,
                  )
                : l,
          )
          .toList(growable: false);
      setState(() {
        _pairing = false;
        _result = result;
        _selected = null;
        _locks = updatedLocks;
      });
      widget.onPaired?.call(result);
      _scrollToBanner();
      _toast('Đã ghép đôi với ${result.lockName}.');
    } on ProvisioningException catch (e) {
      if (!mounted) return;
      final message = _friendlyError(e);
      setState(() {
        _pairing = false;
        _errorTitle = 'Ghép đôi thất bại';
        _error = message;
        _techError = e.message;
      });
      _scrollToBanner();
      _toast(message, error: true);
    }
  }

  Future<void> _unpair() async {
    if (_unpairing) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) {
        final colors = Theme.of(context).colorScheme;
        return AlertDialog(
          key: const ValueKey('unpair-dialog'),
          icon: const Icon(Icons.link_off_rounded),
          title: const Text('Huỷ ghép đôi?'),
          content: Text(
            'Điện thoại sẽ quên khóa này'
            '${DemoMode.enabled ? ' và chuyển về Chế độ demo' : ''}.\n\n'
            'Với khóa thật, khóa cũng sẽ được đặt lại để ghép với điện thoại '
            'mới. Các mã PIN đã gửi vẫn dùng được cho đến khi khóa đặt lại xong.',
          ),
          actions: [
            TextButton(
              key: const ValueKey('unpair-cancel'),
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Giữ lại'),
            ),
            FilledButton(
              key: const ValueKey('unpair-confirm'),
              style: FilledButton.styleFrom(
                backgroundColor: colors.error,
                foregroundColor: colors.onError,
              ),
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Huỷ ghép đôi'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;

    setState(() => _unpairing = true);
    final UnpairResult result;
    try {
      result = await _service.unpair();
    } on ProvisioningException catch (e) {
      if (!mounted) return;
      final message = _friendlyError(e, unpairing: true);
      setState(() {
        _unpairing = false;
        _errorTitle = 'Huỷ ghép đôi thất bại';
        _error = message;
        _techError = e.message;
      });
      _toast(message, error: true);
      return;
    }
    await widget.onUnpaired?.call(result);
    if (!mounted) return;
    final lockStillPaired = !result.simulated && !result.lockNotified;
    setState(() {
      _unpairing = false;
      _result = null;
      _locks = null;
      _selected = null;
      _errorTitle = lockStillPaired ? 'Chưa báo được cho khóa' : null;
      _error = lockStillPaired
          ? 'Điện thoại đã quên khóa, nhưng không liên lạc được với khóa. '
                'Hãy đặt lại khóa trực tiếp trên cửa trước khi ghép đôi lại.'
          : null;
      _techError = lockStillPaired
          ? 'Không gửi được lệnh CMD_UNPAIR tới khóa.'
          : null;
    });
    _scrollToBanner();
    _toast(switch ((lockStillPaired, DemoMode.enabled)) {
      (true, true) =>
        'Đã về Chế độ demo, nhưng khóa cần được đặt lại trên cửa.',
      (true, false) => 'Đã huỷ ghép đôi, nhưng khóa cần được đặt lại trên cửa.',
      (false, true) => 'Đã huỷ ghép đôi. Đang ở Chế độ demo.',
      (false, false) => 'Đã huỷ ghép đôi.',
    }, error: lockStillPaired);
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final selected = _selected;
    final locks = _locks;
    final mockPasskey = selected == null
        ? null
        : _mock?.mockOledPasskeyFor(selected.id);

    return ListView(
      controller: _scroll,
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          'Ghép đôi khóa',
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 16),
        _StatusBanner(
          result: _result,
          pairedDeviceId: widget.pairedDeviceId,
          errorTitle: _errorTitle,
          errorMessage: _error,
        ),
        const SizedBox(height: 16),
        if (widget.pairedDeviceId != null)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Khóa hiện tại',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Mỗi khóa chỉ dùng với một điện thoại. Hãy huỷ ghép đôi '
                    'trước khi đổi sang khóa khác.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 16),
                  OutlinedButton.icon(
                    key: const ValueKey('unpair'),
                    onPressed: _unpairing ? null : _unpair,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: colors.error,
                    ),
                    icon: _unpairing
                        ? const SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.link_off_rounded),
                    label: Text(
                      _unpairing ? 'Đang huỷ ghép đôi…' : 'Huỷ ghép đôi',
                    ),
                  ),
                ],
              ),
            ),
          )
        else
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '1. Tìm khóa ở gần',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.tonalIcon(
                        key: const ValueKey('scan-locks'),
                        onPressed: _scanning || _pairing ? null : _scan,
                        icon: _scanning
                            ? const SizedBox.square(
                                key: ValueKey('scan-progress'),
                                dimension: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.bluetooth_searching_rounded),
                        label: Text(_scanning ? 'Đang quét…' : 'Quét khóa'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  if (locks == null)
                    Text(
                      _scanning ? 'Đang tìm khóa ở gần…' : 'Bật chế độ ghép đôi trên khóa rồi nhấn "Quét khóa".',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    )
                  else if (locks.isEmpty)
                    Text(
                      'Chưa thấy khóa nào ở gần. Hãy đứng gần cửa rồi thử lại.',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    )
                  else
                    Column(
                      children: [
                        for (var i = 0; i < locks.length; i++) ...[
                          if (i > 0)
                            Divider(
                              height: 1,
                              indent: 16,
                              endIndent: 16,
                              color: colors.outlineVariant,
                            ),
                          _LockTile(
                            lock: locks[i],
                            selected: selected?.id == locks[i].id,
                            onTap: _scanning || _pairing
                                ? null
                                : () => _selectLock(locks[i]),
                          ),
                        ],
                      ],
                    ),
                ],
              ),
            ),
          ),
        if (selected != null && widget.pairedDeviceId == null) ...[
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '2. Kết nối với khóa',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Nhấn "Ghép đôi", sau đó nhập 6 số hiện trên màn hình '
                    'khóa ${selected.name}.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  if (mockPasskey != null) ...[
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerHigh,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.monitor_rounded,
                            color: colors.onSurfaceVariant,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Mã 6 số trên khóa (demo): ${_groupPasskey(mockPasskey)}',
                              key: const ValueKey('mock-oled-passkey'),
                              style: theme.textTheme.titleSmall?.copyWith(
                                color: colors.onSurfaceVariant,
                                fontWeight: FontWeight.w600,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    key: const ValueKey('pair-submit'),
                    onPressed: _pairing ? null : _pair,
                    icon: _pairing
                        ? const SizedBox.square(
                            key: ValueKey('pair-progress'),
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.link_rounded),
                    label: Text(_pairing ? 'Đang ghép đôi…' : 'Ghép đôi'),
                  ),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 16),
        Text(
          'Mã bảo mật của khóa được lưu riêng trên điện thoại và không bao '
          'giờ hiển thị.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 16),
        TechnicalDetailsCard(
          tileKey: const ValueKey('pairing-tech-details'),
          entries: _technicalEntries(),
        ),
      ],
    );
  }

  List<({String label, String value})> _technicalEntries() {
    final entries = <({String label, String value})>[
      (
        label: 'Lệnh ghép đôi / huỷ ghép đôi',
        value:
            'CMD_PROVISION_INIT → RESP_PROVISION_SEED → '
            'CMD_PROVISION_CONFIRM; CMD_UNPAIR',
      ),
    ];
    final deviceId = _result?.deviceId ?? widget.pairedDeviceId;
    if (deviceId != null) {
      final hex = deviceId.toRadixString(16).toUpperCase().padLeft(8, '0');
      entries.add((label: 'Mã thiết bị (device_id)', value: '0x$hex'));
    }
    final locks = _locks;
    if (locks != null && locks.isNotEmpty) {
      final lines = [
        for (final l in locks)
          '${l.name} · MAC ${l.id} · ${l.rssi} dBm · '
              '${l.inSetupMode ? 'SETUP (0x00)' : 'PROVISIONED (0x01)'}',
      ];
      entries.add((label: 'Thiết bị đã quét', value: lines.join('\n')));
    }
    if (_techError != null) {
      entries.add((label: 'Lỗi kỹ thuật gần nhất', value: _techError!));
    }
    return entries;
  }

  static String _groupPasskey(String code) =>
      code.length == 6 ? '${code.substring(0, 3)} ${code.substring(3)}' : code;
}

/// Mock-only stand-in for the Android/iOS Bluetooth pairing request. Returns
/// the typed passkey, or null when cancelled.
class _MockSystemPairingDialog extends StatefulWidget {
  const _MockSystemPairingDialog({required this.lockName});

  final String lockName;

  @override
  State<_MockSystemPairingDialog> createState() =>
      _MockSystemPairingDialogState();
}

class _MockSystemPairingDialogState extends State<_MockSystemPairingDialog> {
  final _code = TextEditingController();

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  bool get _complete => _code.text.length == 6;

  void _submit() {
    if (_complete) Navigator.of(context).pop(_code.text);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return AlertDialog(
      key: const ValueKey('os-pairing-dialog'),
      icon: const Icon(Icons.bluetooth_rounded),
      title: const Text('Ghép đôi Bluetooth'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Cửa sổ xác nhận của điện thoại (demo)',
            style: theme.textTheme.labelSmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          Text('Nhập mã 6 số đang hiện trên khóa "${widget.lockName}".'),
          const SizedBox(height: 16),
          TextField(
            key: const ValueKey('os-passkey'),
            controller: _code,
            autofocus: true,
            keyboardType: TextInputType.number,
            maxLength: 6,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: const InputDecoration(
              labelText: 'Mã 6 số',
              counterText: '',
            ),
            style: const TextStyle(
              letterSpacing: 4,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actions: [
        TextButton(
          key: const ValueKey('os-pair-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Huỷ'),
        ),
        FilledButton(
          key: const ValueKey('os-pair-ok'),
          onPressed: _complete ? _submit : null,
          child: const Text('Ghép đôi'),
        ),
      ],
    );
  }
}

class _StatusBanner extends StatelessWidget {
  const _StatusBanner({
    required this.result,
    required this.pairedDeviceId,
    required this.errorTitle,
    required this.errorMessage,
  });

  final PairingResult? result;
  final int? pairedDeviceId;
  final String? errorTitle;
  final String? errorMessage;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    final Color bg;
    final Color fg;
    final Color accent;
    final IconData icon;
    final String title;
    final String subtitle;

    if (errorMessage != null) {
      bg = colors.errorContainer;
      fg = colors.onErrorContainer;
      accent = colors.error;
      icon = Icons.error_outline_rounded;
      title = errorTitle ?? 'Ghép đôi thất bại';
      subtitle = errorMessage!;
    } else if (result != null) {
      bg = colors.primaryContainer;
      fg = colors.onPrimaryContainer;
      accent = colors.primary;
      icon = Icons.verified_rounded;
      title = 'Ghép đôi thành công';
      subtitle = 'Đã kết nối với ${result!.lockName} và lưu khóa trên máy.';
    } else if (pairedDeviceId != null) {
      bg = colors.primaryContainer;
      fg = colors.onPrimaryContainer;
      accent = colors.primary;
      icon = Icons.verified_user_outlined;
      title = 'Khóa đang kết nối';
      subtitle = 'Thông tin khóa đang được lưu an toàn trên điện thoại này.';
    } else {
      bg = colors.surfaceContainerHigh;
      fg = colors.onSurfaceVariant;
      accent = colors.onSurfaceVariant;
      icon = Icons.bluetooth_searching_rounded;
      title = 'Chưa ghép đôi khóa';
      subtitle = 'Bật chế độ ghép đôi trên khóa rồi nhấn Quét khóa.';
    }

    return Semantics(
      liveRegion: true,
      child: Container(
        key: const ValueKey('pairing-status-banner'),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color:
                errorMessage != null || result != null || pairedDeviceId != null
                ? accent.withValues(alpha: 0.3)
                : colors.outlineVariant,
          ),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Icon(icon, color: accent),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: fg,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: fg,
                      fontFeatures: const [FontFeature.tabularFigures()],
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

class _LockTile extends StatelessWidget {
  const _LockTile({
    required this.lock,
    required this.selected,
    required this.onTap,
  });

  final DiscoveredLock lock;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final setup = lock.inSetupMode;
    final fg = selected ? colors.onSecondaryContainer : colors.onSurface;
    final subFg = selected
        ? colors.onSecondaryContainer
        : colors.onSurfaceVariant;

    return ListTile(
      key: ValueKey('lock-${lock.id}'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      tileColor: selected ? colors.secondaryContainer : null,
      leading: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: setup ? colors.primaryContainer : colors.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Icon(
          setup ? Icons.lock_open_rounded : Icons.lock_rounded,
          semanticLabel: setup ? 'Sẵn sàng ghép đôi' : 'Khóa đã có chủ',
          color: setup ? colors.primary : colors.onSurfaceVariant,
        ),
      ),
      title: Text(
        lock.name,
        style: theme.textTheme.bodyLarge?.copyWith(
          fontWeight: FontWeight.w600,
          color: fg,
        ),
      ),
      subtitle: Text(
        setup ? 'Sẵn sàng ghép đôi' : 'Khóa đã có chủ',
        style: theme.textTheme.bodySmall?.copyWith(color: subFg),
      ),
      trailing: selected
          ? Icon(
              Icons.check_circle_rounded,
              color: colors.primary,
              semanticLabel: 'Đang chọn',
            )
          : (setup
                ? Icon(
                    Icons.radio_button_unchecked_rounded,
                    color: colors.onSurfaceVariant,
                  )
                : null),
      onTap: onTap,
    );
  }
}
